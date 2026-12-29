'use strict';
const { app, BrowserWindow, ipcMain, dialog, Menu, shell, clipboard } = require('electron');
const path = require('path');
const fs = require('fs');
const { pathToFileURL } = require('url');

const { getStore, DEFAULTS } = require('./src/main/store');
const HTTP = require('./src/main/http');
const { TextKit, Parser, XiguaParser, CsdnParser } = require('./src/main/parsers');
const WebParse = require('./src/main/webparse');
const FF = require('./src/main/ffmpeg');
const { Downloader } = require('./src/main/downloader');
const { StrategyStore } = require('./src/main/strategy');
const { ParseDiag } = require('./src/main/parsediag');
const AutoClean = require('./src/main/autoclean');
const Updater = require('./src/main/updater');
const Rules = require('./src/main/rules');

let mainWindow = null;
let downloader = null;
let store = null;
const strategy = new StrategyStore();
const parseDiag = new ParseDiag();

/* 隐藏解析窗口遇到证书错误自动放行（与鸿蒙内置浏览器行为保持一致） */
app.on('certificate-error', (event, contents, url, error, certificate, callback) => {
  try {
    if (WebParse.isParseWindow && WebParse.isParseWindow(contents.id)) {
      event.preventDefault();
      callback(true);
      return;
    }
  } catch (e) { /* ignore */ }
  callback(false);
});

/* 内置自检模式：映刻.exe --self-test [工作目录] */
const SELF_TEST = process.argv.includes('--self-test');
let selfTestDir = '';
if (SELF_TEST) {
  const i = process.argv.indexOf('--self-test');
  const arg = process.argv[i + 1];
  selfTestDir = arg && !arg.startsWith('--') ? path.resolve(arg) : path.join(require('os').tmpdir(), 'yingke-selftest');
  try { app.setPath('userData', path.join(selfTestDir, 'userdata')); } catch (e) { /* ignore */ }
}

/* ---------------- 解析主流程（本地策略评分 + 隐藏浏览器兜底） ---------------- */
function hasCookieOf(platform, settings) {
  const s = settings || {};
  if (platform === 'douyin') return !!(s.cookieDouyin || '').trim();
  if (platform === 'xhs') return !!(s.cookieXhs || '').trim();
  if (platform === 'kuaishou') return !!(s.cookieKuaishou || '').trim();
  if (platform === 'bilibili') return !!(s.cookieBilibili || '').trim();
  if (platform === 'csdn') return !!(s.cookieCsdn || '').trim();
  if (platform === 'weibo') return !!(s.cookieWeibo || '').trim();
  if (platform === 'xigua') return !!(s.cookieXigua || '').trim();
  if (platform === 'youtube') return !!(s.cookieYoutube || '').trim();
  if (platform === 'wenku') return !!(s.cookieBaidu || '').trim();
  return false;
}

function recordStrategy(platform, strat, ok, ms, err, link) {
  strategy.record(platform, strat, ok, ms);
  parseDiag.add(platform, strat, ok, ms, err || '', link || '');
  store.parseStats = strategy.dump();
  store.parseDiag = parseDiag.dump();
  store.save();
}

/** 各平台的候选策略顺序（会被本地评分自动重排） */
function defaultStrategies(platform) {
  if (platform === 'douyin') return ['detail', 'native', 'page', 'web'];
  if (platform === 'xhs' || platform === 'kuaishou') return ['native', 'page', 'web'];
  if (platform === 'weibo' || platform === 'xigua') return ['native', 'page', 'web'];
  if (platform === 'bilibili' || platform === 'youtube') return ['native', 'page', 'web'];
  if (platform === 'twitter' || platform === 'tumblr') return ['native', 'web'];
  if (platform === 'wenku') return ['native', 'page', 'web'];
  if (platform === 'doc88') return ['page', 'web'];
  if (platform === 'pipix') return ['native'];
  if (platform === '51cto') return ['native', 'page'];
  return ['native', 'web'];
}

function withTimeout(promise, ms, label) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error((label || '请求') + '超时 timeout')), ms);
    Promise.resolve(promise).then((v) => { clearTimeout(timer); resolve(v); },
      (e) => { clearTimeout(timer); reject(e); });
  });
}

const PARSE_CACHE_TTL = 120000;
const parseCache = new Map();
Parser.clearCache = () => { parseCache.clear(); };
function parseCacheKey(platform, url, custom, cookie) {
  const ckTail = cookie.length > 0 ? cookie.slice(-32) : '';
  let wid = '';
  try { wid = Parser.workIdOf(url, platform) || ''; } catch (e) { wid = ''; }
  const ukey = wid.length > 0 ? wid : url;
  return platform + '|' + ukey + '|' + custom + '|' + cookie.length + ':' + ckTail;
}
function parseCacheGet(key) {
  const e = parseCache.get(key);
  if (!e) return null;
  if (Date.now() - e.ts > e.ttl) {
    parseCache.delete(key);
    return null;
  }
  return JSON.parse(JSON.stringify(e.item));
}
function parseCachePut(key, item, platform) {
  if (!item || (!item.videoUrl && !(item.images && item.images.length) && !(item.variants && item.variants.length) && !(item.docText && String(item.docText).trim().length))) return;
  if (parseCache.size >= 40) {
    const oldKey = parseCache.keys().next().value;
    if (oldKey !== undefined) parseCache.delete(oldKey);
  }
  let ttl = PARSE_CACHE_TTL;
  if (platform === 'direct') ttl = 0;
  else if (platform === 'douyin' || platform === 'xhs' || platform === 'kuaishou' || platform === 'bilibili') ttl = 60000;
  if (ttl <= 0) {
    parseCache.delete(key);
    return;
  }
  parseCache.set(key, { item: JSON.parse(JSON.stringify(item)), ts: Date.now(), ttl });
}

async function parseFull(input, sender) {
  const settings = store.settings;
  const url = TextKit.firstUrl(input);
  const tip = (t) => { try { if (sender && !sender.isDestroyed()) sender.send('parse:tip', t); } catch (e) { /* ignore */ } };
  if (!url) {
    const err = new Error('没有识别到链接，请粘贴完整分享内容');
    err.platform = 'generic'; err.raw = err.message;
    throw err;
  }
  const platform = Parser.detect(url);

  const cookie = Parser.cookieFor(platform, settings);
  const hasMedia = (it) => !!(it && ((it.variants && it.variants.length) || it.videoUrl || (it.images && it.images.length > 0) || (it.docText && String(it.docText).trim().length > 0)));

  // 直链
  if (platform === 'direct') {
    tip('正在解析直链…');
    const item = await Parser.parse(url, settings);
    item.shareText = input;
    item.sourceUrl = url;
    item.createdAt = Date.now();
    return item;
  }

  const custom = String(settings.customApi || '').trim();
  // 两分钟解析缓存（与鸿蒙版一致，B站/抖音/小红书/快手 60 秒），避免重复解析同一作品
  const cacheKey = parseCacheKey(platform, url, custom, cookie);
  const cached = parseCacheGet(cacheKey);
  if (cached && hasMedia(cached)) {
    cached.shareText = input;
    cached.sourceUrl = url;
    cached.createdAt = Date.now();
    return cached;
  }
  let candidates = defaultStrategies(platform);
  if (custom) candidates = ['custom'].concat(candidates);
  let order = strategy.rank(platform, candidates);
  if (platform === 'bilibili') {
    // B 站固定优先原生接口 → 页面内接口（含备用线路，可绕开 mcdn 403），通用网页抓取只作最后兜底
    const biliOrder = ['native', 'page', 'web'];
    order = order.filter((x) => x === 'custom').concat(biliOrder);
  }
  // 头条视频页现在原生解析会先读 playAuthTokenV2 调 VOD 取多档清晰度；未取到视频时会返回空并继续走 web 兜底
  console.log('[parse] ' + platform + ' strategies=' + order.join(','));

  let item = null;
  let lastErr = '';
  let lastRaw = '';
  let fatalErr = '';
  const mergeInto = (base, extra) => {
    if (!base) return extra;
    if (!extra) return base;
    const out = extra;
    out.title = out.title || base.title;
    out.author = out.author || base.author;
    out.cover = out.cover || base.cover;
    out.durationSec = out.durationSec || base.durationSec;
    if (!out.variants || out.variants.length === 0) out.variants = base.variants || [];
    if (!out.videoUrl) out.videoUrl = base.videoUrl || '';
    if ((!out.images || out.images.length === 0) && base.images) out.images = base.images;
    if (!out.docText && base.docText) out.docText = base.docText;
    if (!out.rawHint && base.rawHint) out.rawHint = base.rawHint;
    if (!out.hint && base.hint) out.hint = base.hint;
    return out;
  };

  for (const strat of order) {
    if (hasMedia(item)) break;
    const stratT0 = Date.now();
    let got = null;
    let ok = false;
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        if (strat === 'custom') {
          tip('正在通过自建接口解析…');
          got = await withTimeout(Parser.tryCustomApi(url, platform, custom, cookie), 30000, '自建接口');
        } else if (strat === 'detail') {
          tip('正在读取抖音高清档位…');
          const id = await Parser.resolveDouyinId(url);
          if (id) {
            const raw = await withTimeout(WebParse.runDouyinDiag(id), 45000, '抖音详情接口');
            got = Parser.buildFromDetail(raw, url);
            if (!got && item && item.videoUrl) {
              const vid = Parser.videoIdOf(item.videoUrl);
              if (vid) {
                const gears = await Parser.probeGears(vid);
                if (gears.length) { item.variants = gears; item.videoUrl = gears[0].url; got = item; }
              }
            }
          }
        } else if (strat === 'native') {
          tip('正在解析链接…');
          got = await Parser.parseNative(url, platform, settings);
        } else if (strat === 'page') {
          if (platform === 'douyin') {
            tip('正在浏览器中读取分享页…');
            const raw = await withTimeout(WebParse.runGenericWeb(url), 45000, '页面解析');
            got = await Parser.buildFromWeb(raw, url);
          } else if (platform === 'xhs') {
            tip('正在浏览器中读取笔记页…');
            const raw = await withTimeout(WebParse.runXhsWeb(url), 45000, '小红书页面');
            got = Parser.buildFromXhsWeb(raw, url);
          } else if (platform === 'weibo') {
            tip('正在读取微博视频…');
            const raw = await withTimeout(WebParse.runWeibo(url), 45000, '微博页面');
            got = Parser.buildFromWeibo(raw);
          } else if (platform === 'xigua') {
            tip('正在浏览器中读取西瓜页面…');
            const raw = await withTimeout(WebParse.runXiguaWeb(url), 45000, '西瓜页面');
            got = Parser.buildFromXigua(raw);
          } else if (platform === 'kuaishou') {
            tip('正在浏览器中读取快手页面…');
            const raw = await withTimeout(WebParse.runGenericWeb(url), 45000, '页面解析');
            got = await Parser.buildFromWeb(raw, url);
          } else if (platform === 'bilibili') {
            tip('正在浏览器通道读取 B 站播放信息…');
            const r = await withTimeout(WebParse.runBiliWeb(url), 45000, 'B站页面');
            if (r) {
              try {
                const o = JSON.parse(r);
                const meta = o.meta || {};
                const pj = JSON.parse(o.raw);
                got = Parser.buildBiliFromPlayData(pj.data, {
                  bvid: meta.bvid, t: meta.t || meta.bvid, dur: meta.dur || 0,
                  author: meta.author || '', cover: meta.cover || '',
                  col: meta.col || [], colTitle: meta.colTitle || ''
                });
              } catch (e) { /* ignore */ }
            }
          } else if (platform === 'youtube') {
            tip('正在读取 YouTube 播放信息…');
            const raw = await withTimeout(WebParse.runYoutube(url), 90000, 'YouTube页面');
            got = Parser.buildFromYoutube(raw, '');
          } else if (platform === 'wenku') {
            tip('正在浏览器中读取百度文库页面…');
            const raw = await withTimeout(WebParse.runWenkuWeb(url), 65000, '百度文库页面');
            got = Parser.buildFromWenku(raw, url);
          } else if (platform === 'doc88') {
            tip('正在打开道客巴巴文档页（安全验证时请在弹出窗口完成验证）…');
            const raw = await withTimeout(WebParse.runDoc88(url), 200000, '道客巴巴页面');
            got = await Parser.buildFromDoc88(raw, url);
          } else if (platform === '51cto') {
            tip('正在浏览器中通过 51CTO 安全验证并读取课时页…');
            const raw = await withTimeout(WebParse.run51ctoWeb(url), 55000, '51CTO页面');
            let o = null;
            try { o = raw ? JSON.parse(raw) : null; } catch (e) { o = null; }
            if (o && o.html) got = await Parser.parse51ctoHtml(o.html, url, o.cookies || '', url);
          } else {
            tip('正在尝试页面提取…');
            const raw = await withTimeout(WebParse.runGenericWeb(url), 45000, '页面解析');
            got = await Parser.buildFromWeb(raw, url);
          }
        } else if (strat === 'web') {
          tip('正在尝试通用页面提取…');
          const raw = await withTimeout(WebParse.runGenericWeb(url), 45000, '页面解析');
          got = await Parser.buildFromWeb(raw, url);
        }
        ok = hasMedia(got);
        if (ok) break;
        lastRaw = '';
      } catch (e) {
        lastRaw = (e && e.message) ? e.message : String(e);
        lastErr = lastRaw;
        // 快手短链明确指向用户主页时，不再降级去抓主页图文，直接给出可操作的提示
        if (lastRaw.indexOf('用户主页') >= 0) {
          fatalErr = lastRaw;
          got = null;
          break;
        }
        if (attempt === 0 && Parser.isTransient(lastRaw)) {
          await HTTP.sleep(700);
          continue;
        }
        got = null;
        break;
      }
    }
    recordStrategy(platform, strat, ok, Date.now() - stratT0, ok ? '' : (lastRaw || lastErr), url);
    if (fatalErr) break;
    if (ok) {
      if (item) got = mergeInto(item, got);
      item = got;
      break;
    }
  }

  // B 站已填写登录 Cookie，但原生接口最高仍低于 1080P（常见于接口风控/登录态未生效）：
  // 自动再走一次浏览器逐档通道，拿到更高画质就替换，拿不到保留原生结果
  const maxHeightOf = (it) => {
    if (!it || !it.variants || !it.variants.length) return 0;
    return Math.max.apply(null, it.variants.map((v) => Number(v.height) || 0));
  };
  if (platform === 'bilibili' && item && cookie.trim().length > 0 && maxHeightOf(item) < 1080) {
    const nativeTop = maxHeightOf(item);
    try {
      tip('B 站原生接口画质偏低，正在切换浏览器通道重试…');
      const r = await withTimeout(WebParse.runBiliWeb(url), 45000, 'B站页面');
      if (r) {
        const o = JSON.parse(r);
        const meta = o.meta || {};
        const pj = JSON.parse(o.raw);
        const pg = Parser.buildBiliFromPlayData(pj.data, {
          bvid: meta.bvid, t: meta.t || meta.bvid, dur: meta.dur || 0,
          author: meta.author || '', cover: meta.cover || '',
          col: meta.col || [], colTitle: meta.colTitle || ''
        });
        if (hasMedia(pg)) {
          const pageTop = maxHeightOf(pg);
          console.log('[parse] bilibili page retry nativeTop=' + nativeTop + ' pageTop=' + pageTop);
          if (pageTop > nativeTop) {
            const merged = mergeInto(item, pg);
            if ((!merged.collection || !merged.collection.length) && item.collection && item.collection.length) {
              merged.collection = item.collection;
              merged.collectionTitle = item.collectionTitle;
            }
            delete merged.hint;
            item = merged;
          }
        }
      }
    } catch (e) {
      console.log('[parse] bilibili page retry failed: ' + (e && e.message ? e.message : e));
    }
  }

  if (!hasMedia(item)) {
    const raw = lastRaw || lastErr || '';
    const hasCk = hasCookieOf(platform, settings);
    const category = Parser.classifyError(platform, raw);
    let hint = Parser.errHint(platform, raw, hasCk);
    if (hasCk && (category === '需要登录' || category === '风控验证')) {
      hint += ' 已填写的登录 Cookie 可能已失效，可在「我的」重新登录对应平台后再试。';
    }
    const err = new Error(hint);
    err.platform = platform;
    err.raw = raw;
    err.category = category;
    throw err;
  }
  if (platform === 'douyin' && item && hasMedia(item)) item.platformName = item.platformName || '短视频';
  if (platform === 'kuaishou' && item && hasMedia(item)) item.platformName = item.platformName || '短视频';
  if (item.platformName === '通用' && platform === 'generic') {
    const host = TextKit.host(url).replace(/^www\./, '');
    item.platformName = host || '网页';
  }
  if (platform === 'xigua' && item && item.variants && item.variants.length) {
    try {
      await withTimeout(Parser.enrichXiguaGears(item), 8000, '西瓜画质');
    } catch (e) { /* 探测超时保留原始档位 */ }
  }
  if (platform === 'bilibili' && item && item.variants && item.variants.length) {
    const heights = item.variants.map((v) => Number(v.height) || 0);
    const topH = Math.max.apply(null, heights);
    if (!item.hint && topH > 0 && topH < 1080) {
      item.hint = cookie.trim().length > 0
        ? '当前 B 站登录态可能已失效，最高仅 ' + topH + 'P。请在「我的」重新登录 B 站账号后解锁 1080P 及以上画质。'
        : '当前未登录 B 站账号，最高仅 ' + topH + 'P（匿名上限）。登录后可解锁 1080P 及以上画质。';
    }
  }
  item.shareText = input;
  item.sourceUrl = url;
  item.createdAt = Date.now();
  // 解析过程中可能把短链还原成作品 ID，写入缓存时按作品 ID 重新计算键，方便同一作品的不同短链复用
  parseCachePut(parseCacheKey(platform, url, custom, cookie), item, platform);
  return item;
}

/* ---------------- 主窗口 ---------------- */
function setupAppMenu() {
  if (process.platform !== 'darwin') {
    Menu.setApplicationMenu(null);
    return;
  }
  // macOS 需要保留标准应用菜单，否则 Cmd+C/V/X/A/Z、Cmd+Q、隐藏应用等快捷键不可用
  const template = [
    {
      label: app.name || '映刻',
      submenu: [
        { role: 'about', label: '关于映刻' },
        { type: 'separator' },
        { role: 'hide', label: '隐藏映刻' },
        { role: 'hideOthers', label: '隐藏其他' },
        { role: 'unhide', label: '全部显示' },
        { type: 'separator' },
        { role: 'quit', label: '退出映刻' }
      ]
    },
    {
      label: '编辑',
      submenu: [
        { role: 'undo', label: '撤销' },
        { role: 'redo', label: '重做' },
        { type: 'separator' },
        { role: 'cut', label: '剪切' },
        { role: 'copy', label: '复制' },
        { role: 'paste', label: '粘贴' },
        { role: 'selectAll', label: '全选' }
      ]
    },
    {
      label: '窗口',
      submenu: [
        { role: 'minimize', label: '最小化' },
        { role: 'zoom', label: '缩放' },
        { type: 'separator' },
        { role: 'front', label: '前置全部窗口' }
      ]
    }
  ];
  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function createWindow() {
  setupAppMenu();
  mainWindow = new BrowserWindow({
    width: 1400,
    height: 900,
    minWidth: 1180,
    minHeight: 720,
    title: '映刻',
    backgroundColor: '#0e1116',
    autoHideMenuBar: true,
    icon: path.join(__dirname, 'assets', 'icon.png'),
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: false,
      webSecurity: false,
      spellcheck: false
    }
  });
  const devUrl = process.env.YINGKE_DEV_URL;
  if (devUrl) mainWindow.loadURL(devUrl);
  else mainWindow.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  mainWindow.webContents.setWindowOpenHandler(({ url }) => {
    if (/^https?:/i.test(url)) shell.openExternal(url);
    return { action: 'deny' };
  });
  mainWindow.on('closed', () => { mainWindow = null; });
}

/* ---------------- IPC ---------------- */
function registerIpc() {
  const sendToWin = (channel, payload) => {
    try { if (mainWindow && !mainWindow.isDestroyed()) mainWindow.webContents.send(channel, payload); } catch (e) { /* ignore */ }
  };

  /* --- 解析 --- */
  ipcMain.handle('parse:run', async (event, text) => {
    try {
      const item = await parseFull(String(text || ''), event.sender);
      store.addHistory(item.sourceUrl || String(text || ''));
      store.saveNow();
      return { ok: true, item };
    } catch (e) {
      const raw = e && e.raw ? e.raw : (e && e.message ? e.message : String(e));
      const platform = (e && e.platform) || 'generic';
      const hint = (e && e.platform) ? (e.message || raw) : raw;
      const hasCookie = hasCookieOf(platform, store.settings);
      let category = (e && e.category) || Parser.classifyError(platform, raw);
      if (hasCookie && (category === '需要登录' || category === '风控验证') && hint.indexOf('Cookie 可能已失效') < 0) {
        hint += ' 已填写的登录 Cookie 可能已失效，可在「我的」重新登录对应平台后再试。';
      }
      return {
        ok: false,
        error: hint,
        raw,
        platform,
        category,
        hasCookie,
        canLogin: ['douyin', 'xhs', 'kuaishou', 'weibo', 'xigua', 'bilibili', 'youtube', 'wenku'].includes(platform)
      };
    }
  });

  /* --- 剪贴板 --- */
  ipcMain.handle('clip:read', () => clipboard.readText());
  ipcMain.handle('clip:write', (e, text) => { clipboard.writeText(String(text || '')); return true; });

  /* --- 下载 --- */
  ipcMain.handle('dl:item', (e, item, variantIndex) => {
    try {
      const t = downloader.addFromItem(item, variantIndex || 0);
      return t ? { ok: true, task: t } : { ok: false, error: '没有可下载的地址' };
    } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('dl:variant', (e, item, variantIndex) => {
    try {
      const v = item.variants[variantIndex];
      if (!v) return { ok: false, error: '无效清晰度' };
      const t = downloader.create(Object.assign({}, item, { videoUrl: v.url }), {
        url: v.url, backups: v.backups || [],
        audioUrl: v.audioUrl || item.audioUrl || '', audioBackups: v.audioBackups || [],
        variantLabel: v.label || '', variantHeight: Number(v.height) || 0
      });
      return t ? { ok: true, task: t } : { ok: false, error: '创建任务失败' };
    } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('dl:images', (e, item, onlyIndices) => {
    try {
      const imgs = item.images || [];
      let n = 0;
      imgs.forEach((u, i) => {
        if (onlyIndices && !onlyIndices.includes(i)) return;
        const t = downloader.create(Object.assign({}, item, { videoUrl: u }), {
          url: u, kind: 'image', title: item.title || '图文', imageIndex: i,
          cover: u, platformName: item.platformName || '图文'
        });
        if (t) n++;
      });
      return { ok: true, count: n };
    } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('dl:text', (e, item, kind) => {
    try {
      const text = String((item && item.docText) || '');
      if (!text.trim()) return { ok: false, error: '没有可下载的文档文本' };
      const isMd = kind === 'md';
      const title = String((item && item.title) || '文档').replace(/[\\/:*?"<>|\r\n\t]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 40) || '文档';
      const safe = String((item && item.title) || '文档')
        .replace(/[\\/:*?"<>|\r\n\t]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 50) || '文档';
      const ext = isMd ? '.md' : '.txt';
      let fileName = safe + ext;
      let n = 1;
      const used = new Set(store.tasks.map((t) => t.fileName));
      while (used.has(fileName) || fs.existsSync(path.join(store.downloadDir, fileName))) {
        fileName = safe + '_' + (++n) + ext;
      }
      const filePath = path.join(store.downloadDir, fileName);
      const heading = title ? (isMd ? '# ' + title + '\n\n' : title + '\n\n') : '';
      fs.writeFileSync(filePath, heading + text, 'utf8');
      return { ok: true, path: filePath, fileName };
    } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('dl:collection', async (e, payload) => {
    try {
      const { part, platform, parent } = payload || {};
      let item = null;
      if (platform === 'bilibili') item = await Parser.parseBiliEpisode(part, store.settings.cookieBilibili || '');
      else if (platform === 'csdn') item = await CsdnParser.parseLesson(part, store.settings.cookieCsdn || '');
      if (!item) return { ok: false, error: '该分集解析失败（可能需要登录 Cookie 或为付费内容）' };
      item.platform = platform;
      item.author = item.author || (parent && parent.author) || '';
      const t = downloader.addFromItem(item, 0);
      return t ? { ok: true, task: t } : { ok: false, error: '该分集没有可用地址' };
    } catch (err) { return { ok: false, error: err.message }; }
  });

  ipcMain.handle('tasks:list', () => downloader.list());
  ipcMain.handle('tasks:pause', (e, id) => downloader.pause(id));
  ipcMain.handle('tasks:resume', (e, id) => downloader.resume(id));
  ipcMain.handle('tasks:pauseAll', () => {
    for (const t of downloader.list()) {
      if (t.status === 'waiting' || t.status === 'downloading' || t.status === 'muxing') downloader.pause(t.id);
    }
    return true;
  });
  ipcMain.handle('tasks:resumeAll', () => {
    for (const t of downloader.list()) if (t.status === 'paused') downloader.resume(t.id);
    return true;
  });
  ipcMain.handle('tasks:remove', (e, id) => downloader.remove(id));
  ipcMain.handle('tasks:clearFinished', () => downloader.clearFinished());
  ipcMain.handle('tasks:saveAs', async (e, id) => {
    const t = downloader.list().find((x) => x.id === id);
    if (!t || !fs.existsSync(t.filePath)) return { ok: false, error: '文件不存在' };
    const r = await dialog.showSaveDialog(mainWindow, {
      title: '导出到…', defaultPath: path.basename(t.filePath),
      filters: [{ name: '媒体文件', extensions: [path.extname(t.filePath).replace('.', '') || 'mp4'] }]
    });
    if (r.canceled || !r.filePath) return { ok: false, canceled: true };
    try {
      fs.copyFileSync(t.filePath, r.filePath);
      return { ok: true, path: r.filePath };
    } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('shell:showItem', (e, filePath) => {
    try { shell.showItemInFolder(filePath); return true; } catch (err) { return false; }
  });
  ipcMain.handle('shell:openPath', (e, filePath) => shell.openPath(filePath));

  /* --- 设置 --- */
  ipcMain.handle('settings:get', () => store.settings);
  ipcMain.handle('settings:set', (e, patch) => {
    const clean = {};
    for (const k of Object.keys(DEFAULTS())) {
      if (patch && patch[k] !== undefined) clean[k] = patch[k];
    }
    store.settings = Object.assign({}, store.settings, clean);
    if (clean.concurrency !== undefined) {
      const c = Number(clean.concurrency);
      store.settings.concurrency = Math.max(1, Math.min(6, Number.isNaN(c) ? 2 : c));
    }
    if (clean.subFont !== undefined) {
      const f = Math.round(Number(clean.subFont));
      store.settings.subFont = (f >= 12 && f <= 48) ? f : 24;
    }
    if (clean.subRatio !== undefined) {
      const r = Number(clean.subRatio);
      store.settings.subRatio = (r > 0.03 && r < 0.99) ? r : 0.90;
    }
    store.saveNow();
    if (clean.autoClean === true) {
      try { AutoClean.cleanOldOutputs(store, AutoClean.KEEP_DAYS); } catch (e) { /* ignore */ }
    }
    return store.settings;
  });
  ipcMain.handle('settings:reset', () => {
    store.settings = DEFAULTS();
    store.saveNow();
    return store.settings;
  });

  /* --- 历史 & 存储 --- */
  ipcMain.handle('history:list', () => store.history);
  ipcMain.handle('history:remove', (e, link) => { store.removeHistory(String(link || '')); store.saveNow(); return store.history; });
  ipcMain.handle('history:clear', () => { store.history = []; store.saveNow(); return true; });
  ipcMain.handle('parse:stats', () => ({
    total: strategy.totalAttempts(),
    detail: strategy.detailText(),
    diag: parseDiag.lines(30),
    summary: strategy.totalAttempts() > 0 ? ('已记录 ' + strategy.totalAttempts() + ' 次解析，自动按成功率调整尝试顺序') : '暂无记录，解析时自动学习'
  }));
  ipcMain.handle('parse:diag', () => parseDiag.lines(30));
  ipcMain.handle('parse:probeUrl', async (e, payload) => {
    const { url, referer, ua, cookie } = payload || {};
    if (!url) return { size: 0, width: 0, height: 0 };
    try {
      const [size, dims] = await Promise.all([
        withTimeout(HTTP.probeSize(url, ua || HTTP.UA_PC, referer || '', cookie || ''), 10000, '大小探测').catch(() => 0),
        withTimeout(HTTP.probeDims(url, ua || HTTP.UA_PC, referer || '', cookie || ''), 10000, '尺寸探测').catch(() => null)
      ]);
      return { size: Number(size) || 0, width: (dims && dims.width) || 0, height: (dims && dims.height) || 0 };
    } catch (err) { return { size: 0, width: 0, height: 0 }; }
  });
  ipcMain.handle('parse:resetStats', () => {
    strategy.reset();
    parseDiag.clear();
    store.parseStats = [];
    store.parseDiag = [];
    store.saveNow();
    return true;
  });
  ipcMain.handle('storage:stats', () => store.stats());
  ipcMain.handle('storage:clearCache', () => {
    const r = AutoClean.cleanOrphans(store);
    let freed = r.freed;
    try { for (const n of fs.readdirSync(store.tmpDir)) { const p = path.join(store.tmpDir, n); try { const s = fs.statSync(p); if (s.isFile()) { freed += s.size; fs.unlinkSync(p); } else if (s.isDirectory()) { freed += store.dirSize(p); fs.rmSync(p, { recursive: true, force: true }); } } catch (e2) { /* ignore */ } } } catch (e) { /* ignore */ }
    return { ok: true, freed, removed: r.removed };
  });
  ipcMain.handle('storage:clearOutputs', () => {
    const freed = store.wipeDir(store.outputDir);
    for (const t of store.tasks) if (Array.isArray(t.outPaths) && t.outPaths.length) t.outPaths = [];
    store.clearExports();
    store.saveNow();
    return { ok: true, freed };
  });

  /* --- 最近导出（工具成片集中列表） --- */
  ipcMain.handle('exports:list', () => store.pruneExports());
  ipcMain.handle('exports:add', (e, rec) => { store.addExport(rec); return store.exports; });
  ipcMain.handle('exports:remove', (e, p) => store.removeExport(String(p || '')));
  ipcMain.handle('exports:clear', () => { store.clearExports(); return true; });
  ipcMain.handle('exports:reveal', (e, p) => {
    try { shell.showItemInFolder(String(p || '')); return true; } catch (err) { return false; }
  });
  ipcMain.handle('exports:open', async (e, p) => {
    try { const r = await shell.openPath(String(p || '')); return { ok: !r, error: r }; } catch (err) { return { ok: false, error: err.message }; }
  });
  ipcMain.handle('exports:resume', () => FF.resumeList());
  ipcMain.handle('exports:dropResume', (e, key) => FF.dropResume(String(key || '')));

  /* --- 登录窗口 --- */
  ipcMain.handle('auth:login', async (e, platform) => {
    const cfg = {
      bilibili: { url: 'https://passport.bilibili.com/login', domain: '.bilibili.com', partition: 'persist:bilibili', key: 'cookieBilibili' },
      douyin: { url: 'https://www.douyin.com/', domain: '.douyin.com', partition: 'persist:webparse', key: 'cookieDouyin' },
      xhs: { url: 'https://www.xiaohongshu.com/', domain: '.xiaohongshu.com', partition: 'persist:webparse', key: 'cookieXhs' },
      kuaishou: { url: 'https://www.kuaishou.com/', domain: '.kuaishou.com', partition: 'persist:webparse', key: 'cookieKuaishou' },
      weibo: { url: 'https://m.weibo.cn/', domain: '.weibo.cn', partition: 'persist:webparse', key: 'cookieWeibo' },
      xigua: { url: 'https://www.ixigua.com/', domain: '.ixigua.com', partition: 'persist:webparse', key: 'cookieXigua' },
      youtube: { url: 'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F', domain: '.youtube.com', partition: 'persist:youtube', key: 'cookieYoutube' },
      baidu: { url: 'https://wenku.baidu.com/', domain: '.baidu.com', partition: 'persist:wenku', key: 'cookieBaidu', title: '百度文库登录 / 安全验证', ua: HTTP.UA_PC }
    }[platform];
    if (!cfg) return { ok: false, error: '不支持该平台' };
    const ck = await WebParse.openLoginWindow(cfg.url, cfg.domain, cfg.partition, cfg.title, cfg.ua);
    if (!ck || ck.length < 8) return { ok: false, error: '未获取到登录 Cookie，请登录成功后再关闭窗口' };
    store.settings[cfg.key] = ck;
    store.saveNow();
    return { ok: true, cookie: ck };
  });

  /* --- 媒体工具 --- */
  ipcMain.handle('dialog:pick', async (e, opts) => {
    opts = opts || {};
    const kind = opts.kind || 'video';
    const filters = kind === 'video'
      ? [{ name: '视频文件', extensions: ['mp4', 'mov', 'mkv', 'avi', 'flv', 'ts', 'm4v', 'webm', 'wmv', '3gp'] }]
      : (kind === 'audio'
        ? [{ name: '音频文件', extensions: ['mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg'] }]
        : (kind === 'subtitle'
          ? [{ name: '字幕文件', extensions: ['srt', 'ass', 'ssa', 'vtt'] }]
          : [{ name: '图片文件', extensions: ['jpg', 'jpeg', 'png', 'webp', 'bmp'] }]));
    const r = await dialog.showOpenDialog(mainWindow, {
      title: opts.title || '选择文件',
      properties: opts.multi ? ['openFile', 'multiSelections'] : ['openFile'],
      filters
    });
    if (r.canceled) return [];
    return r.filePaths;
  });

  ipcMain.handle('media:probe', async (e, filePath) => FF.probe(filePath));

  ipcMain.handle('media:saveFrame', async (e, payload) => {
    const { filePath, timeSec, name } = payload || {};
    if (!filePath) return { ok: false, error: '缺少视频文件' };
    try {
      const safe = FF.cleanName(name || (path.parse(filePath).name + '_帧'));
      const out = path.join(store.tmpDir, 'frame_' + Date.now() + '.png');
      const r = await FF.frameFull(filePath, timeSec || 0, out);
      if (!r.ok) return { ok: false, error: r.error || '导出失败' };
      return { ok: true, path: out, name: safe + '.png' };
    } catch (err) { return { ok: false, error: err.message }; }
  });

  ipcMain.handle('media:previewFrame', async (e, payload) => {
    try {
      const { filePath, timeSec, key, transfer } = payload || {};
      if (!filePath) return { ok: false, error: '缺少视频文件' };
      const thumbsDir = path.join(store.tmpDir, 'thumbs');
      fs.mkdirSync(thumbsDir, { recursive: true });
      const out = path.join(thumbsDir, 'sp_' + (key || ('x' + Date.now())) + '.jpg');
      const ok = await FF.previewFrame(filePath, timeSec || 0.2, out, transfer || '');
      return ok ? { ok: true, path: out } : { ok: false };
    } catch (err) { return { ok: false, error: err.message }; }
  });

  ipcMain.handle('subtitle:save', async (e, payload) => {
    try {
      const p = payload || {};
      const format = String(p.format || 'srt').toLowerCase() === 'ass' ? 'ass' : 'srt';
      const cues = [];
      for (const c of (Array.isArray(p.cues) ? p.cues : [])) {
        if (!c) continue;
        const t0Ms = Math.round(Number(c.t0Ms));
        const t1Ms = Math.round(Number(c.t1Ms));
        const text = String(c.text == null ? '' : c.text).replace(/\r/g, '').trim();
        if (!Number.isFinite(t0Ms) || !Number.isFinite(t1Ms) || t0Ms < 0 || t1Ms <= t0Ms || !text) continue;
        cues.push({ t0Ms, t1Ms, text: text.slice(0, 4000) });
        if (cues.length >= 2000) break;
      }
      if (!cues.length) return { ok: false, error: '没有可导出的字幕条目' };
      const baseName = FF.cleanName(p.name || '字幕');
      const r = await dialog.showSaveDialog(mainWindow, {
        title: '导出字幕',
        defaultPath: baseName + '.' + format,
        filters: [{ name: format === 'ass' ? 'ASS 字幕' : 'SRT 字幕', extensions: [format] }]
      });
      if (r.canceled || !r.filePath) return { ok: false, canceled: true };
      const content = format === 'ass'
        ? FF.buildAss(cues, {
          dispW: 1920, dispH: 1080,
          fontSize: p.fontSize || 24,
          posRatio: p.posRatio
        })
        : FF.serializeSrt(cues);
      fs.mkdirSync(path.dirname(r.filePath), { recursive: true });
      fs.writeFileSync(r.filePath, content, 'utf8');
      return { ok: true, path: r.filePath };
    } catch (err) { return { ok: false, error: (err && err.message) || String(err) }; }
  });

  ipcMain.handle('media:parseSub', async (e, filePath) => {
    try {
      const cues = FF.parseSubtitleFile(String(filePath || ''));
      return { ok: cues.length > 0, cues, error: cues.length ? '' : '字幕文件没有解析到条目，请确认是 SRT / ASS / VTT' };
    } catch (err) { return { ok: false, cues: [], error: err.message }; }
  });

  ipcMain.handle('media:thumb', async (e, filePath, timeSec, key) => {
    try {
      const thumbsDir = path.join(store.tmpDir, 'thumbs');
      fs.mkdirSync(thumbsDir, { recursive: true });
      const out = path.join(thumbsDir, 'th_' + (key || ('x' + Date.now())) + '.jpg');
      const ok = await FF.frame(filePath, timeSec || 0.1, out);
      return ok ? { ok: true, path: out } : { ok: false };
    } catch (err) { return { ok: false, error: err.message }; }
  });

  ipcMain.handle('media:run', async (e, payload) => {
    const { tool, jobId, params } = payload || {};
    const sender = e.sender;
    const onProgress = (pct) => { try { if (!sender.isDestroyed()) sender.send('job:progress', { jobId, pct }); } catch (er) { /* ignore */ } };
    const opt = Object.assign({}, params || {}, { jobId, onProgress });
    try {
      let r;
      if (tool === 'clip') r = await FF.clip(opt);
      else if (tool === 'compress') r = await FF.compress(opt);
      else if (tool === 'compressResume') r = await FF.compressResumable(opt);
      else if (tool === 'audioEnhance') r = await FF.audioEnhance(opt);
      else if (tool === 'subtitle') r = await FF.burnSubtitle(opt);
      else if (tool === 'estimate') {
        const info = await FF.probe(opt.input);
        r = info.ok ? { ok: true, estimate: FF.estimateCompress(info, opt.level || 'balanced'), info } : { ok: false, error: info.error };
      }
      else if (tool === 'convert') r = await FF.convert(opt);
      else if (tool === 'crop') r = await FF.crop(opt);
      else if (tool === 'cover') r = await FF.cover(opt);
      else if (tool === 'concat') r = await FF.concat(opt);
      else if (tool === 'watermark') r = await FF.watermark(opt);
      else if (tool === 'editor') r = await FF.editorExport(opt);
      else if (tool === 'extractAudio') {
        r = await FF.convert({ input: opt.input, format: 'm4a', jobId, onProgress, name: opt.name });
      } else r = { ok: false, error: '未知工具: ' + tool };
      if (r && r.ok && r.path) {
        store.addExport({ path: r.path, tool, name: path.basename(r.path) });
      }
      return r;
    } catch (err) {
      return { ok: false, error: err && err.message ? err.message : String(err) };
    }
  });
  ipcMain.handle('job:cancel', (e, jobId) => { FF.cancelJob(jobId); return true; });

  /* --- 工具页保存到自定义位置 --- */
  ipcMain.handle('dialog:saveFile', async (e, payload) => {
    const { srcPath, defaultName, asFolder } = payload || {};
    try {
      if (asFolder) {
        const r = await dialog.showOpenDialog(mainWindow, { title: '选择保存目录', properties: ['openDirectory'] });
        if (r.canceled || !r.filePaths.length) return { ok: false, canceled: true };
        const dst = path.join(r.filePaths[0], defaultName || path.basename(srcPath));
        fs.copyFileSync(srcPath, dst);
        return { ok: true, path: dst };
      }
      const r = await dialog.showSaveDialog(mainWindow, { title: '保存到…', defaultPath: defaultName || path.basename(srcPath) });
      if (r.canceled || !r.filePath) return { ok: false, canceled: true };
      fs.copyFileSync(srcPath, r.filePath);
      return { ok: true, path: r.filePath };
    } catch (err) { return { ok: false, error: err.message }; }
  });

  /* --- 应用更新 --- */
  ipcMain.handle('rules:status', () => Rules.status());
  ipcMain.handle('rules:check', async () => {
    try {
      return await Rules.refresh();
    } catch (err) {
      return { ok: false, error: (err && err.message) || String(err), status: Rules.status() };
    }
  });
  ipcMain.handle('update:check', async () => {
    try {
      return await Updater.checkForUpdate({ currentVersion: app.getVersion() });
    } catch (err) {
      return { ok: false, error: (err && err.message) || String(err) };
    }
  });
  ipcMain.handle('update:download', async (e, asset) => {
    try {
      const payload = asset && typeof asset === 'object' ? asset : {};
      return await Updater.downloadUpdate(payload, {
        onProgress: (p) => sendToWin('update:progress', Object.assign({ phase: 'downloading' }, p || {}))
      });
    } catch (err) {
      return { ok: false, error: (err && err.message) || String(err) };
    }
  });
  let updateInstalling = false;
  ipcMain.handle('update:install', async (e, payload) => {
    if (updateInstalling) return { ok: false, error: '正在更新中，请稍候' };
    updateInstalling = true;
    try {
      const r = await Updater.applyUpdate(payload && payload.zipPath, {
        expectedSha256: payload && payload.sha256,
        expectedSize: payload && payload.size
      });
      if (r && r.ok) {
        sendToWin('update:progress', { phase: 'restarting', percent: 100 });
        setTimeout(() => { try { app.quit(); } catch (er) { /* ignore */ } }, 900);
      } else {
        updateInstalling = false;
      }
      return r;
    } catch (err) {
      updateInstalling = false;
      return { ok: false, error: (err && err.message) || String(err) };
    }
  });

  ipcMain.handle('app:info', () => ({
    version: app.getVersion(),
    name: '映刻',
    platform: process.platform,
    isPackaged: app.isPackaged,
    justUpdated: process.argv.includes('--updated'),
    downloadDir: store.downloadDir,
    outputDir: store.outputDir
  }));
}

/* ---------------- 启动 ---------------- */
if (SELF_TEST) {
  app.whenReady().then(async () => {
    try {
      const { runSelfTest } = require('./src/main/selftest');
      const res = await runSelfTest(selfTestDir);
      fs.mkdirSync(selfTestDir, { recursive: true });
      fs.writeFileSync(path.join(selfTestDir, 'selftest-report.json'), JSON.stringify(res, null, 2));
      console.log('SELFTEST ' + (res.failed === 0 ? 'PASS' : 'FAIL') + ' total=' + res.total + ' failed=' + res.failed);
      for (const r of res.results) if (!r.pass) console.log('FAILED ' + r.name + ' :: ' + r.detail);
      app.exit(res.failed === 0 ? 0 : 1);
    } catch (e) {
      try { fs.mkdirSync(selfTestDir, { recursive: true }); fs.writeFileSync(path.join(selfTestDir, 'selftest-error.txt'), String(e && e.stack || e)); } catch (e2) { /* ignore */ }
      console.error('SELFTEST ERROR', e);
      app.exit(2);
    }
  });
} else {
const gotLock = app.requestSingleInstanceLock();
if (!gotLock) {
  app.quit();
} else {
  app.on('second-instance', () => {
    if (mainWindow) {
      if (mainWindow.isMinimized()) mainWindow.restore();
      mainWindow.focus();
    }
  });

  app.whenReady().then(() => {
    store = getStore();
    strategy.load(store.parseStats);
    parseDiag.load(store.parseDiag);
    try {
      const cleaned = AutoClean.runOnStart(store);
      if (cleaned.removed > 0) console.log('[autoclean] removed=' + cleaned.removed + ' freed=' + cleaned.freed);
    } catch (e) { /* ignore */ }
    // 解析规则热更新：先加载内置/缓存，再后台拉取远端规则包（不影响首屏）
    Rules.init({ cacheDir: app.getPath('userData') });
    Rules.refresh().catch(() => {});
    downloader = new Downloader();
    downloader.on('update', (tasks) => {
      if (mainWindow && !mainWindow.isDestroyed()) mainWindow.webContents.send('tasks:update', tasks);
    });
    registerIpc();
    createWindow();
    // 窗口就绪后启动队列，避免早期事件丢失
    mainWindow.webContents.once('did-finish-load', () => {
      setTimeout(() => downloader.init(), 300);
    });
    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow();
    });
  });

  app.on('window-all-closed', () => {
    if (store) store.saveNow();
    // macOS 惯例：关闭窗口后留在 Dock，点击图标再由 activate 重新创建窗口
    if (process.platform !== 'darwin') app.quit();
  });

  app.on('before-quit', () => {
    if (store) store.saveNow();
  });
}
}
