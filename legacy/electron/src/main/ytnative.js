'use strict';
/**
 * 纯 HTTP 调 YouTube InnerTube 拿 HLS 清单与多档变体（对应鸿蒙 service/YtNative.ets）
 * 返回与页面 JS 一致的 JSON 文本：{"st":"OK","t":..,"by":..,"th":..,"dur":..,"hls":..,"hlsv":[...]}
 */
const HTTP = require('./http');
const { UA_PC } = HTTP;

function tag(html, key) {
  const m = new RegExp('"' + key + '":"([^"]*)"').exec(String(html || ''));
  return m ? m[1] : '';
}

function hlsOf(body) {
  const m = /"hlsManifestUrl":"([^"]+)"/.exec(String(body || ''));
  if (!m) return '';
  return m[1].split('\\u0026').join('&').split('\\/').join('/');
}

/** 取 m3u8 属性值（带引号/裸值都支持） */
function attr(line, key) {
  const i = String(line).indexOf(key + '=');
  if (i < 0) return '';
  let v = String(line).substring(i + key.length + 1).trim();
  if (v.indexOf('"') === 0) {
    v = v.substring(1);
    const e = v.indexOf('"');
    if (e >= 0) v = v.substring(0, e);
  } else {
    const c = v.indexOf(',');
    if (c >= 0) v = v.substring(0, c);
  }
  return v.trim();
}

function abs(base, rel) {
  try { return new URL(rel, base).href; } catch (e) { return rel; }
}

/** 解析主清单，返回多档 [{w,h,bw,c,u,a}] */
async function listVariants(master, cookie) {
  const mp = await HTTP.getText(master, UA_PC, 'https://www.youtube.com/', cookie || '', 20000);
  console.log('[ytnative] master code=' + mp.code + ' len=' + mp.body.length);
  if (!mp.ok || mp.body.length === 0) return [];
  const aud = new Map();
  const audDef = new Map();
  const out = [];
  let cur = null;
  for (const rawLine of mp.body.split('\n')) {
    const ln = rawLine.trim();
    if (!ln) continue;
    if (ln.indexOf('#EXT-X-MEDIA') === 0 && attr(ln, 'TYPE') === 'AUDIO') {
      const g = attr(ln, 'GROUP-ID');
      const u = attr(ln, 'URI');
      if (g && u.length > 10) {
        const full = abs(master, u);
        if (!aud.has(g)) aud.set(g, full);
        if (attr(ln, 'DEFAULT') === 'YES' && !audDef.has(g)) audDef.set(g, full);
      }
      continue;
    }
    if (ln.indexOf('#EXT-X-STREAM-INF') === 0) {
      cur = {
        res: attr(ln, 'RESOLUTION'),
        bw: parseInt(attr(ln, 'BANDWIDTH'), 10) || 0,
        co: attr(ln, 'CODECS'),
        grp: attr(ln, 'AUDIO')
      };
      continue;
    }
    if (ln.indexOf('#') === 0) continue;
    if (cur) {
      let w = 0, h = 0;
      const xp = cur.res.indexOf('x');
      if (xp > 0) {
        w = parseInt(cur.res.substring(0, xp), 10) || 0;
        h = parseInt(cur.res.substring(xp + 1), 10) || 0;
      }
      let au = '';
      if (cur.grp) au = audDef.get(cur.grp) || aud.get(cur.grp) || '';
      if (w > 0 && h > 0) {
        out.push({ w, h, bw: cur.bw, c: cur.co, u: abs(master, ln), a: au });
      }
      cur = null;
    }
  }
  console.log('[ytnative] variants=' + out.length);
  return out;
}

/** 成功返回 JSON 文本，失败返回空串 */
async function resolve(link, cookie, stop) {
  const im = /(?:[?&]v=|youtu\.be\/|\/shorts\/|\/embed\/|\/live\/)([A-Za-z0-9_-]{11})/.exec(String(link || ''));
  if (!im) return '';
  const vid = im[1];
  const pageUrl = 'https://www.youtube.com/watch?v=' + vid + '&hl=en';
  const rp = await HTTP.getText(pageUrl, UA_PC, 'https://www.youtube.com/', cookie || '', 25000);
  console.log('[ytnative] page code=' + rp.code + ' len=' + rp.body.length);
  const html = rp.ok ? rp.body : '';
  const stm = /"STS":(\d+)/.exec(html);
  const sts = stm ? Number(stm[1]) : 0;
  const key = tag(html, 'INNERTUBE_API_KEY');
  const vis = tag(html, 'VISITOR_DATA');
  console.log('[ytnative] sts=' + sts + ' key=' + key.length + ' vis=' + vis.length);
  let title = '', author = '', thumb = '';
  const oe = await HTTP.getText(
    'https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D' + vid + '&format=json',
    UA_PC, 'https://www.youtube.com/', '', 15000);
  if (oe.ok) {
    title = tag(oe.body, 'title');
    author = tag(oe.body, 'author_name');
    thumb = tag(oe.body, 'thumbnail_url');
  }
  if (!title) title = tag(html, 'title');
  const api = 'https://www.youtube.com/youtubei/v1/player?key=' +
    (key.length > 10 ? key : 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8') + '&prettyPrint=false';
  const uaVis = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) ' +
    'Version/26.0 Safari/605.1.15,gzip(gfe)';
  const names = ['VISIONOS', 'WEB', 'IOS'];
  const vers = ['1.02', '2.20260708.00.00', '21.26.4'];
  const ids = ['101', '1', '5'];
  const extras = [
    ',"deviceMake":"Apple","deviceModel":"RealityDevice17,1","osName":"visionOS","osVersion":"26.5.23O471"',
    '',
    ',"deviceMake":"Apple","deviceModel":"iPhone16,2","osName":"iPhone","osVersion":"18.5.0.22F76"'
  ];
  let hls = '';
  let dur = 0;
  for (let i = 0; i < names.length; i++) {
    if (stop && stop()) return '';
    const cv = vers[i];
    const body = '{"context":{"client":{"clientName":"' + names[i] + '","clientVersion":"' + cv +
      '","hl":"en","gl":"US"' + (vis.length > 10 ? ',"visitorData":"' + vis + '"' : '') + extras[i] +
      '}},"videoId":"' + vid + '","contentCheckOk":true,"racyCheckOk":true,' +
      '"playbackContext":{"contentPlaybackContext":{"html5Preference":"HTML5_PREF_WANTS","signatureTimestamp":' +
      sts + '}}}';
    const hdrs = {
      'User-Agent': uaVis,
      'X-Youtube-Client-Name': ids[i],
      'X-Youtube-Client-Version': cv,
      'Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
      'Accept': 'application/json',
      'Content-Type': 'application/json'
    };
    if (vis.length > 10) hdrs['X-Goog-Visitor-Id'] = vis;
    if (cookie) hdrs['Cookie'] = cookie;
    const rr = await HTTP.postJsonH(api, body, hdrs, 25000);
    const one = rr.ok ? hlsOf(rr.body) : '';
    console.log('[ytnative] ' + names[i] + ':' + rr.code + ':HLS' + one.length);
    if (one.length > 20) {
      hls = one;
      const dm = /"lengthSeconds":"(\d+)"/.exec(rr.body);
      dur = dm ? Number(dm[1]) : 0;
      break;
    }
  }
  if (hls.length < 20) return '';
  console.log('[ytnative] hls ok len=' + hls.length);
  const vars = await listVariants(hls, cookie);
  return JSON.stringify({
    st: 'OK', t: title, by: author, th: thumb, dur, hls, hlsv: vars
  });
}

module.exports = { resolve, listVariants };