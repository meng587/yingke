'use strict';
/**
 * 解析规则热更新：
 *  - 规则包托管在 GitHub / AtomGit 仓库 main 分支的 parser-rules.json
 *  - 启动时自动拉取并缓存到本机；失败则回退缓存 / 内置规则
 *  - 支持域名路由、标题/作者/封面/视频/图集提取正则、视频/图片排除正则、平台下载策略（UA/Referer/引擎）
 */
const fs = require('fs');
const path = require('path');
const HTTP = require('./http');

const GITHUB_REPO = 'meng587/yingke';
const ATOMGIT_REPO = 'ZhangMC666/yingke';
const SOURCES = [
  { name: 'AtomGit', url: 'https://api.atomgit.com/api/v5/repos/' + ATOMGIT_REPO + '/raw/parser-rules.json?ref=main' },
  { name: 'GitHub', url: 'https://raw.githubusercontent.com/' + GITHUB_REPO + '/main/parser-rules.json' }
];
const FIELDS = ['title', 'author', 'cover', 'video', 'images', 'excludeVideo', 'excludeImage'];
const MAX_PLATFORMS = 200;
const MAX_PATTERNS = 100;
const MAX_PATTERN_LEN = 500;

function emptyPack() {
  return { schema: 1, version: '', updatedAt: '', notes: '', platforms: {} };
}

function normalizeVersion(v) {
  return String(v === undefined || v === null ? '' : v).trim();
}

function versionNewer(a, b) {
  const A = normalizeVersion(a).match(/\d+/g) || [];
  const B = normalizeVersion(b).match(/\d+/g) || [];
  for (let i = 0; i < Math.max(A.length, B.length); i++) {
    const x = Number(A[i] || 0);
    const y = Number(B[i] || 0);
    if (x > y) return true;
    if (x < y) return false;
  }
  return false;
}

function strList(v, maxLen) {
  if (!Array.isArray(v)) return [];
  const out = [];
  for (const x of v) {
    const s = String(x === undefined || x === null ? '' : x).trim();
    if (!s || s.length > maxLen || out.indexOf(s) >= 0) continue;
    out.push(s);
    if (out.length >= MAX_PATTERNS) break;
  }
  return out;
}

function compilePatterns(list, errors) {
  const out = [];
  for (const pat of list || []) {
    if (pat.length > MAX_PATTERN_LEN) { errors.push('正则过长'); continue; }
    try {
      out.push(new RegExp(pat));
    } catch (e) {
      errors.push('非法正则: ' + pat.slice(0, 60));
    }
  }
  return out;
}

/** 校验并编译规则包；格式不合法时抛错，单条坏正则只忽略该条 */
function normalizePack(raw) {
  const obj = typeof raw === 'string' ? JSON.parse(raw) : raw;
  if (!obj || typeof obj !== 'object' || Array.isArray(obj)) throw new Error('规则包不是 JSON 对象');
  if (Number(obj.schema) !== 1) throw new Error('不支持的规则包 schema: ' + obj.schema);
  const pack = emptyPack();
  pack.version = normalizeVersion(obj.version) || '0';
  pack.updatedAt = String(obj.updatedAt || '');
  pack.notes = String(obj.notes || '').slice(0, 500);
  pack.errors = [];
  const src = obj.platforms && typeof obj.platforms === 'object' && !Array.isArray(obj.platforms) ? obj.platforms : {};
  const keys = Object.keys(src).slice(0, MAX_PLATFORMS);
  for (const key of keys) {
    if (!/^[a-z0-9_]{1,32}$/i.test(key)) continue;
    const rp = src[key];
    if (!rp || typeof rp !== 'object' || Array.isArray(rp)) continue;
    const out = {
      name: String(rp.name || '').slice(0, 40),
      zh: String(rp.zh || '').slice(0, 40),
      hosts: strList(rp.hosts, 120).map((h) => h.toLowerCase().replace(/^https?:\/\//, '').replace(/\/.*$/, '')),
      regex: {},
      download: { engine: '', ua: '', referer: '' }
    };
    const dl = rp.download && typeof rp.download === 'object' && !Array.isArray(rp.download) ? rp.download : null;
    if (dl) {
      const eng = String(dl.engine || '').trim();
      if (eng === 'stream' || eng === 'system') out.download.engine = eng;
      const ua = String(dl.ua || '').trim();
      if (ua && ua.length <= 300 && ua.indexOf('\n') < 0 && ua.indexOf('\r') < 0) out.download.ua = ua;
      const ref = String(dl.referer || '').trim();
      if (ref && ref.length <= 300 && /^https?:\/\//i.test(ref)) out.download.referer = ref;
    }
    for (const f of FIELDS) {
      const compiled = compilePatterns(strList(rp[f], MAX_PATTERN_LEN), pack.errors);
      if (compiled.length) out.regex[f] = compiled;
    }
    const hasDl = !!(out.download.engine || out.download.ua || out.download.referer);
    if (out.hosts.length || Object.keys(out.regex).length || hasDl) pack.platforms[key] = out;
  }
  // 规则文件可序列化版本（不包含 RegExp）
  pack.rawPlatforms = obj.platforms || {};
  return pack;
}

let current = null;
let compiled = {};
let info = { version: '', updatedAt: '', source: '内置', lastCheckAt: 0, error: '', notes: '' };
let cacheFile = '';
let bundledFile = path.join(__dirname, '..', '..', 'parser-rules.json');
let refreshPromise = null;
let autoTimer = null;
const AUTO_REFRESH_MS = 6 * 60 * 60 * 1000;

function setPack(pack, source) {
  // 规则包只保留纯数据部分用于再次解析/缓存
  current = pack;
  compiled = pack.platforms || {};
  info.version = pack.version || '';
  info.updatedAt = pack.updatedAt || '';
  info.notes = pack.notes || '';
  info.source = source || info.source;
  info.error = '';
  info.errors = pack.errors || [];
}

function applyRaw(raw, source) {
  const pack = normalizePack(raw);
  setPack(pack, source);
  return pack;
}

function applyBundled() {
  try {
    if (fs.existsSync(bundledFile)) {
      applyRaw(fs.readFileSync(bundledFile, 'utf8'), '内置');
    }
  } catch (e) { /* keep empty */ }
}

function loadCache(file) {
  if (!file || !fs.existsSync(file)) return false;
  try {
    const raw = fs.readFileSync(file, 'utf8');
    const pack = normalizePack(raw);
    if (versionNewer(pack.version, info.version)) {
      setPack(pack, '本机缓存');
      return true;
    }
  } catch (e) { /* ignore broken cache */ }
  return false;
}

function saveCache() {
  if (!cacheFile || !current) return;
  try {
    const dir = path.dirname(cacheFile);
    if (!fs.existsSync(dir)) fs.mkdirSync(dir, { recursive: true });
    const tmp = cacheFile + '.tmp';
    fs.writeFileSync(tmp, JSON.stringify(current.rawPlatforms ? Object.assign({}, current, { platforms: current.rawPlatforms, rawPlatforms: undefined, errors: undefined }) : current), 'utf8');
    fs.renameSync(tmp, cacheFile);
  } catch (e) { /* 缓存写入失败不影响内存规则 */ }
}

function init(opts) {
  const o = opts || {};
  if (o.cacheDir) cacheFile = path.join(o.cacheDir, 'parser-rules.json');
  if (o.bundledFile) bundledFile = o.bundledFile;
  applyBundled();
  loadCache(cacheFile);
  startAutoRefresh();
  return status();
}

/** 每 6 小时后台探测一次规则包；失败保留当前缓存与内置规则 */
function startAutoRefresh(intervalMs) {
  const ms = intervalMs || AUTO_REFRESH_MS;
  if (autoTimer) return;
  autoTimer = setInterval(() => { refresh().catch(() => {}); }, ms);
  if (autoTimer.unref) autoTimer.unref();
}

/** 超过 6 小时没检查才刷新 */
async function refreshIfStale(maxAgeMs) {
  const ms = maxAgeMs || AUTO_REFRESH_MS;
  if (info.lastCheckAt > 0 && Date.now() - info.lastCheckAt < ms) return status();
  return refresh();
}

/** 内置下载兜底：远端规则未配置或尚未拉到新规则包时也能正常工作 */
function builtinDownload(key) {
  if (key === 'tumblr') return { engine: 'stream', ua: 'WhatsApp/2.0', referer: 'https://www.tumblr.com/' };
  if (key === 'bilibili') return { engine: 'system', ua: '', referer: '' };
  return { engine: '', ua: '', referer: '' };
}

/** 平台下载策略：远端规则包优先，缺省字段回退内置策略 */
function downloadPolicy(platform) {
  const out = builtinDownload(platform);
  const rp = compiled[platform];
  const dl = rp && rp.download ? rp.download : null;
  if (dl) {
    if (dl.engine) out.engine = dl.engine;
    if (dl.ua) out.ua = dl.ua;
    if (dl.referer) out.referer = dl.referer;
  }
  return out;
}

function hostMatches(host, ruleHost) {
  const h = String(host || '').toLowerCase().replace(/:\d+$/, '');
  const rh = String(ruleHost || '').toLowerCase().trim();
  if (!h || !rh) return false;
  if (h === rh || h.endsWith('.' + rh)) return true;
  return rh.indexOf('.') < 0 && h.indexOf(rh) >= 0;
}

function hostPlatform(host) {
  const keys = Object.keys(compiled);
  for (const key of keys) {
    const hosts = compiled[key].hosts || [];
    for (const rh of hosts) {
      if (hostMatches(host, rh)) return key;
    }
  }
  return '';
}

function platform(key) {
  return compiled[key] || null;
}

function pick(body, platformKey, field) {
  const rp = compiled[platformKey];
  const pats = rp && rp.regex && rp.regex[field];
  if (!pats || !pats.length) return '';
  const text = String(body || '');
  for (const re of pats) {
    const m = re.exec(text);
    if (m && m[0]) {
      const v = m.length > 1 && m[1] !== undefined ? m[1] : m[0];
      if (v) return v;
    }
  }
  return '';
}

function pickAll(body, platformKey, field) {
  const rp = compiled[platformKey];
  const pats = rp && rp.regex && rp.regex[field];
  if (!pats || !pats.length) return [];
  const text = String(body || '');
  const out = [];
  for (const re of pats) {
    const g = new RegExp(re.source, re.flags.indexOf('g') >= 0 ? re.flags : re.flags + 'g');
    let m;
    while ((m = g.exec(text)) !== null) {
      const v = m.length > 1 && m[1] !== undefined ? m[1] : m[0];
      if (v && out.indexOf(v) < 0) out.push(v);
      if (out.length >= 50) return out;
      if (m[0].length === 0) g.lastIndex++;
    }
  }
  return out;
}

function isExcluded(value, platformKey, field) {
  const rp = compiled[platformKey];
  const pats = rp && rp.regex && rp.regex[field || 'excludeVideo'];
  if (!pats || !pats.length) return false;
  const s = String(value || '');
  for (const re of pats) if (re.test(s)) return true;
  return false;
}

function countStats() {
  let hosts = 0;
  let patterns = 0;
  for (const key of Object.keys(compiled)) {
    const rp = compiled[key];
    hosts += (rp.hosts || []).length;
    for (const f of FIELDS) patterns += ((rp.regex && rp.regex[f]) || []).length;
  }
  return { platformCount: Object.keys(compiled).length, hostCount: hosts, patternCount: patterns };
}

function status() {
  return Object.assign({
    version: info.version,
    updatedAt: info.updatedAt,
    source: info.source,
    lastCheckAt: info.lastCheckAt,
    error: info.error,
    notes: info.notes,
    errors: info.errors || []
  }, countStats());
}

async function refresh() {
  if (refreshPromise) return refreshPromise;
  refreshPromise = (async () => {
    const errors = [];
    for (const src of SOURCES) {
      try {
        const resp = await HTTP.getText(src.url, 'yingke-rules/1.0', '', '', 15000);
        if (!resp.ok || !resp.body || resp.body.trim().charAt(0) !== '{') {
          errors.push(src.name + ': HTTP ' + (resp.code || 'err'));
          continue;
        }
        const before = info.version;
        const pack = normalizePack(resp.body);
        setPack(pack, src.name);
        saveCache();
        info.lastCheckAt = Date.now();
        return { ok: true, updated: pack.version !== before, version: pack.version, source: src.name, status: status() };
      } catch (e) {
        errors.push(src.name + ': ' + ((e && e.message) || String(e)));
      }
    }
    info.lastCheckAt = Date.now();
    info.error = errors.join('；');
    return { ok: false, error: info.error, status: status() };
  })();
  try { return await refreshPromise; } finally { refreshPromise = null; }
}

module.exports = {
  SOURCES,
  FIELDS,
  init,
  refresh,
  status,
  normalizePack,
  applyRaw,
  applyBundled,
  hostMatches,
  hostPlatform,
  platform,
  pick,
  pickAll,
  isExcluded,
  versionNewer,
  downloadPolicy,
  startAutoRefresh,
  refreshIfStale
};
