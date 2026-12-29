'use strict';
/**
 * 下载队列：并发控制 / 断点续传 / 暂停恢复 / HLS(含 AES-128) / DASH 音视频合流
 * 对应鸿蒙版 service/Downloader.ets
 */
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { EventEmitter } = require('events');
const HTTP = require('./http');
const FF = require('./ffmpeg');
const { getStore } = require('./store');
const { UA_IOS, UA_PC } = HTTP;
const Rules = require('./rules');

function sanitizeName(s) {
  let name = String(s || 'video').replace(/[\\/:*?"<>|\r\n\t]/g, ' ').replace(/\s+/g, ' ').trim();
  name = name.replace(/^\.+/, '').slice(0, 50);
  return name || ('video_' + Date.now());
}

function guessUa(url, platform) {
  if (/bilivideo\.com|hdslb\.com|bilibili/i.test(url) || /bilivideo/i.test(url)) return { ua: UA_PC, referer: 'https://www.bilibili.com/' };
  if (/googlevideo\.com/i.test(url)) return { ua: UA_IOS, referer: 'https://www.youtube.com/' };
  if (platform === 'youtube') return { ua: UA_IOS, referer: 'https://www.youtube.com/' };
  if (platform === 'bilibili') return { ua: UA_PC, referer: 'https://www.bilibili.com/' };
  if (platform === 'xigua') return { ua: UA_IOS, referer: 'https://www.ixigua.com/' };
  if (platform === 'weibo') return { ua: UA_IOS, referer: 'https://m.weibo.cn/' };
  if (platform === 'xhs') return { ua: UA_IOS, referer: 'https://www.xiaohongshu.com/' };
  if (platform === 'csdn') return { ua: UA_PC, referer: 'https://edu.csdn.net/' };
  if (platform === 'wenku') return { ua: UA_PC, referer: 'https://wenku.baidu.com/' };
  return { ua: UA_IOS, referer: 'https://www.douyin.com/' };
}

function isHls(u) { return /\.m3u8/i.test(String(u || '')); }

function isSigExpired(msg) {
  return /\b(403|410)\b/.test(String(msg || ''));
}

function isTransientMsg(msg) {
  const m = String(msg || '').toLowerCase();
  return m.indexOf('timeout') >= 0 || m.indexOf('timed out') >= 0 || m.indexOf('超时') >= 0 ||
    m.indexOf('econnreset') >= 0 || m.indexOf('enotfound') >= 0 || m.indexOf('econnrefused') >= 0 ||
    m.indexOf('network') >= 0 || m.indexOf('socket') >= 0 || m.indexOf('连接失败') >= 0 ||
    m.indexOf('failed to connect') >= 0 || m.indexOf('下载不完整') >= 0 || m.indexOf('下载中断') >= 0;
}

function resolveUrl(base, rel) {
  try { return new URL(rel, base).href; } catch (e) { return rel; }
}

function parseAttrs(s) {
  const out = {};
  const re = /([A-Z0-9-]+)=("([^"]*)"|[^,]*)/gi;
  let m;
  while ((m = re.exec(s)) !== null) {
    out[m[1].toUpperCase()] = m[3] !== undefined ? m[3] : m[2];
  }
  return out;
}

/** 解析 m3u8：返回 {variants:[{url,bw,res}], audio:[{url,group}], segments:[...], key:{uri,iv}, seq} */
function parseM3u8(text, baseUrl) {
  const lines = String(text || '').split(/\r?\n/).map((l) => l.trim()).filter(Boolean);
  const variants = [];
  const audio = [];
  const segments = [];
  let key = null;
  let seq = 0;
  let pendingStream = null;
  let pendingAudio = null;
  let hasMaster = false;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    if (line.startsWith('#EXT-X-STREAM-INF')) {
      hasMaster = true;
      pendingStream = parseAttrs(line.slice(18));
    } else if (line.startsWith('#EXT-X-MEDIA')) {
      const a = parseAttrs(line.slice(13));
      if (a.TYPE === 'AUDIO' && a.URI && a.URI !== '') {
        const au = { url: resolveUrl(baseUrl, a.URI), group: a['GROUP-ID'] || '', def: a.DEFAULT === 'YES' };
        if (!audio.some((x) => x.url === au.url)) audio.push(au);
      }
    } else if (line.startsWith('#EXT-X-KEY')) {
      const a = parseAttrs(line.slice(11));
      if (a.METHOD && a.METHOD !== 'NONE') key = { uri: a.URI ? resolveUrl(baseUrl, a.URI) : '', iv: a.IV || '' };
    } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE')) {
      seq = parseInt(line.split(':')[1], 10) || 0;
    } else if (!line.startsWith('#')) {
      const url = resolveUrl(baseUrl, line);
      if (pendingStream) {
        let res = pendingStream.RESOLUTION || '';
        variants.push({ url, bw: Number(pendingStream.BANDWIDTH) || 0, res, group: pendingStream.AUDIO || '' });
        pendingStream = null;
      } else if (pendingAudio) {
        if (!audio.some((x) => x.url === url)) audio.push({ url, group: pendingAudio['GROUP-ID'] || '', def: pendingAudio.DEFAULT === 'YES' });
        pendingAudio = null;
      } else {
        segments.push({ url, seq: seq + segments.length, key });
      }
    }
  }
  return { hasMaster, variants, audio, segments, key, seq };
}

class Downloader extends EventEmitter {
  constructor() {
    super();
    this.active = new Map(); // taskId -> { stop }
    this._refreshed = new Set(); // 本次运行已刷新过签名地址的任务
    this._retryN = new Map(); // 瞬时网络错误自动重试次数
    this._emitTimer = null;
    this._pumping = false;
  }

  store() { return getStore(); }

  list() {
    return this.store().tasks;
  }

  changed() {
    const st = this.store();
    st.save();
    if (this._emitTimer) return;
    this._emitTimer = setTimeout(() => {
      this._emitTimer = null;
      this.emit('update', this.list());
    }, 220);
  }

  init() {
    const st = this.store();
    for (const t of st.tasks) {
      if (t.status === 'waiting') { /* queued */ }
    }
    this.pump();
  }

  /** 新建任务并入队 */
  create(item, opts) {
    opts = opts || {};
    const st = this.store();
    const url = opts.url || item.videoUrl;
    if (!url) return null;
    const audioUrl = opts.audioUrl !== undefined ? opts.audioUrl : (item.audioUrl || '');
    const kind = opts.kind || (item.images && item.images.length && !item.videoUrl ? 'image' : 'video');
    const platform = item.platform || 'generic';
    const title = opts.title || item.title || '视频';
    let base = sanitizeName(title);
    if (kind === 'image' && opts.imageIndex !== undefined) base = sanitizeName(title) + '_' + (opts.imageIndex + 1);
    let ext = '.mp4';
    if (kind === 'image') {
      const dm = /^data:image\/(png|jpe?g);base64,/i.exec(String(url || ''));
      const mm = dm ? null : /\.(png|webp|jpeg|jpg)(\?|$)/i.exec(String(url || ''));
      ext = dm ? ('.' + dm[1].toLowerCase().replace('jpeg', 'jpg')) : (mm ? ('.' + mm[1].toLowerCase().replace('jpeg', 'jpg')) : '.jpg');
    }
    else if (isHls(url)) ext = '.mp4';
    else {
      const m = /\.(mp4|mov|m4v|webm|flv|ts)(\?|$)/i.exec(url);
      if (m) ext = '.' + m[1].toLowerCase();
      if (audioUrl) ext = '.mp4';
    }
    // 文件名去重
    let fileName = base + ext;
    let n = 1;
    const used = new Set(st.tasks.map((t) => t.fileName));
    while (used.has(fileName) || fs.existsSync(path.join(st.downloadDir, fileName))) {
      fileName = base + '_' + (++n) + ext;
    }
    const altUrls = [];
    if (Array.isArray(opts.altUrls)) {
      for (const u of opts.altUrls) if (typeof u === 'string' && u.length > 10 && u !== url && altUrls.indexOf(u) < 0) altUrls.push(u);
    } else if (Array.isArray(item.variants)) {
      for (const vv of item.variants) {
        for (const u of [vv && vv.url].concat((vv && vv.backups) || [])) {
          if (typeof u === 'string' && u.length > 10 && u !== url && altUrls.indexOf(u) < 0) altUrls.push(u);
        }
      }
    }
    const task = {
      id: 't' + Date.now().toString(36) + Math.random().toString(36).slice(2, 7),
      title,
      platform,
      platformName: opts.platformName || item.platformName || '',
      url, audioUrl,
      backups: Array.isArray(opts.backups) ? opts.backups : (Array.isArray(item.backups) ? item.backups : []),
      audioBackups: Array.isArray(opts.audioBackups) ? opts.audioBackups : (Array.isArray(item.audioBackups) ? item.audioBackups : []),
      altUrls,
      sourceUrl: item.sourceUrl || opts.sourceUrl || '',
      variantLabel: opts.variantLabel || '',
      variantHeight: Number(opts.variantHeight) || 0,
      referer: item.referer || '',
      kind,
      stage: '排队中',
      filePath: path.join(st.downloadDir, fileName),
      fileName,
      totalBytes: 0,
      downloadedBytes: 0,
      segDone: 0,
      segTotal: 0,
      cover: opts.cover !== undefined ? opts.cover : (item.cover || ''),
      status: 'waiting',
      error: '',
      createdAt: Date.now(),
      outPaths: []
    };
    st.tasks.unshift(task);
    this.changed();
    this.pump();
    return task;
  }

  /** 把解析结果按选定变体/合集分集加入队列 */
  addFromItem(item, variantIndex) {
    const vi = variantIndex || 0;
    const v = item.variants && item.variants[vi] ? item.variants[vi] : null;
    const url = v ? v.url : item.videoUrl;
    if (!url) return null;
    return this.create(Object.assign({}, item, { videoUrl: url }), {
      url,
      backups: v ? (v.backups || []) : [],
      audioUrl: v ? (v.audioUrl || item.audioUrl || '') : (item.audioUrl || ''),
      audioBackups: v ? (v.audioBackups || []) : [],
      variantLabel: v ? (v.label || '') : '',
      variantHeight: v ? Number(v.height) || 0 : 0
    });
  }

  pump() {
    if (this._pumping) return;
    const st = this.store();
    const conc = Math.max(1, Math.min(6, Number(st.settings.concurrency) || 2));
    while (this.active.size < conc) {
      const next = st.tasks.find((t) => t.status === 'waiting' && !this.active.has(t.id));
      if (!next) break;
      this._run(next);
    }
  }

  async _run(task) {
    const ctrl = { stop: false };
    this.active.set(task.id, ctrl);
    task._ctrl = ctrl;
    task.status = 'downloading';
    task.error = '';
    task.stage = '准备下载…';
    this._refreshed.delete(task.id);
    this.changed();
    try {
      if (task.kind === 'image') {
        const isWk = task.platform === 'wenku';
        const hdr = isWk
          ? { ua: UA_PC, referer: task.referer || 'https://wenku.baidu.com/', cookie: String(this.store().settings.cookieBaidu || '') }
          : { ua: UA_IOS, referer: task.referer, cookie: '' };
        await this._downloadSimple(task, ctrl, hdr);
      } else if (isHls(task.url)) {
        await this._downloadHlsSafe(task, ctrl);
      } else if (task.audioUrl) {
        await this._downloadDash(task, ctrl);
      } else {
        await this._downloadSimple(task, ctrl, this._headers(task, task.url));
      }
      if (ctrl.stop) {
        task.status = 'paused';
      } else if (task.status === 'done') {
        this._retryN.delete(task.id);
        this._refreshed.delete(task.id);
      }
    } catch (e) {
      if (!ctrl.stop && !task._removed) {
        const msg = e && e.message ? e.message : String(e);
        const n = this._retryN.get(task.id) || 0;
        if (task.kind !== 'image' && isTransientMsg(msg) && n < 2) {
          this._retryN.set(task.id, n + 1);
          // 指数退避 + 20% 抖动：第 1 次约 0.8s，第 2 次约 1.6s，避免同时失败的任务扎堆重试
          const delayMs = Math.round(800 * Math.pow(2, n) * (0.8 + Math.random() * 0.4));
          task.status = 'waiting';
          task.stage = '网络异常，' + (delayMs / 1000).toFixed(1) + ' 秒后自动重试 ' + (n + 1) + '/2';
          task.error = '';
          try { await HTTP.sleep(delayMs); } catch (e2) { /* ignore */ }
        } else {
          task.status = 'failed';
          task.error = msg;
          task.stage = '下载失败';
        }
      }
    }
    delete task._ctrl;
    this.active.delete(task.id);
    this.changed();
    this.pump();
  }

  _headers(task, url) {
    const h = guessUa(url, task.platform);
    const pol = Rules.downloadPolicy(task.platform);
    return {
      ua: pol.ua || h.ua,
      referer: task.referer || pol.referer || h.referer,
      cookie: ''
    };
  }

  _urlList(primary, backups, alts) {
    const out = [];
    const add = (u) => { if (typeof u === 'string' && u.length > 10 && out.indexOf(u) < 0) out.push(u); };
    add(primary);
    if (Array.isArray(backups)) backups.forEach(add);
    if (Array.isArray(alts)) alts.forEach(add);
    return out;
  }

  /** 依次尝试主地址与备用地址；HTTP 错误时清理残留并换下一条线路 */
  async _tryUrls(task, ctrl, urls, filePath, hdr, onProgress) {
    let lastErr = '';
    for (let i = 0; i < urls.length; i++) {
      if (ctrl.stop || task._removed) return { error: '', paused: true, total: 0 };
      const res = await HTTP.downloadResume(urls[i], filePath, {
        ua: hdr.ua, referer: hdr.referer, cookie: hdr.cookie || '',
        isStopped: () => ctrl.stop || task._removed,
        onProgress
      });
      if (res.paused) return res;
      if (!res.error) return res;
      lastErr = res.error;
      if (/^HTTP \d{3}/.test(res.error)) {
        try { if (fs.existsSync(filePath)) fs.unlinkSync(filePath); } catch (e) { /* ignore */ }
      }
    }
    return { error: lastErr || '无可用下载地址', paused: false, total: 0 };
  }

  /** 使用当前解析链路（原生 + 对应平台页面兜底）重新获取视频信息 */
  async _reparseForRefresh(task) {
    const { Parser } = require('./parsers');
    const WebParse = require('./webparse');
    const platform = task.platform || 'generic';
    const st = this.store();
    const hasVideo = (x) => !!(x && ((x.variants && x.variants.length) || x.videoUrl));
    let it = null;
    try { it = await Parser.parseNative(task.sourceUrl, platform, st.settings); } catch (e) { it = null; }
    if (hasVideo(it)) return it;
    try {
      if (platform === 'bilibili') {
        const r = await WebParse.runBiliWeb(task.sourceUrl);
        if (r) {
          const o = JSON.parse(r);
          const meta = o.meta || {};
          const pj = JSON.parse(o.raw);
          it = Parser.buildBiliFromPlayData(pj.data, {
            bvid: meta.bvid, t: meta.t || meta.bvid, dur: meta.dur || 0,
            author: meta.author || '', cover: meta.cover || '',
            col: meta.col || [], colTitle: meta.colTitle || ''
          });
        }
      } else if (platform === 'xhs') {
        const raw = await WebParse.runXhsWeb(task.sourceUrl);
        const a = Parser.buildFromXhsWeb(raw, task.sourceUrl);
        if (hasVideo(a)) return a;
      } else if (platform === 'weibo') {
        const raw = await WebParse.runWeibo(task.sourceUrl);
        const a = Parser.buildFromWeibo(raw);
        if (hasVideo(a)) return a;
      } else if (platform === 'xigua') {
        const raw = await WebParse.runXiguaWeb(task.sourceUrl);
        const a = Parser.buildFromXigua(raw);
        if (hasVideo(a)) return a;
      } else if (platform === 'youtube') {
        const raw = await WebParse.runYoutube(task.sourceUrl);
        const a = Parser.buildFromYoutube(raw, '');
        if (hasVideo(a)) return a;
      } else {
        const raw = await WebParse.runGenericWeb(task.sourceUrl);
        const a = await Parser.buildFromWeb(raw, task.sourceUrl);
        if (hasVideo(a)) return a;
      }
    } catch (e) { /* ignore */ }
    return hasVideo(it) ? it : null;
  }

  /** 直链 403/410 失效时清缓存并重新解析 sourcePage，按原清晰度取新地址/备用线路/音轨 */
  async _refreshTaskUrls(task) {
    if (!task.sourceUrl || !task.sourceUrl.length) return null;
    if (this._refreshed.has(task.id)) return null;
    this._refreshed.add(task.id);
    try { const { Parser } = require('./parsers'); if (Parser.clearCache) Parser.clearCache(); } catch (e) { /* ignore */ }
    let it = null;
    try { it = await this._reparseForRefresh(task); } catch (e) { it = null; }
    if (!it) return null;
    const vs = Array.isArray(it.variants) ? it.variants : [];
    const altUrls = [];
    for (const vv of vs) {
      for (const u of [vv && vv.url].concat((vv && vv.backups) || [])) {
        if (typeof u === 'string' && u.length > 10 && altUrls.indexOf(u) < 0) altUrls.push(u);
      }
    }
    let v = null;
    if (vs.length) {
      if (task.variantLabel) v = vs.find((x) => x.label === task.variantLabel) || null;
      if (!v && task.variantHeight) v = vs.find((x) => Number(x.height) === Number(task.variantHeight)) || null;
      if (!v && task.url) v = vs.find((x) => x.url === task.url) || null;
      if (!v) v = vs[0];
    }
    if (v) {
      return {
        url: v.url,
        backups: v.backups || [],
        audioUrl: v.audioUrl || it.audioUrl || '',
        audioBackups: v.audioBackups || it.audioBackups || [],
        altUrls: altUrls.filter((u) => u !== v.url),
        variantLabel: v.label || task.variantLabel || '',
        height: Number(v.height) || 0
      };
    }
    if (it.videoUrl) {
      return {
        url: it.videoUrl,
        backups: it.backups || [],
        audioUrl: it.audioUrl || '',
        audioBackups: it.audioBackups || [],
        altUrls: altUrls.filter((u) => u !== it.videoUrl),
        variantLabel: task.variantLabel || '',
        height: task.variantHeight || 0
      };
    }
    return null;
  }

  _applyRefreshed(task, rv) {
    task.url = rv.url;
    task.backups = rv.backups || [];
    task.altUrls = rv.altUrls || [];
    if (rv.audioUrl) task.audioUrl = rv.audioUrl;
    if (rv.audioBackups && rv.audioBackups.length) task.audioBackups = rv.audioBackups;
    if (rv.variantLabel) task.variantLabel = rv.variantLabel;
    if (rv.height) task.variantHeight = rv.height;
  }

  async _downloadSimple(task, ctrl, hdr) {
    // 道客巴巴等页面通道返回的 canvas dataURL 试读页：直接解码落盘
    if (/^data:image\//i.test(task.url)) {
      const dm = /^data:image\/[a-z0-9.+-]+;base64,(.+)$/i.exec(task.url);
      if (!dm) throw new Error('图片数据格式异常');
      const buf = Buffer.from(dm[1], 'base64');
      fs.writeFileSync(task.filePath, buf);
      task.downloadedBytes = buf.length;
      task.totalBytes = buf.length;
      task.status = 'done';
      task.stage = '已完成';
      task.outPaths = [task.filePath];
      return;
    }
    const run = async () => {
      hdr = this._headers(task, task.url);
      const urls = this._urlList(task.url, task.backups, task.altUrls);
      return await this._tryUrls(task, ctrl, urls, task.filePath, hdr, (received, total) => {
        task.downloadedBytes = received;
        if (total > 0) task.totalBytes = total;
        const pct = total > 0 ? Math.floor(received / total * 100) : 0;
        task.stage = '下载中 ' + pct + '%' + (total > 0 ? ' · ' + fmtBytes(received) + ' / ' + fmtBytes(total) : ' · ' + fmtBytes(received));
        this.changed();
      });
    };
    let res = await run();
    if (res.paused) return;
    if (res.error) {
      const shouldRefresh = isSigExpired(res.error) || task.platform === 'bilibili';
      if (shouldRefresh) {
        const rv = await this._refreshTaskUrls(task);
        if (rv) {
          this._applyRefreshed(task, rv);
          try { if (fs.existsSync(task.filePath)) fs.unlinkSync(task.filePath); } catch (e) { /* ignore */ }
          this.changed();
          res = await run();
          if (res.paused) return;
        }
      }
    }
    if (res.error) {
      if (isHls(task.url)) {
        await this._downloadHlsSafe(task, ctrl);
        return;
      }
      throw new Error(res.error + (task.platform === 'bilibili' ? '（已尝试备用线路，仍未成功）' : ''));
    }
    // 校验是否误把 m3u8 文本当视频下了
    if (isHls(task.url) === false) {
      try {
        const fd = fs.openSync(task.filePath, 'r');
        const buf = Buffer.alloc(16);
        const n = fs.readSync(fd, buf, 0, 16, 0);
        fs.closeSync(fd);
        if (n >= 7 && buf.toString('latin1', 0, 7) === '#EXTM3U') {
          fs.unlinkSync(task.filePath);
          await this._downloadHlsSafe(task, ctrl);
          return;
        }
      } catch (e) { /* ignore */ }
    }
    task.status = 'done';
    task.stage = '已完成';
    if (task.totalBytes === 0) task.totalBytes = res.total || task.downloadedBytes;
    task.outPaths = [task.filePath];
    // 下载完成的文件如果是 .ts/.m4a 等保持原名，播放用 media 协议即可
  }

  async _downloadDash(task, ctrl) {
    const vPath = task.filePath + '.v.mp4';
    const aPath = task.filePath + '.a.m4a';
    const runVideo = async () => {
      task.stage = '下载视频流…';
      this.changed();
      const hV = this._headers(task, task.url);
      return await this._tryUrls(task, ctrl, this._urlList(task.url, task.backups, task.altUrls), vPath, hV, (received, total) => {
        task.downloadedBytes = received;
        if (total > 0) task.totalBytes = total;
        const pct = total > 0 ? Math.floor(received / total * 100) : 0;
        task.stage = '下载视频流 ' + pct + '% · ' + fmtBytes(received);
        this.changed();
      });
    };
    let resV = await runVideo();
    if (resV.paused) return;
    if (resV.error) {
      if (isSigExpired(resV.error) || task.platform === 'bilibili') {
        const rv = await this._refreshTaskUrls(task);
        if (rv) {
          this._applyRefreshed(task, rv);
          try { if (fs.existsSync(vPath)) fs.unlinkSync(vPath); } catch (e) { /* ignore */ }
          this.changed();
          resV = await runVideo();
          if (resV.paused) return;
        }
      }
      if (resV.error) throw new Error('视频流 ' + resV.error + (task.platform === 'bilibili' ? '（已尝试备用线路）' : ''));
    }
    const vSize = fs.existsSync(vPath) ? fs.statSync(vPath).size : 0;
    const runAudio = async () => {
      task.stage = '下载音频流…';
      this.changed();
      const hA = this._headers(task, task.audioUrl);
      return await this._tryUrls(task, ctrl, this._urlList(task.audioUrl, task.audioBackups), aPath, hA, (received, total) => {
        task.downloadedBytes = vSize + received;
        if (total > 0) task.totalBytes = vSize + total;
        const pct = total > 0 ? Math.floor(received / total * 100) : 0;
        task.stage = '下载音频流 ' + pct + '% · ' + fmtBytes(received);
        this.changed();
      });
    };
    let resA = await runAudio();
    if (resA.paused) return;
    if (resA.error) {
      if (isSigExpired(resA.error) || task.platform === 'bilibili') {
        const ra = await this._refreshTaskUrls(task);
        if (ra && (ra.audioUrl || ra.url)) {
          this._applyRefreshed(task, ra);
          try { if (fs.existsSync(aPath)) fs.unlinkSync(aPath); } catch (e) { /* ignore */ }
          this.changed();
          resA = await runAudio();
          if (resA.paused) return;
        }
      }
      if (resA.error) throw new Error('音频流 ' + resA.error + (task.platform === 'bilibili' ? '（已尝试备用线路）' : ''));
    }
    await this._mux(task, ctrl, ['-i', vPath, '-i', aPath, '-c', 'copy', '-shortest'], vPath, aPath);
  }

  async _mux(task, ctrl, inputArgs, vPath, aPath) {
    task.status = 'muxing';
    task.stage = '合并音视频…';
    this.changed();
    const out = task.filePath;
    // 尝试流复制合流
    const base = ['-hide_banner', '-y', '-nostats', '-loglevel', 'error'].concat(inputArgs);
    let r = await spawnCapture(base.concat(['-movflags', '+faststart', out]));
    if (r.code !== 0 || !fs.existsSync(out) || fs.statSync(out).size < 100) {
      // 编码不兼容（如 AV1/VP9/Opus）：重编码兜底
      try { if (fs.existsSync(out)) fs.unlinkSync(out); } catch (e) { /* ignore */ }
      const args2 = ['-hide_banner', '-y', '-nostats', '-loglevel', 'error'].concat(inputArgs)
        .concat(['-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-pix_fmt', 'yuv420p',
          '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', out]);
      r = await spawnCapture(args2);
    }
    if (r.code !== 0 || !fs.existsSync(out)) {
      throw new Error('合并失败: ' + (r.err || '').slice(-160));
    }
    try { fs.unlinkSync(vPath); } catch (e) { /* ignore */ }
    try { fs.unlinkSync(aPath); } catch (e) { /* ignore */ }
    task.status = 'done';
    task.stage = '已完成';
    task.downloadedBytes = task.totalBytes = fs.statSync(out).size;
    task.outPaths = [out];
  }

  async _downloadHlsSafe(task, ctrl) {
    try {
      return await this._downloadHls(task, ctrl);
    } catch (e) {
      if (ctrl.stop || task._removed) throw e;
      const msg = e && e.message ? e.message : String(e);
      if (!isSigExpired(msg) || !task.sourceUrl) throw e;
      const rv = await this._refreshTaskUrls(task);
      if (!rv) throw e;
      const oldUrl = task.url;
      this._applyRefreshed(task, rv);
      if (task.url === oldUrl) {
        // 即使签名地址相同，也清理分片后重试一次
      }
      try { fs.rmSync(task.filePath + '.hls', { recursive: true, force: true }); } catch (e2) { /* ignore */ }
      task.downloadedBytes = 0;
      task.totalBytes = 0;
      task.segDone = 0;
      task.segTotal = 0;
      console.log('[dl] hls url refreshed: ' + (oldUrl || '').slice(0, 60) + ' -> ' + (task.url || '').slice(0, 60));
      this.changed();
      return await this._downloadHls(task, ctrl);
    }
  }

  async _downloadHls(task, ctrl) {
    // 支持变体标记：#ykh=短边（HLS 选档）以及 #https://...（YouTube HLS 对应音轨）
    const rawTaskUrl = String(task.url || '');
    let masterUrl = rawTaskUrl;
    let wantH = 0;
    let fragAudio = '';
    const hashIdx = rawTaskUrl.indexOf('#');
    if (hashIdx > 0) {
      const frag = rawTaskUrl.slice(hashIdx + 1);
      masterUrl = rawTaskUrl.slice(0, hashIdx);
      const ym = /^ykh=(\d+)/.exec(frag);
      if (ym) wantH = Number(ym[1]) || 0;
      else if (/^https?:\/\//.test(frag)) fragAudio = frag;
    }
    const hdr = this._headers(task, masterUrl);
    if (task.platform === 'youtube') hdr.ua = UA_PC;
    const dir = task.filePath + '.hls';
    fs.mkdirSync(dir, { recursive: true });
    task.stage = '读取 HLS 播放列表…';
    this.changed();
    const masterResp = await HTTP.getText(masterUrl, hdr.ua, hdr.referer, '', 20000);
    if (!masterResp.ok) throw new Error('播放列表读取失败 HTTP ' + masterResp.code);
    let plUrl = masterUrl;
    let plText = masterResp.body;
    let pl = parseM3u8(plText, plUrl);
    let audioUrl = '';
    if (pl.hasMaster) {
      if (pl.variants.length === 0) throw new Error('HLS 主列表没有可用清晰度');
      // 优先 1080P 以内最高码率；指定 #ykh 时按指定档位选
      const scored = pl.variants.map((v) => {
        let h = 0;
        const m = /x(\d+)$/i.exec(v.res);
        if (m) h = Number(m[1]);
        return Object.assign({ h }, v);
      }).sort((a, b) => (b.h - a.h) || (b.bw - a.bw));
      let pick;
      if (wantH > 0) {
        pick = scored.find((v) => v.h === wantH) || scored.find((v) => v.h > 0 && v.h <= wantH) || scored[scored.length - 1];
      } else {
        pick = scored.find((v) => v.h > 0 && v.h <= 1080) || scored[scored.length - 1];
        if (scored[0].h <= 1080) pick = scored[0];
      }
      if (pl.audio && pl.audio.length) {
        const grp = pick.group || '';
        const au = (grp && pl.audio.find((a) => a.group === grp && a.def)) ||
          (grp && pl.audio.find((a) => a.group === grp)) ||
          pl.audio.find((a) => a.def) || pl.audio[0];
        audioUrl = au.url;
      }
      plUrl = pick.url;
      const r2 = await HTTP.getText(plUrl, hdr.ua, hdr.referer, '', 20000);
      if (!r2.ok) throw new Error('子播放列表读取失败 HTTP ' + r2.code);
      plText = r2.body;
      pl = parseM3u8(plText, plUrl);
      if (!audioUrl && pl.audio && pl.audio.length) {
        const au = pl.audio.find((a) => a.def) || pl.audio[0];
        audioUrl = au.url;
      }
    }
    if (fragAudio) audioUrl = fragAudio;
    if (pl.segments.length === 0) throw new Error('HLS 播放列表没有分片');
    // AES key
    let keyBuf = null;
    const firstKey = pl.segments.find((s) => s.key) ? pl.segments.find((s) => s.key).key : null;
    if (firstKey && firstKey.uri) {
      const kr = await HTTP.getBuf(firstKey.uri, hdr.ua, hdr.referer, '', 20000);
      if (!kr.ok) throw new Error('HLS 解密密钥获取失败');
      keyBuf = kr.buf;
    }
    task.segTotal = pl.segments.length;
    task.segDone = 0;
    task.stage = '下载分片 0/' + task.segTotal;
    this.changed();

    const concurrency = 4;
    let nextIdx = 0;
    let failedErr = null;
    const worker = async () => {
      while (true) {
        if (ctrl.stop || task._removed || failedErr) return;
        const i = nextIdx++;
        if (i >= pl.segments.length) return;
        const seg = pl.segments[i];
        const segFile = path.join(dir, String(i).padStart(5, '0') + '.ts');
        let ok = false, lastErr = '';
        for (let attempt = 0; attempt < 3 && !ok; attempt++) {
          if (ctrl.stop || task._removed) return;
          try {
            const r = await HTTP.getBuf(seg.url, hdr.ua, hdr.referer, '', 30000);
            if (!r.ok) throw new Error('HTTP ' + r.code);
            let data = r.buf;
            const k = seg.key;
            if (k && k.uri && keyBuf) {
              let iv;
              if (k.iv) {
                iv = Buffer.from(k.iv.replace(/^0x/i, '').padStart(32, '0'), 'hex');
              } else {
                iv = Buffer.alloc(16);
                iv.writeUInt32BE(Math.floor(seg.seq / 4294967296), 8);
                iv.writeUInt32BE(seg.seq % 4294967296, 12);
              }
              try {
                const d = crypto.createDecipheriv('aes-128-cbc', keyBuf, iv);
                data = Buffer.concat([d.update(data), d.final()]);
              } catch (e) { /* 非加密或填充异常保留原数据 */ }
            }
            if (!data || data.length === 0) throw new Error('分片内容为空');
            fs.writeFileSync(segFile, data);
            ok = true;
          } catch (e) {
            lastErr = e && e.message ? e.message : String(e);
            // 分片重试同样指数退避 + 抖动（约 0.3s / 0.6s）
            await HTTP.sleep(Math.round(300 * Math.pow(2, attempt) * (0.8 + Math.random() * 0.4)));
          }
        }
        if (!ok) { failedErr = new Error('分片下载失败: ' + lastErr); return; }
        task.segDone++;
        task.stage = '下载分片 ' + task.segDone + '/' + task.segTotal;
        this.changed();
      }
    };
    await Promise.all(Array.from({ length: concurrency }, () => worker()));
    if (ctrl.stop || task._removed) return;
    if (failedErr) throw failedErr;

    // 合并分片为单个 TS
    task.stage = '合并分片…';
    this.changed();
    const vTs = path.join(dir, 'video.ts');
    const outFd = fs.openSync(vTs, 'w');
    for (let i = 0; i < pl.segments.length; i++) {
      const segFile = path.join(dir, String(i).padStart(5, '0') + '.ts');
      try {
        const buf = fs.readFileSync(segFile);
        fs.writeSync(outFd, buf, 0, buf.length, null);
        fs.unlinkSync(segFile);
      } catch (e) { /* ignore */ }
    }
    fs.closeSync(outFd);

    let aTs = '';
    if (audioUrl) {
      try {
        let ar = await HTTP.getText(audioUrl, hdr.ua, hdr.referer, '', 20000);
        let aBase = audioUrl;
        if (!ar.ok) {
          if (ar.code === 403 || ar.code === 410) throw new Error('音频列表读取失败 HTTP ' + ar.code);
        } else {
          let apl = parseM3u8(ar.body, aBase);
          // 音频列表也可能是主列表：取第一个子列表
          if (apl.hasMaster && apl.variants.length) {
            const au0 = apl.audio && apl.audio.length ? apl.audio[0] : null;
            aBase = apl.variants[0].url;
            ar = await HTTP.getText(aBase, hdr.ua, hdr.referer, '', 20000);
            if (!ar.ok) {
              if (ar.code === 403 || ar.code === 410) throw new Error('音频列表读取失败 HTTP ' + ar.code);
            } else {
              apl = parseM3u8(ar.body, aBase);
              apl.audio = apl.audio && apl.audio.length ? apl.audio : (au0 ? [au0] : []);
            }
          }
          const aKeyUri = (apl.segments.find((sg) => sg.key && sg.key.uri) || {}).key;
          let aKey = null;
          if (aKeyUri) {
            const kr = await HTTP.getBuf(aKeyUri.uri, hdr.ua, hdr.referer, '', 20000);
            if (kr.ok) aKey = kr.buf;
          }
          aTs = path.join(dir, 'audio.ts');
          const afd = fs.openSync(aTs, 'w');
          for (const seg of apl.segments) {
            if (ctrl.stop) { fs.closeSync(afd); return; }
            const r = await HTTP.getBuf(seg.url, hdr.ua, hdr.referer, '', 30000);
            if (!r.ok) {
              if (r.code === 403 || r.code === 410) {
                fs.closeSync(afd);
                throw new Error('音频分片读取失败 HTTP ' + r.code);
              }
              continue;
            }
            let data = r.buf;
            const k = seg.key;
            if (k && k.uri && aKey) {
              try {
                let iv;
                if (k.iv) iv = Buffer.from(k.iv.replace(/^0x/i, '').padStart(32, '0'), 'hex');
                else { iv = Buffer.alloc(16); iv.writeUInt32BE(Math.floor(seg.seq / 4294967296), 8); iv.writeUInt32BE(seg.seq % 4294967296, 12); }
                const d = crypto.createDecipheriv('aes-128-cbc', aKey, iv);
                data = Buffer.concat([d.update(data), d.final()]);
              } catch (e) { /* 保留原数据 */ }
            }
            fs.writeSync(afd, data, 0, data.length, null);
          }
          fs.closeSync(afd);
          if (fs.statSync(aTs).size < 100) aTs = '';
        }
      } catch (e) {
        const em = e && e.message ? e.message : String(e);
        if (isSigExpired(em)) throw e;
        aTs = '';
      }
    }

    await this._muxHls(task, ctrl, vTs, aTs || '', dir);
  }

  async _muxHls(task, ctrl, vTs, aTs, dir) {
    task.status = 'muxing';
    task.stage = '合并为 MP4…';
    this.changed();
    const out = task.filePath;
    const args = ['-hide_banner', '-y', '-nostats', '-loglevel', 'error', '-i', vTs];
    if (aTs) args.push('-i', aTs);
    args.push('-c', 'copy');
    args.push('-bsf:a', 'aac_adtstoasc');
    if (aTs) args.push('-shortest');
    args.push('-movflags', '+faststart', out);
    let r = await spawnCapture(args);
    if (r.code !== 0 || !fs.existsSync(out) || fs.statSync(out).size < 100) {
      try { if (fs.existsSync(out)) fs.unlinkSync(out); } catch (e) { /* ignore */ }
      const a2 = ['-hide_banner', '-y', '-nostats', '-loglevel', 'error', '-i', vTs];
      if (aTs) a2.push('-i', aTs);
      a2.push('-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', out);
      r = await spawnCapture(a2);
    }
    if (r.code !== 0 || !fs.existsSync(out)) throw new Error('HLS 合并失败: ' + (r.err || '').slice(-160));
    try { fs.rmSync(dir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
    task.status = 'done';
    task.stage = '已完成';
    task.downloadedBytes = task.totalBytes = fs.statSync(out).size;
    task.outPaths = [out];
  }

  pause(id) {
    const st = this.store();
    const t = st.tasks.find((x) => x.id === id);
    if (!t) return false;
    if (t.status === 'waiting') {
      t.status = 'paused';
      t.stage = '已暂停';
    } else if (t.status === 'downloading' || t.status === 'muxing') {
      const ctrl = this.active.get(id);
      if (ctrl) ctrl.stop = true;
      t.status = 'paused';
      t.stage = '已暂停';
      if (t._ctrl) t._ctrl.stop = true;
    }
    this.changed();
    return true;
  }

  resume(id) {
    const st = this.store();
    const t = st.tasks.find((x) => x.id === id);
    if (!t) return false;
    if (t.status === 'paused' || t.status === 'failed') {
      t.status = 'waiting';
      t.error = '';
      t.stage = '排队中';
      this._retryN.delete(t.id);
      this._refreshed.delete(t.id);
      this.changed();
      this.pump();
    }
    return true;
  }

  remove(id) {
    const st = this.store();
    const idx = st.tasks.findIndex((x) => x.id === id);
    if (idx < 0) return false;
    const t = st.tasks[idx];
    t._removed = true;
    const ctrl = this.active.get(id);
    if (ctrl) ctrl.stop = true;
    if (t._ctrl) t._ctrl.stop = true;
    st.tasks.splice(idx, 1);
    this._retryN.delete(id);
    this._refreshed.delete(id);
    // 清理文件
    try { if (t.filePath && fs.existsSync(t.filePath)) fs.unlinkSync(t.filePath); } catch (e) { /* ignore */ }
    for (const suf of ['.v.mp4', '.a.m4a', '.ts']) {
      try { if (fs.existsSync(t.filePath + suf)) fs.unlinkSync(t.filePath + suf); } catch (e) { /* ignore */ }
    }
    try { if (fs.existsSync(t.filePath + '.hls')) fs.rmSync(t.filePath + '.hls', { recursive: true, force: true }); } catch (e) { /* ignore */ }
    this.changed();
    return true;
  }

  clearFinished() {
    const st = this.store();
    const keep = [];
    let removed = 0;
    for (const t of st.tasks) {
      if ((t.status === 'done' || t.status === 'failed') && !this.active.has(t.id)) {
        try { if (t.filePath && fs.existsSync(t.filePath)) fs.unlinkSync(t.filePath); } catch (e) { /* ignore */ }
        for (const p of (t.outPaths || [])) {
          try { if (p && fs.existsSync(p)) fs.unlinkSync(p); } catch (e) { /* ignore */ }
        }
        removed++;
      } else {
        keep.push(t);
      }
    }
    st.tasks = keep;
    this.changed();
    return removed;
  }

  removeAll() {
    for (const t of this.store().tasks.slice()) this.remove(t.id);
  }
}

function spawnCapture(args) {
  const { spawn } = require('child_process');
  const { FFMPEG } = FF.getBinaries();
  return new Promise((resolve) => {
    let err = '';
    let child;
    try {
      child = spawn(FFMPEG, args, { windowsHide: true });
    } catch (e) {
      resolve({ code: -1, err: e.message });
      return;
    }
    child.stderr.on('data', (d) => { err += d.toString(); });
    child.on('error', (e) => resolve({ code: -1, err: e.message }));
    child.on('close', (code) => resolve({ code, err }));
  });
}

function fmtBytes(n) {
  if (!n || n <= 0) return '0B';
  if (n < 1024) return n + 'B';
  if (n < 1048576) return (n / 1024).toFixed(1) + 'KB';
  if (n < 1073741824) return (n / 1048576).toFixed(1) + 'MB';
  return (n / 1073741824).toFixed(2) + 'GB';
}

module.exports = { Downloader, sanitizeName, fmtBytes, parseM3u8 };