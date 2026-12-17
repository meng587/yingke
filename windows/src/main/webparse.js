'use strict';
/**
 * 隐藏浏览器内核通道（对应鸿蒙版 ParseView 里的 ArkWeb 兜底流程）
 * 用于：抖音全档 detail、小红书笔记页、微博 m 站、西瓜页面、YouTube、B 站登录态
 */
const { BrowserWindow, session } = require('electron');
const HTTP = require('./http');
const { UA_IOS, UA_PC, sleep } = HTTP;

const USER_AGENTS = {
  ios: UA_IOS,
  pc: UA_PC,
  safari: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15'
};

/* ---------------- 页面脚本（与鸿蒙版保持一致） ---------------- */
const DIAG_JS = `(async function(){
  window.__diag = '';
  var R = {};
  var vid = '__ID__';
  var q = 'device_platform=webapp&aid=6383&channel=channel_pc_web&pc_client_type=1&aweme_id=' + vid;
  var path = '/aweme/v1/web/aweme/detail/?' + q;
  var xb = '';
  try { xb = window.byted_acrawler.frontierSign({url: path})['X-Bogus'] || ''; } catch(e) { R.e1 = 1; }
  var body = '';
  var done = false;
  await new Promise(function(r){
    setTimeout(function(){ if(!done){ done = true; r(); } }, 6000);
    try {
      var x = new XMLHttpRequest();
      x.open('GET', path + '&X-Bogus=' + encodeURIComponent(xb) + '&a_bogus=' + encodeURIComponent(xb), true);
      x.withCredentials = true;
      x.onload = function(){ if(!done){ done = true; body = x.responseText || ''; r(); } };
      x.onerror = function(){ if(!done){ done = true; r(); } };
      x.send();
    } catch(e) { if(!done){ done = true; r(); } }
  });
  var out = [];
  if (body.indexOf('bit_rate') >= 0) {
    try {
      var j = JSON.parse(body);
      var d = j.aweme_detail || {};
      var bl = (d.video && d.video.bit_rate) || [];
      var keys = Object.keys(bl);
      for (var i = 0; i < keys.length; i++) {
        var g = bl[i];
        var pl = g.play_addr || {};
        var ul = pl.url_list || [];
        var u = ul.length ? ul[0] : '';
        u = u.split(String.fromCharCode(92) + 'u002F').join('/');
        if (u) { out.push({g: g.gear_name || '', b: g.bit_rate || 0, w: pl.width || 0, h: pl.height || 0, u: u}); }
      }
      R.t = (d.desc || '').slice(0, 40);
      R.a = (d.author && d.author.nickname) || '';
      R.cv = ((d.video && d.video.cover && d.video.cover.url_list) || [''])[0] || '';
    } catch(e) { R.e2 = 1; }
  }
  R.gears = out;
  window.__diag = JSON.stringify(R);
})()`;

const XHS_JS = `(function(){
  window.__xhs = '';
  try {
    var st = window.__INITIAL_STATE__;
    if (!st) { window.__xhs = ''; return; }
    if (typeof st === 'string') { st = JSON.parse(st); }
    var map = (st.note && st.note.noteDetailMap) || {};
    var keys = Object.keys(map);
    var note = null;
    for (var i = 0; i < keys.length; i++) {
      var n = map[keys[i]] && map[keys[i]].note;
      if (n) { note = n; break; }
    }
    if (!note) { window.__xhs = ''; return; }
    var out = { t: note.title || '', a: (note.user && note.user.nickname) || '', c: '', v: '', imgs: [] };
    try { out.c = (note.imageList && note.imageList[0] && note.imageList[0].urlDefault) || ''; } catch(e) {}
    try {
      var md = note.video && note.video.media;
      var streams = (md && md.stream) || {};
      var order = ['h264', 'h265', 'av1'];
      for (var j = 0; j < order.length && !out.v; j++) {
        var arr = streams[order[j]] || [];
        for (var k = 0; k < arr.length; k++) {
          if (arr[k] && arr[k].masterUrl) { out.v = arr[k].masterUrl; break; }
        }
      }
      if (!out.v && md && md.video && md.video.consumer && md.video.consumer.originVideoKey) {
        out.v = 'https://sns-video-hw.xhscdn.com/' + md.video.consumer.originVideoKey;
      }
    } catch(e) {}
    try {
      var il = note.imageList || [];
      for (var m = 0; m < il.length; m++) {
        var u = il[m].urlDefault || il[m].url;
        if (u) { out.imgs.push(u); }
      }
    } catch(e) {}
    window.__xhs = JSON.stringify(out);
  } catch(e) {
    window.__xhs = '';
  }
})()`;

const WEIBO_JS = `(function(){
  window.__wb = '';
  try {
    var finish = function(st){
      if (!st) { return; }
      var out = {t: '', a: '', c: '', v: [], imgs: []};
      var pi = st.page_info || {};
      var txt = pi.page_title || st.text_raw || st.text || '';
      out.t = String(txt).replace(/<[^>]+>/g, '').substring(0, 80);
      out.a = (st.user && st.user.screen_name) || '';
      out.c = (pi.page_pic && pi.page_pic.url) || '';
      var mi = pi.media_info || {};
      var bs = String.fromCharCode(92);
      var seen = {};
      try {
        var pl = mi.playback_list || [];
        for (var i = 0; i < pl.length; i++) {
          var it = pl[i] || {};
          var q = it.meta_quality || '';
          var pu = (it.play_info && it.play_info.url) || '';
          if (typeof pu === 'string' && pu.length > 10) {
            pu = pu.split(bs).join('');
            var k = pu.indexOf('http');
            if (k >= 0) {
              pu = pu.substring(k);
              var e2 = pu.length;
              for (var j2 = 0; j2 < pu.length; j2++) {
                var ch2 = pu.charAt(j2);
                if (ch2 === '"' || ch2 === "'" || ch2 === ' ' || ch2 === '<' || ch2 === ')') { e2 = j2; break; }
              }
              pu = pu.substring(0, e2);
            }
          }
          if (pu && pu.indexOf('http') === 0 && !seen[pu]) { seen[pu] = 1; out.v.push({q: q, u: pu}); }
        }
      } catch (e3) {}
      try {
        if (mi.stream_url_hd && !seen[mi.stream_url_hd]) { seen[mi.stream_url_hd] = 1; out.v.push({q: 'hd', u: mi.stream_url_hd}); }
        if (mi.stream_url && !seen[mi.stream_url]) { seen[mi.stream_url] = 1; out.v.push({q: '', u: mi.stream_url}); }
      } catch (e4) {}
      try {
        var pcs = st.pic_infos || {};
        var ks = Object.keys(pcs);
        for (var m2 = 0; m2 < ks.length && m2 < 12; m2++) {
          var p = pcs[ks[m2]] || {};
          var lg = (p.large && p.large.url) || (p.bmiddle && p.bmiddle.url) || '';
          if (lg) { out.imgs.push(lg); }
        }
      } catch (e5) {}
      if (!out.c && out.imgs.length) { out.c = out.imgs[0]; }
      if (out.v.length || out.imgs.length) { window.__wb = JSON.stringify(out); }
    };
    var rd = window.$render_data;
    if (rd) {
      if (typeof rd === 'string') { rd = JSON.parse(rd); }
      var st2 = rd.status || (rd.data && rd.data.status) || (rd.data && rd.data.mblog) || null;
      if (st2) { finish(st2); return; }
    }
    var parts = location.pathname.split('/');
    var bid = '';
    if (parts.length >= 3 && (parts[1] === 'status' || parts[1] === 'detail')) { bid = parts[2]; }
    if (bid && location.host.indexOf('weibo.cn') >= 0) {
      fetch('/statuses/show?id=' + bid, {credentials: 'include'}).then(function(r){
        return r.json();
      }).then(function(j){
        var st3 = (j && j.data) ? j.data : null;
        finish(st3);
      }).catch(function(){ window.__wb = ''; });
    }
  } catch (e) { window.__wb = ''; }
})()`;

const XG_JS = `(function(){
  window.__xg = '';
  try {
    var bs = String.fromCharCode(92);
    var pick = function(s){
      if (!s || typeof s !== 'string') { return ''; }
      var t = s;
      try {
        if (t.indexOf('http') < 0 && /^[A-Za-z0-9+/=]+$/.test(t.substring(0, 32))) { t = atob(t); }
      } catch (e0) {}
      var i = t.indexOf('http');
      if (i < 0) { return ''; }
      t = t.substring(i);
      var end = t.length;
      for (var j = 0; j < t.length; j++) {
        var ch = t.charAt(j);
        if (ch === '"' || ch === "'" || ch === ' ' || ch === '<' || ch === bs || ch === ')') { end = j; break; }
      }
      return t.substring(0, end);
    };
    var out = {t: '', a: '', c: '', v: []};
    var push = function(q, u){
      if (!u || String(u).indexOf('http') < 0) { return; }
      for (var i = 0; i < out.v.length; i++) { if (out.v[i].u === u) { return; } }
      out.v.push({q: q, u: u});
    };
    var sd = window._SSR_DATA;
    if (typeof sd === 'string') { try { sd = JSON.parse(sd); } catch (e1) { sd = null; } }
    var vd = null;
    try { vd = sd && sd.data && sd.data.storeState && sd.data.storeState.detail
      && sd.data.storeState.detail.videoData && sd.data.storeState.detail.videoData.result; } catch (e2) {}
    if (vd && vd.gid) {
      out.t = String(vd.title || '').substring(0, 80);
      try { out.a = String((vd.media_user && vd.media_user.screen_name) || ''); } catch (e3) {}
      out.c = String(vd.cover_image_url || '');
    }
    var vs = document.getElementsByTagName('video');
    for (var n = 0; n < vs.length; n++) {
      var s = vs[n].currentSrc || vs[n].src || '';
      if (s && s.indexOf('http') === 0) { push('原画', s); }
    }
    var hu = window.__xgUrls || [];
    for (var k = 0; k < hu.length; k++) {
      var uu = hu[k];
      if (uu.indexOf('.m3u8') >= 0) { push('HLS', uu); }
      else if (uu.indexOf('.mp4') >= 0 || uu.indexOf('video/tos') >= 0) { push('备源', uu); }
    }
    if (!out.v.length) {
      var hd = window._SSR_HYDRATED_DATA;
      if (typeof hd === 'string') { try { hd = JSON.parse(hd); } catch (e5) { hd = null; } }
      if (hd) {
        var vr = hd.videoResource || {};
        if (!out.t) { out.t = String(vr.title || (hd.videoInfo && hd.videoInfo.title) || document.title || '').substring(0, 80); }
        var mu = pick(vr.main_url);
        if (mu) { push('原画', mu); }
        var bu = pick(vr.backup_url_1);
        if (bu) { push('备源', bu); }
      }
    }
    if (!out.c) {
      try {
        var ogc = document.querySelector('meta[property="og:image"]');
        if (ogc && ogc.content) { out.c = ogc.content; }
      } catch (e6) {}
    }
    if (out.v.length) { window.__xg = JSON.stringify(out); }
  } catch (e) { window.__xg = ''; }
})()`;

const YT_JS = `(function(){
  try {
    var pr = window.ytInitialPlayerResponse || null;
    if (!pr) { return 'null'; }
    var ps = pr.playabilityStatus || {};
    var vd = pr.videoDetails || {};
    var sd = pr.streamingData || {};
    var v = [], ad = [], mx = [];
    var af = sd.adaptiveFormats || [];
    for (var i = 0; i < af.length; i++) {
      var f = af[i] || {};
      var mu = String(f.mimeType || '');
      var u = String(f.url || '');
      if (u.length < 10) { continue; }
      var one = { h: f.height || 0, w: f.width || 0, q: String(f.qualityLabel || ''),
                  b: f.bitrate || 0, u: u, m: mu };
      if (mu.indexOf('video/') === 0) { v.push(one); }
      else if (mu.indexOf('audio/') === 0) { ad.push(one); }
    }
    var fm = sd.formats || [];
    for (var j = 0; j < fm.length; j++) {
      var g = fm[j] || {};
      if (String(g.url || '').length > 10) {
        mx.push({ h: g.height || 0, w: g.width || 0, q: String(g.qualityLabel || ''),
                  b: g.bitrate || 0, u: String(g.url), m: String(g.mimeType || '') });
      }
    }
    var th = '';
    var tn = (vd.thumbnail && vd.thumbnail.thumbnails) || [];
    if (tn.length > 0) { th = String(tn[tn.length - 1].url || ''); }
    return JSON.stringify({ st: String(ps.status || ''), t: String(vd.title || ''),
      by: String(vd.author || ''), dur: Number(vd.lengthSeconds || 0), th: th,
      v: v, aud: ad, mx: mx });
  } catch (e) { return 'ERR:' + e.message; }
})()`;

const YT_INNER_JS = `(async function(){
  try {
    var key = '';
    var ver = '';
    var vis = '';
    try {
      if (window.ytcfg && window.ytcfg.get) {
        key = window.ytcfg.get('INNERTUBE_API_KEY') || '';
        ver = window.ytcfg.get('INNERTUBE_CLIENT_VERSION') || '';
        vis = window.ytcfg.get('VISITOR_DATA') || '';
      }
    } catch (e) {}
    window.__ythls = '';
    if (!vis) {
      try {
        var vm2 = String(document.cookie || '').match('VISITOR_INFO1_LIVE=([^;]+)');
        if (vm2) { vis = vm2[1]; }
      } catch (e) {}
    }
    var mm = (location.href || '').match('[?&]v=([A-Za-z0-9_-]{11})');
    var vid = mm ? mm[1] : '';
    if (!vid || !key) { window.__ytp = 'NOKEY'; return; }
    var sts = 0;
    try { sts = Number(window.ytcfg.get('STS') || 0); } catch (e) {}
    var safariUA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)';
    var list0 = [
      { clientName: 'WEB', clientVersion: '2.20260708.00.00', id: '1', userAgent: navigator.userAgent, tag: 'WEB' },
      { clientName: 'WEB', clientVersion: '2.20260708.00.00', id: '1', userAgent: safariUA, tag: 'SAFARI' },
      { clientName: 'VISIONOS', clientVersion: '1.02', deviceMake: 'Apple',
        deviceModel: 'RealityDevice17,1', osName: 'visionOS', osVersion: '26.5.23O471',
        userAgent: 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15',
        id: '101', tag: 'VISIONOS' },
      { clientName: 'IOS', clientVersion: '21.26.4', deviceMake: 'Apple',
        deviceModel: 'iPhone16,2', osName: 'iPhone', osVersion: '18.1.0.22B83', id: '5', tag: 'IOS' },
      { clientName: 'ANDROID_VR', clientVersion: '1.65.10', deviceMake: 'Oculus',
        deviceModel: 'Quest 3', androidSdkVersion: 32, osName: 'Android', osVersion: '12L',
        userAgent: 'com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
        id: '28', tag: 'VR' }
    ];
    var list = list0;
    var v = [], ad = [], dbg = [];
    var title = '', author = '', dur = 0, th = '';
    var li = '0';
    try { li = (window.ytcfg && window.ytcfg.get && window.ytcfg.get('LOGGED_IN')) ? '1' : '0'; } catch (e) {}
    dbg.push('LOGIN=' + li + ' VIS=' + (vis ? String(vis).length : 0));
    for (var i = 0; i < list.length; i++) {
      var cl = list[i];
      cl.hl = 'en'; cl.gl = 'US';
      if (vis) { cl.visitorData = vis; }
      try {
        var hdr = { 'Content-Type': 'application/json' };
        if (vis) { hdr['X-Goog-Visitor-Id'] = vis; }
        hdr['X-Youtube-Client-Name'] = String(cl.id || '');
        hdr['X-Youtube-Client-Version'] = String(cl.clientVersion || '');
        if (li === '1') { hdr['X-Youtube-Bootstrap-Logged-In'] = 'true'; }
        var body = { context: { client: cl }, videoId: vid, contentCheckOk: true,
          racyCheckOk: true,
          playbackContext: { contentPlaybackContext: { html5Preference: 'HTML5_PREF_WANTS',
            signatureTimestamp: sts } } };
        if (cl.clientName === 'TVHTML5_SIMPLY_EMBEDDED_PLAYER' || cl.clientName === 'TVHTML5' ||
            cl.clientName === 'WEB_EMBEDDED_PLAYER') {
          body.thirdParty = { embedUrl: 'https://www.youtube.com/embed/' + vid };
        }
        var r = await fetch('/youtubei/v1/player?key=' + key + '&prettyPrint=false', {
          method: 'POST', headers: hdr, body: JSON.stringify(body) });
        var tj = await r.json();
        var stt = (tj.playabilityStatus && tj.playabilityStatus.status) || '';
        var af = (tj.streamingData && tj.streamingData.adaptiveFormats) || [];
        var hls = (tj.streamingData && tj.streamingData.hlsManifestUrl) || '';
        var rsn = String((tj.playabilityStatus && tj.playabilityStatus.reason) || '').substring(0, 40);
        dbg.push(String(cl.tag || cl.clientName) + ':' + r.status + ':' + stt + ':' + af.length +
          (hls ? (':HLS' + String(hls).length) : '') + (rsn ? ('[' + rsn + ']') : ''));
        if (stt !== 'OK') { continue; }
        if (hls && String(hls).length > 20) { window.__ythls = String(hls); }
        var vd = tj.videoDetails || {};
        if (title.length === 0) {
          title = String(vd.title || ''); author = String(vd.author || '');
          dur = Number(vd.lengthSeconds || 0);
          var tn = (vd.thumbnail && vd.thumbnail.thumbnails) || [];
          if (tn.length > 0) { th = String(tn[tn.length - 1].url || ''); }
        }
        for (var k = 0; k < af.length; k++) {
          var f = af[k] || {};
          var mu = String(f.mimeType || '');
          var u = String(f.url || '');
          if (u.length < 10) { continue; }
          var one = { h: f.height || 0, w: f.width || 0, q: String(f.qualityLabel || ''),
                      b: f.bitrate || 0, u: u, m: mu };
          if (mu.indexOf('video/') === 0) { v.push(one); }
          else if (mu.indexOf('audio/') === 0) { ad.push(one); }
        }
      } catch (e) {
        dbg.push(String(cl.tag || cl.clientName) + ':ERR:' + String(e.message || e).substring(0, 30));
      }
    }
    window.__ytp = JSON.stringify({ st: 'OK', t: title, by: author, dur: dur, th: th,
      v: v, aud: ad, mx: [], dbg: dbg.join(' | '), hls: (window.__ythls || '') });
  } catch (e) { window.__ytp = 'ERR:' + e.message; }
})()`;

const BILI_META_JS = `(function(){
  try {
    var st = window.__INITIAL_STATE__ || {};
    var vd = st.videoData || {};
    var m = (location.href || '').match(/BV[0-9A-Za-z]{10}/);
    var ttl = vd.title || (document.querySelector('h1.video-title') || {}).textContent || document.title || '';
    var pg = (vd.pages && vd.pages[0]) || {};
    var cid = vd.cid || st.cid || pg.cid || 0;
    var lg = (st.userInfo && st.userInfo.isLogin) || st.isLogin || false;
    return JSON.stringify({ bvid: (m ? m[0] : (vd.bvid || '')), cid: String(cid),
                            aid: String(vd.aid || st.aid || 0),
                            t: String(ttl).trim(), dur: vd.duration || 0, login: lg });
  } catch (e) { return '{"cid":"0"}'; }
})()`;

const EXTRACT_JS = `(function(){
  try{
    var bs = String.fromCharCode(92);
    var out = [];
    var s = document.documentElement.outerHTML;
    s = s.split(bs + 'u002F').join('/');
    s = s.split(bs + 'u0026').join('&');
    var re = /https?:[^"'<>]{25,}/g;
    var m;
    while((m = re.exec(s)) !== null){
      if(m[0].indexOf('.mp4') >= 0 || m[0].indexOf('.m3u8') >= 0){ out.push(m[0]); }
      if(out.length >= 40){ break; }
    }
    var es = performance.getEntriesByType('resource');
    for(var i = 0; i < es.length; i++){
      var n = es[i].name;
      if(n && (n.indexOf('.mp4') >= 0 || n.indexOf('.m3u8') >= 0) && out.indexOf(n) < 0){ out.push(n); }
    }
    var vs = document.getElementsByTagName('video');
    for(var j = 0; j < vs.length; j++){
      var src = vs[j].currentSrc || vs[j].src;
      if(src && src.length > 20 && out.indexOf(src) < 0){ out.push(src); }
    }
    var gears = [];
    try{
      var hits = window.__dyHits || [];
      for (var hi = 0; hi < hits.length; hi++){
        var ht = hits[hi].t || '';
        if (ht.indexOf('bit_rate') < 0){ continue; }
        var jo = JSON.parse(ht);
        var ad = jo && jo.aweme_detail ? jo.aweme_detail : null;
        var bl = (ad && ad.video && ad.video.bit_rate) ? ad.video.bit_rate : [];
        for (var bi = 0; bi < bl.length; bi++){
          var ge = bl[bi];
          var pa = ge.play_addr || {};
          var ul = pa.url_list || [];
          if (!ul.length){ continue; }
          gears.push({g: ge.gear_name || '', b: ge.bit_rate || 0, u: ul[0],
            w: pa.width || 0, h: pa.height || 0});
        }
      }
    }catch(e3){}
    var t = document.title || '';
    var cov = '';
    try{
      var og = document.querySelector('meta[property="og:image"]');
      var og2 = document.querySelector('meta[name="og:image"]');
      cov = (og && og.content) || (og2 && og2.content) || '';
    }catch(e2){}
    return JSON.stringify({u: out, t: t, c: cov, gears: gears});
  }catch(e){
    return JSON.stringify({u: [], t: ''});
  }
})()`;

/* ---------------- 隐藏窗口基础设施 ---------------- */
async function loadUrl(win, url, ua, timeoutMs = 30000) {
  const p = new Promise((resolve) => {
    let done = false;
    const fin = (ok) => { if (!done) { done = true; resolve(ok); } };
    const t = setTimeout(() => fin(false), timeoutMs);
    win.webContents.once('did-finish-load', () => { clearTimeout(t); fin(true); });
    win.webContents.once('did-fail-load', (e, code, desc) => { clearTimeout(t); fin(false); });
  });
  try {
    await win.loadURL(url, ua ? { userAgent: ua } : undefined).catch(() => {});
  } catch (e) { /* ignore */ }
  return p;
}

async function pollJs(win, expr, rounds, intervalMs) {
  for (let i = 0; i < rounds; i++) {
    await sleep(intervalMs);
    try {
      const v = await win.webContents.executeJavaScript(expr, true);
      if (v && String(v).length > 2 && v !== 'null' && v !== '""') return String(v);
    } catch (e) { /* ignore */ }
  }
  return '';
}

async function withWin(opts, fn) {
  const win = new BrowserWindow({
    show: false,
    width: 1280,
    height: 800,
    webPreferences: {
      partition: opts.partition || 'persist:webparse',
      nodeIntegration: false,
      contextIsolation: true,
      backgroundThrottling: false,
      webSecurity: true
    }
  });
  win.webContents.setAudioMuted(true);
  try {
    return await fn(win);
  } finally {
    try { if (!win.isDestroyed()) win.destroy(); } catch (e) { /* ignore */ }
  }
}

async function applySettingsCookie(partition, domain, cookieStr) {
  if (!cookieStr || String(cookieStr).indexOf('=') < 0) return;
  try {
    const ses = session.fromPartition(partition);
    const host = String(domain || '').replace(/^\./, '');
    const pairs = String(cookieStr).split(';');
    for (const pair of pairs) {
      const idx = pair.indexOf('=');
      if (idx <= 0) continue;
      const name = pair.slice(0, idx).trim();
      const value = pair.slice(idx + 1).trim();
      if (!name) continue;
      await ses.cookies.set({ url: 'https://' + host + '/', domain: domain, name, value, path: '/' }).catch(() => {});
    }
  } catch (e) { /* ignore */ }
}

function isWindowAbort(err) {
  return /Object has been destroyed|destroyed/i.test(String(err && err.message || err));
}

module.exports = {
  /** 抖音 detail 通道：在 www.douyin.com 首页上下文调 aweme/detail，拿全档码率表 */
  async runDouyinDiag(awemeId, timeoutMs = 40000) {
    return withWin({}, async (win) => {
      try {
        await loadUrl(win, 'https://www.douyin.com/', USER_AGENTS.pc, 20000);
        await sleep(4500);
        const js = DIAG_JS.replace('__ID__', awemeId);
        win.webContents.executeJavaScript(js, true).catch(() => {});
        for (let i = 0; i < 12; i++) {
          await sleep(1200);
          try {
            const v = await win.webContents.executeJavaScript('(window.__diag || "")', true);
            if (v && String(v).length > 4 && v !== 'null') return String(v);
          } catch (e) { break; }
        }
      } catch (e) { /* ignore */ }
      return '';
    });
  },

  async runXhsWeb(link) {
    try {
      const { getStore } = require('./store');
      await applySettingsCookie('persist:webparse', '.xiaohongshu.com', getStore().settings.cookieXhs);
    } catch (e) { /* ignore */ }
    return withWin({}, async (win) => {
      try {
        await loadUrl(win, link, USER_AGENTS.ios, 25000);
        await sleep(1200);
        win.webContents.executeJavaScript(XHS_JS, true).catch(() => {});
        return await pollJs(win, '(window.__xhs || "")', 8, 1200);
      } catch (e) { return ''; }
    });
  },

  async runWeibo(link) {
    const bid = require('./parsers').Parser.weiboBid(link);
    const target = bid ? ('https://m.weibo.cn/status/' + bid) : link;
    try {
      const { getStore } = require('./store');
      await applySettingsCookie('persist:webparse', '.weibo.cn', getStore().settings.cookieWeibo);
    } catch (e) { /* ignore */ }
    return withWin({}, async (win) => {
      try {
        await loadUrl(win, target, USER_AGENTS.ios, 25000);
        await sleep(1000);
        win.webContents.executeJavaScript(WEIBO_JS, true).catch(() => {});
        return await pollJs(win, '(window.__wb || "")', 8, 1200);
      } catch (e) { return ''; }
    });
  },

  async runXiguaWeb(link) {
    let target = link;
    const m = /[0-9]{15,}/.exec(link);
    if (m && link.indexOf('m.ixigua.com/video/') < 0) target = 'https://m.ixigua.com/video/' + m[0] + '/';
    try {
      const { getStore } = require('./store');
      await applySettingsCookie('persist:webparse', '.ixigua.com', getStore().settings.cookieXigua);
    } catch (e) { /* ignore */ }
    return withWin({}, async (win) => {
      try {
        await loadUrl(win, target, USER_AGENTS.ios, 25000);
        for (let i = 0; i < 8; i++) {
          await sleep(1500);
          try {
            await win.webContents.executeJavaScript(XG_JS, true);
            const v = await win.webContents.executeJavaScript('(window.__xg || "")', true);
            if (v && String(v).length > 4 && v !== 'null') return String(v);
          } catch (e) { /* ignore */ }
        }
      } catch (e) { /* ignore */ }
      return '';
    });
  },

  async runYoutube(link) {
    return withWin({}, async (win) => {
      try {
        await loadUrl(win, link, USER_AGENTS.safari, 30000);
        await sleep(2500);
        const raw1 = await win.webContents.executeJavaScript(YT_JS, true).catch(() => 'null');
        if (raw1 && raw1 !== 'null' && raw1.indexOf('ERR:') !== 0) {
          try {
            const j = JSON.parse(raw1);
            if (j.st === 'OK' && ((j.v && j.v.length) || (j.aud && j.aud.length))) return raw1;
          } catch (e) { /* ignore */ }
        }
        win.webContents.executeJavaScript(YT_INNER_JS, true).catch(() => {});
        const raw2 = await pollJs(win, '(window.__ytp || "")', 12, 1500);
        return raw2 || raw1 || '';
      } catch (e) { return ''; }
    });
  },

  /** 通用浏览器兜底：真加载分享页，从页面/资源列表/video 标签抓直链 */
  async runGenericWeb(link) {
    return withWin({}, async (win) => {
      let aborted = false;
      const grab = async () => {
        for (let round = 0; round < 5 && !aborted; round++) {
          try {
            const txt = await win.webContents.executeJavaScript(EXTRACT_JS, true);
            if (txt && String(txt).length > 10) {
              const s = String(txt);
              try {
                const o = JSON.parse(s);
                if ((o.u && o.u.length > 0) || (o.gears && o.gears.length > 0)) return s;
              } catch (e) { /* ignore */ }
            }
          } catch (e) { /* ignore */ }
          await sleep(3000);
        }
        return '';
      };
      try {
        await loadUrl(win, link, USER_AGENTS.ios, 32000);
        let txt = await grab();
        if (!txt) {
          await loadUrl(win, link, USER_AGENTS.ios, 20000);
          txt = await grab();
        }
        return txt;
      } catch (e) { return ''; }
    });
  },

  /** B站兜底：在视频页上下文内 fetch view/playurl（携带浏览器会话 Cookie 与同源请求头，避免 412） */
  async runBiliWeb(link) {
    return withWin({ partition: 'persist:bilibili' }, async (win) => {
      try {
        let target = link;
        const bv0 = /(BV[0-9A-Za-z]{10})/.exec(link);
        if (bv0) target = 'https://www.bilibili.com/video/' + bv0[1] + '/';
        await loadUrl(win, target, USER_AGENTS.pc, 30000);
        await sleep(2500);
        try {
          const cookies = await session.fromPartition('persist:bilibili').cookies.get({ domain: '.bilibili.com' });
          const ck = cookies.map((c) => c.name + '=' + c.value).join('; ');
          if (ck.indexOf('SESSDATA=') >= 0) {
            const { getStore } = require('./store');
            const st = getStore();
            if (st.settings.cookieBilibili !== ck) { st.settings.cookieBilibili = ck; st.save(); }
          }
        } catch (e) { /* ignore */ }
        const metaRaw = await win.webContents.executeJavaScript(BILI_META_JS, true).catch(() => '');
        let baseMeta = {};
        try { baseMeta = JSON.parse(String(metaRaw)); } catch (e) { baseMeta = {}; }
        const bvid = (baseMeta.bvid && baseMeta.bvid.length >= 12) ? baseMeta.bvid : (bv0 ? bv0[1] : '');
        if (!bvid) return '';
        const pStr = /[?&]p=(\d+)/.exec(link);
        const pIndex = pStr ? Math.max(1, Number(pStr[1])) : 1;
        const script = `(async function(){
          async function jget(u) {
            try {
              var r = await fetch(u, { credentials: 'include', headers: { 'Accept': 'application/json, text/plain, */*' } });
              if (!r.ok) return null;
              var t = await r.text();
              try { return JSON.parse(t); } catch (e) { return null; }
            } catch (e) { return null; }
          }
          var out = { view: null, dash: null, mp4: null };
          var v = await jget('https://api.bilibili.com/x/web-interface/view?bvid=${bvid}');
          if (!v || v.code !== 0 || !v.data) return JSON.stringify({ err: 'view' });
          out.view = v.data;
          var d = v.data;
          var cid = d.cid || (d.pages && d.pages[0] && d.pages[0].cid);
          var pi = ${pIndex} || 1;
          if (d.pages && d.pages.length >= pi && d.pages[pi - 1] && d.pages[pi - 1].cid) cid = d.pages[pi - 1].cid;
          if (!cid) return JSON.stringify({ err: 'cid' });
          var key = (d.aid && String(d.aid) !== '0') ? ('avid=' + d.aid) : ('bvid=' + d.bvid);
          var base = 'https://api.bilibili.com/x/player/playurl?' + key + '&cid=' + cid + '&fnver=0&fourk=1';
          out.dash = await jget(base + '&qn=127&fnval=4048');
          out.mp4 = await jget(base + '&qn=112&fnval=1');
          return JSON.stringify(out);
        })()`;
        const fetchRaw = await win.webContents.executeJavaScript(script, true).catch(() => '');
        let fr = null;
        try { fr = JSON.parse(String(fetchRaw)); } catch (e) { fr = null; }
        if (!fr || !fr.view) return '';
        const d = fr.view;
        let cid = d.cid || (d.pages && d.pages[0] && d.pages[0].cid);
        if (d.pages && d.pages.length >= pIndex && d.pages[pIndex - 1] && d.pages[pIndex - 1].cid) cid = d.pages[pIndex - 1].cid;
        if (!cid) return '';
        const meta = Object.assign({}, baseMeta, {
          bvid: d.bvid || bvid, cid: String(cid), aid: String(d.aid || 0),
          t: d.title || baseMeta.t || bvid, dur: d.duration || baseMeta.dur || 0,
          author: (d.owner && d.owner.name) || '', cover: d.pic || '',
          login: !!baseMeta.login
        });
        Object.assign(meta, BiliParseMeta(d));
        const dashData = (fr.dash && fr.dash.code === 0 && fr.dash.data) ? fr.dash.data : null;
        const mp4Data = (fr.mp4 && fr.mp4.code === 0 && fr.mp4.data) ? fr.mp4.data : null;
        if (!dashData && !mp4Data) return '';
        const merged = dashData ? Object.assign({}, dashData) : {};
        if (mp4Data) {
          merged.durl = mp4Data.durl || [];
          merged.mp4Quality = mp4Data.quality || 0;
          if (!merged.quality) merged.quality = mp4Data.quality || 0;
        }
        return JSON.stringify({ meta, raw: JSON.stringify({ code: 0, data: merged }) });
      } catch (e) { /* ignore */ }
      return '';
    });
  },

  /** 打开可见登录窗口，登录后返回该域名的 Cookie 串 */
  async openLoginWindow(url, domain, partition) {
    return new Promise((resolve) => {
      const win = new BrowserWindow({
        width: 1080, height: 760, title: '登录',
        webPreferences: { partition, nodeIntegration: false, contextIsolation: true }
      });
      let done = false;
      const finish = async () => {
        if (done) return;
        done = true;
        let ck = '';
        try {
          const cookies = await session.fromPartition(partition).cookies.get({ domain });
          ck = cookies.map((c) => c.name + '=' + c.value).join('; ');
        } catch (e) { /* ignore */ }
        try { if (!win.isDestroyed()) win.destroy(); } catch (e) { /* ignore */ }
        resolve(ck);
      };
      win.on('closed', finish);
      win.loadURL(url).catch(() => {});
      setTimeout(finish, 180000);
    });
  }
};

function BiliParseMeta(d) {
  const pages = d.pages || [];
  let cols = [];
  let colTitle = '';
  const season = d.ugc_season;
  if (season && Array.isArray(season.sections)) {
    for (const sec of season.sections) {
      for (const ep of (sec.episodes || [])) {
        const arc = ep.arc || {};
        const epage = ep.page || {};
        const eb = ep.bvid || arc.bvid || '';
        let ecn = ep.cid || epage.cid || arc.cid || 0;
        let ean = ep.aid || arc.aid || 0;
        const et = ep.title || arc.title || '';
        const edur = arc.duration || ep.duration || epage.duration || 0;
        const ecov = ep.cover || arc.pic || '';
        if (ecn > 0 && (eb || ean)) cols.push({ title: et, bvid: eb, cid: String(ecn), aid: String(ean), page: 0, durationSec: edur, cover: ecov });
      }
    }
    if (season.title) colTitle = season.title;
  }
  if (cols.length <= 1 && pages.length > 1) {
    cols = [];
    colTitle = '多P视频';
    for (let pi = 0; pi < pages.length; pi++) {
      const pg = pages[pi];
      if (!pg.cid) continue;
      cols.push({
        title: pg.part || ('第 ' + (pg.page || (pi + 1)) + ' P'), bvid: d.bvid || '', cid: String(pg.cid),
        aid: String(d.aid || ''), page: pg.page || (pi + 1), durationSec: pg.duration || 0, cover: d.pic || ''
      });
    }
  }
  return { col: cols, colTitle };
}