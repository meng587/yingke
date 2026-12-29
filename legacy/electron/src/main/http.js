'use strict';
/**
 * HTTP 客户端：GET 文本/二进制、Range 探测、流式断点续传下载
 * 对应鸿蒙版 service/HttpClient.ets
 */
const fs = require('fs');
const path = require('path');

const UA_IOS = 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
  '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';
const UA_ANDROID = 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/120.0.0.0 Mobile Safari/537.36';
const UA_PC = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/126.0.0.0 Safari/537.36';

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

/**
 * Electron 主进程内优先走 Chromium 网络栈（net.fetch），自动继承系统代理设置；
 * 纯 Node 环境（CLI/测试）回退到全局 fetch。
 * 注意：Electron net.fetch 对带路径的 Referer 会按默认策略判为 invalid referrer 并拦截，
 * 需要显式指定 referrerPolicy: 'unsafe-url' 才能正常携带 Referer 请求头。
 */
let proxyFetch = null;
function hasRefererHeader(headers) {
  if (!headers) return false;
  try {
    if (typeof headers.forEach === 'function' && typeof headers.get === 'function') {
      let hit = false;
      headers.forEach((v, k) => { if (String(k).toLowerCase() === 'referer') hit = true; });
      return hit;
    }
    if (Array.isArray(headers)) {
      return headers.some((pair) => Array.isArray(pair) && String(pair[0]).toLowerCase() === 'referer');
    }
    return Object.keys(headers).some((k) => String(k).toLowerCase() === 'referer');
  } catch (e) { return false; }
}
function netFetch(url, init) {
  if (!proxyFetch) {
    proxyFetch = fetch;
    if (process.versions && process.versions.electron) {
      try {
        const electron = require('electron');
        if (electron && electron.net && typeof electron.net.fetch === 'function') {
          proxyFetch = electron.net.fetch.bind(electron.net);
        }
      } catch (e) { /* keep global fetch */ }
    }
  }
  let opts = init;
  if (opts && opts.headers && hasRefererHeader(opts.headers) && !opts.referrerPolicy) {
    opts = Object.assign({}, opts, { referrerPolicy: 'unsafe-url' });
  }
  return proxyFetch(url, opts);
}

function buildHeaders(ua, referer, cookie, extra) {
  const h = Object.assign({
    'User-Agent': ua || UA_PC,
    'Accept': 'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
    'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8'
  }, extra || {});
  if (referer) h['Referer'] = referer;
  if (cookie) h['Cookie'] = cookie;
  return h;
}

/** GET 文本，自动跟随 302；返回 {ok, code, body, url, error} */
async function getText(url, ua, referer, cookie, timeoutMs = 20000, extraHeaders) {
  const out = { ok: false, code: 0, body: '', url, error: '' };
  try {
    const res = await netFetch(url, {
      method: 'GET',
      headers: buildHeaders(ua, referer, cookie, extraHeaders),
      redirect: 'follow',
      signal: AbortSignal.timeout(timeoutMs)
    });
    out.code = res.status;
    out.url = res.url || url;
    out.body = await res.text();
    out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** POST JSON 文本 */
async function postJson(url, body, ua, referer, cookie, timeoutMs = 30000, extraHeaders) {
  const out = { ok: false, code: 0, body: '', url, error: '' };
  try {
    const headers = buildHeaders(ua, referer, cookie, Object.assign({
      'Content-Type': 'application/json',
      'Accept': 'application/json'
    }, extraHeaders || {}));
    const res = await netFetch(url, {
      method: 'POST',
      headers,
      body: typeof body === 'string' ? body : JSON.stringify(body),
      signal: AbortSignal.timeout(timeoutMs)
    });
    out.code = res.status;
    out.url = res.url || url;
    out.body = await res.text();
    out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** POST 表单文本（微博 H5 视频接口用，可传自定义请求头） */
async function postFormH(url, body, headers, timeoutMs = 20000) {
  const out = { ok: false, code: 0, body: '', url, error: '' };
  try {
    const res = await netFetch(url, {
      method: 'POST',
      headers: Object.assign({ 'Content-Type': 'application/x-www-form-urlencoded' }, headers || {}),
      body: typeof body === 'string' ? body : String(body || ''),
      redirect: 'follow',
      signal: AbortSignal.timeout(timeoutMs)
    });
    out.code = res.status;
    out.url = res.url || url;
    out.body = await res.text();
    out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** GET 二进制 */
async function getBuf(url, ua, referer, cookie, timeoutMs = 30000) {
  const out = { ok: false, code: 0, buf: Buffer.alloc(0), error: '' };
  try {
    const res = await netFetch(url, {
      headers: buildHeaders(ua, referer, cookie, { 'Accept': '*/*' }),
      redirect: 'follow',
      signal: AbortSignal.timeout(timeoutMs)
    });
    out.code = res.status;
    const ab = await res.arrayBuffer();
    out.buf = Buffer.from(ab);
    out.ok = out.code >= 200 && out.code < 400 && out.buf.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** Range: bytes=0-0 探总字节数 */
async function probeSize(url, ua, referer, cookie) {
  let size = 0;
  try {
    const res = await netFetch(url, {
      headers: buildHeaders(ua, referer, cookie, { 'Accept': '*/*', 'Range': 'bytes=0-0' }),
      redirect: 'follow',
      signal: AbortSignal.timeout(9000)
    });
    const cr = res.headers.get('content-range');
    if (cr) {
      const slash = cr.lastIndexOf('/');
      if (slash >= 0) {
        const total = parseInt(cr.slice(slash + 1).trim(), 10);
        if (!Number.isNaN(total) && total > 0) size = total;
      }
    }
    if (!size) {
      const cl = res.headers.get('content-length');
      if (cl) {
        const n = parseInt(cl, 10);
        if (!Number.isNaN(n) && n > 0) size = n;
      }
    }
    try { if (res.body && res.body.cancel) await res.body.cancel(); } catch (e) { /* ignore */ }
  } catch (e) {
    size = 0;
  }
  return size;
}

async function fetchRange(url, ua, referer, cookie, range) {
  try {
    const res = await netFetch(url, {
      headers: buildHeaders(ua, referer, cookie, { 'Accept': '*/*', 'Range': range }),
      redirect: 'follow',
      signal: AbortSignal.timeout(15000)
    });
    if (res.status >= 400) return Buffer.alloc(0);
    return Buffer.from(await res.arrayBuffer());
  } catch (e) {
    return Buffer.alloc(0);
  }
}

/** 在 MP4 字节里扫 tkhd 盒子读编码宽高 */
function dimsFromMp4(buf) {
  const n = buf.length;
  const tag = [0x74, 0x6B, 0x68, 0x64];
  for (let i = 0; i + 96 <= n; i++) {
    if (buf[i] !== tag[0] || buf[i + 1] !== tag[1] || buf[i + 2] !== tag[2] || buf[i + 3] !== tag[3]) continue;
    const body = i + 4;
    const version = buf[body];
    const base = version === 1 ? body + 36 + 52 : body + 24 + 52;
    if (base + 8 > n) continue;
    const w = buf.readUInt32BE(base) >>> 16;
    const h = buf.readUInt32BE(base + 4) >>> 16;
    if (w > 0 && h > 0 && w <= 8000 && h <= 8000) return w + '×' + h;
  }
  return '';
}

async function probeDims(url, ua, referer, cookie) {
  let d = dimsFromMp4(await fetchRange(url, ua, referer, cookie, 'bytes=0-262143'));
  if (d) return d;
  d = dimsFromMp4(await fetchRange(url, ua, referer, cookie, 'bytes=-262144'));
  return d;
}

/**
 * 流式下载，支持断点续传。
 * 返回 { error, paused, total }
 * isStopped() 返回 true 时中止并保留已下部分（返回 paused）。
 */
async function downloadResume(url, filePath, opts) {
  const { ua, referer, cookie, onProgress, isStopped } = opts || {};
  let start = 0;
  try {
    if (fs.existsSync(filePath)) start = fs.statSync(filePath).size;
  } catch (e) { start = 0; }

  const headers = buildHeaders(ua || UA_IOS, referer, cookie, { 'Accept': '*/*' });
  if (start > 0) headers['Range'] = 'bytes=' + start + '-';

  let res;
  try {
    res = await netFetch(url, { headers, redirect: 'follow' });
  } catch (e) {
    return { error: '网络错误 ' + (e && e.message ? e.message : e), paused: false, total: 0 };
  }

  if (res.status === 416) {
    // 断点已下满
    const sz = start;
    if (onProgress) onProgress(sz, sz);
    return { error: '', paused: false, total: sz };
  }
  if (res.status >= 400) {
    return { error: 'HTTP ' + res.status, paused: false, total: 0 };
  }

  let filePos = start;
  let total = 0;
  const lenHdr = parseInt(res.headers.get('content-length') || '0', 10);
  if (res.status === 206) {
    total = lenHdr > 0 ? start + lenHdr : 0;
  } else {
    // 服务端忽略 Range 返回整份：从 0 截断重写
    filePos = 0;
    start = 0;
    total = lenHdr > 0 ? lenHdr : 0;
  }

  let fd;
  try {
    fd = fs.openSync(filePath, filePos > 0 ? 'r+' : 'w');
  } catch (e) {
    try { if (res.body && res.body.cancel) res.body.cancel(); } catch (e2) { /* ignore */ }
    return { error: '打开文件失败: ' + e.message, paused: false, total: 0 };
  }

  let received = filePos;
  let lastNotify = 0;
  try {
    if (!res.body) throw new Error('空响应体');
    const reader = res.body.getReader();
    while (true) {
      if (isStopped && isStopped()) {
        try { await reader.cancel(); } catch (e) { /* ignore */ }
        fs.closeSync(fd);
        return { error: '', paused: true, total: total || received };
      }
      const { done, value } = await reader.read();
      if (done) break;
      if (!value || value.length === 0) continue;
      fs.writeSync(fd, Buffer.from(value), 0, value.length, filePos);
      filePos += value.length;
      received = filePos;
      const now = Date.now();
      if (onProgress && (now - lastNotify > 120 || (total > 0 && received >= total))) {
        lastNotify = now;
        onProgress(received, total);
      }
    }
    fs.closeSync(fd);
    // 完整性校验：服务端声明了总长度但实际没收齐（连接提前 EOF），按中断处理并保留残片续传
    if (total > 0 && received < total) {
      if (onProgress) onProgress(received, total);
      return { error: '下载不完整 ' + received + '/' + total, paused: false, total };
    }
    if (total === 0 || received >= total) total = received;
    if (onProgress) onProgress(received, total);
    return { error: '', paused: false, total };
  } catch (e) {
    try { fs.closeSync(fd); } catch (e2) { /* ignore */ }
    if (isStopped && isStopped()) return { error: '', paused: true, total: total || received };
    return { error: '下载中断 ' + (e && e.message ? e.message : e), paused: false, total: total || received };
  }
}

/** 带自定义请求头的 GET 文本（CSDN 签名接口用） */
async function getTextH(url, headers, timeoutMs = 20000) {
  const out = { ok: false, code: 0, body: '', url, error: '' };
  try {
    const res = await netFetch(url, { headers, redirect: 'follow', signal: AbortSignal.timeout(timeoutMs) });
    out.code = res.status;
    out.url = res.url || url;
    out.body = await res.text();
    out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** 自定义请求头 POST JSON 文本（YouTube InnerTube 等） */
async function postJsonH(url, body, headers, timeoutMs = 30000) {
  const out = { ok: false, code: 0, body: '', url, error: '' };
  try {
    const h = Object.assign({ 'Content-Type': 'application/json' }, headers || {});
    const res = await netFetch(url, {
      method: 'POST',
      headers: h,
      body: typeof body === 'string' ? body : JSON.stringify(body),
      redirect: 'follow',
      signal: AbortSignal.timeout(timeoutMs)
    });
    out.code = res.status;
    out.url = res.url || url;
    out.body = await res.text();
    out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
  } catch (e) {
    out.error = e && e.message ? e.message : String(e);
  }
  return out;
}

/** 只读取重定向响应的 Location（短链 302 真实地址）；不自动跟随，失败返回空串 */
async function locationOf(url, ua, referer, method, timeoutMs) {
  try {
    const headers = buildHeaders(ua, referer, '', { 'Accept': '*/*' });
    const res = await fetch(url, {
      method,
      headers,
      redirect: 'manual',
      signal: AbortSignal.timeout(timeoutMs || 8000)
    });
    let loc = res.headers.get('location') || '';
    if (loc) {
      try { loc = new URL(loc, url).href; } catch (e) { /* keep raw */ }
    }
    try { if (res.body && res.body.cancel) await res.body.cancel(); } catch (e) { /* ignore */ }
    return loc;
  } catch (e) {
    return '';
  }
}

/** 只取 HEAD 响应的 Location（短链 302 真实地址）；失败返回空串 */
async function headLocation(url, ua, referer) {
  return await locationOf(url, ua, referer, 'HEAD', 8000);
}

/** 只取 GET 响应的 Location（某些短链对 HEAD 不返回跳转头）；失败返回空串 */
async function getLocation(url, ua, referer) {
  return await locationOf(url, ua, referer, 'GET', 15000);
}

module.exports = {
  UA_IOS, UA_ANDROID, UA_PC,
  sleep, getText, postJson, postJsonH, postFormH, getBuf, getTextH, headLocation, getLocation,
  probeSize, probeDims, downloadResume
};