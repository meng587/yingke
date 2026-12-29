'use strict';
/**
 * 隐藏浏览器内核通道（对应鸿蒙版 ParseView 里的 ArkWeb 兜底流程）
 * 用于：抖音全档 detail、小红书笔记页、微博 m 站、西瓜页面、YouTube、B 站登录态
 */
const fs = require('fs');
const path = require('path');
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


/** 页面脚本执行前注入：劫持 fetch / XHR，把 aweme/detail 响应体留在 window.__dyHits，同时收集 pot / 西瓜直链 */
const HOOK_JS = `(function(){
  try{
    window.__dyHits = window.__dyHits || [];
    window.__ytPots = window.__ytPots || [];
    window.__xgUrls = window.__xgUrls || [];
    var _grab = function(u, body){
      try{
        if (!u) { return; }
        var su = String(u);
        if (su.indexOf('googlevideo') >= 0) {
          var m0 = su.match('[?&]pot=([^&]+)');
          if (m0 && window.__ytPots.indexOf(m0[1]) < 0) { window.__ytPots.push(m0[1]); }
        }
        if (su.indexOf('/youtubei/v1/player') >= 0 && body) {
          var m1 = String(body).match('"poToken":"([^"]+)"');
          if (m1 && window.__ytPots.indexOf(m1[1]) < 0) { window.__ytPots.push(m1[1]); }
        }
        if (window.__xgUrls.length < 20
          && (su.indexOf('.mp4') >= 0 || su.indexOf('.m3u8') >= 0 || su.indexOf('video/tos') >= 0)
          && window.__xgUrls.indexOf(su) < 0) {
          window.__xgUrls.push(su);
        }
      }catch(e){}
    };
    var of = window.fetch;
    if (of) {
      window.fetch = function(){
        var a0 = arguments[0];
        var url = (typeof a0 === 'string') ? a0 : ((a0 && a0.url) ? a0.url : '');
        var p = of.apply(this, arguments);
        try{ _grab(url, (arguments[1] && arguments[1].body) ? arguments[1].body : ''); }catch(e){}
        try{
          if (url.indexOf('aweme') >= 0 || url.indexOf('detail') >= 0) {
            p.then(function(r){
              try{ r.clone().text().then(function(t){
                if (t && t.length > 100 && t.length < 3000000) { window.__dyHits.push({u: url, t: t}); }
              }); }catch(e){}
            });
          }
        }catch(e){}
        return p;
      };
    }
    var ox = XMLHttpRequest.prototype.open;
    var os = XMLHttpRequest.prototype.send;
    XMLHttpRequest.prototype.open = function(m, u){ this.__u = u; return ox.apply(this, arguments); };
    XMLHttpRequest.prototype.send = function(){
      var x = this;
      try{ _grab(this.__u || '', arguments[0] ? arguments[0] : ''); }catch(e){}
      try{
        x.addEventListener('load', function(){
          try{
            var u = x.__u || '';
            var t = x.responseText || '';
            if (t.length > 100 && t.length < 3000000 && (u.indexOf('aweme') >= 0 || u.indexOf('detail') >= 0)) {
              window.__dyHits.push({u: u, t: t});
            }
          }catch(e){}
        });
      }catch(e){}
      return os.apply(this, arguments);
    };
  }catch(e){}
})()`;

/** 设备端生成 PO Token：att/get 取 challenge → 加载 interpreter → BotGuard snapshot → GenerateIT → mint */
const YT_POT_JS = `(function(){
  window.__pot = ''; window.__potS = ''; window.__potStatus = 'start';
  (async function(){
    try{
      if (!window.BgUtils) { window.__potStatus = 'nobg'; return; }
      var k = window.ytcfg && ytcfg.get('INNERTUBE_API_KEY');
      var cx = window.ytcfg && ytcfg.get('INNERTUBE_CONTEXT');
      var vis = (window.ytcfg && ytcfg.get('VISITOR_DATA')) || '';
      var r = await fetch('/youtubei/v1/att/get?key=' + k + '&prettyPrint=false',
        { method: 'POST', headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ context: cx, engagementType: 'ENGAGEMENT_TYPE_UNBOUND' }) });
      window.__potStatus = 'att' + r.status;
      var j = await r.json();
      var bg = j.bgChallenge || {};
      var gn = String(bg.globalName || '');
      var iu = String(bg.interpreterUrl || '');
      if (iu.indexOf('//') === 0) { iu = 'https:' + iu; }
      if (!window[gn]) {
        var js = await (await fetch(iu)).text();
        (new Function(js))();
        window.__potStatus = 'interp' + (window[gn] ? 1 : 0);
      }
      var client = await window.BgUtils.BotGuardClient.create({
        program: String(bg.program || ''), globalName: gn, globalObject: window });
      window.__potStatus = 'client';
      var out = [];
      var resp = await client.snapshot({ contentBinding: { c: String(j.challenge || ''),
        e: 'ENGAGEMENT_TYPE_UNBOUND' }, webPoSignalOutput: out });
      window.__potStatus = 'snap' + String(resp || '').length;
      var it = await fetch('https://jnn-pa.googleapis.com/$rpc/google.internal.waa.v1.Waa/GenerateIT',
        { method: 'POST',
          headers: { 'Content-Type': 'application/json+protobuf',
            'x-goog-api-key': 'AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw',
            'x-user-agent': 'grpc-web-javascript/0.1' },
          body: JSON.stringify([k, resp]) });
      window.__potStatus = 'it' + it.status;
      var itj = await it.json();
      var itd = { integrityToken: String(itj[0] || ''), estimatedTtlSecs: Number(itj[1] || 0),
        mintRefreshThreshold: Number(itj[2] || 0), websafeFallbackToken: String(itj[3] || '') };
      window.__potStatus = 'itd' + itd.integrityToken.length;
      var minter = await window.BgUtils.WebPoMinter.create(itd, out);
      var vidm = (location.href || '').match('[?&]v=([A-Za-z0-9_-]{11})');
      var bindV = vidm ? vidm[1] : vis;
      var potV = await minter.mintAsWebsafeString(bindV);
      var potS = vis.length > 10 ? await minter.mintAsWebsafeString(vis) : '';
      window.__pot = String(potV || '');
      window.__potS = String(potS || '');
      window.__potStatus = 'ok' + window.__pot.length + '/' + window.__potS.length;
    }catch(e){ window.__potStatus = 'err:' + String(e).substring(0, 100); }
  })();
  return 1;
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
    var noteKey = '';
    for (var i = 0; i < keys.length; i++) {
      var n = map[keys[i]] && map[keys[i]].note;
      if (n) { note = n; noteKey = keys[i]; break; }
    }
    if (!note) { window.__xhs = ''; return; }
    var out = { t: note.title || '', a: (note.user && note.user.nickname) || '', c: '', v: '', imgs: [],
      id: note.noteId || note.note_id || note.id || noteKey || '', url: location.href || '',
      origin: '', streams: [] };
    var pickImg = function(g){
      if (!g) { return ''; }
      try {
        var infos = g.infoList || [];
        for (var p = 0; p < infos.length; p++) {
          if (infos[p] && infos[p].imageScene === 'WB_DFT' && infos[p].url) { return infos[p].url; }
        }
      } catch(e) {}
      return g.urlDefault || g.url || '';
    };
    try { out.c = pickImg(note.imageList && note.imageList[0]); } catch(e) {}
    try {
      var md = note.video && note.video.media;
      var streams = (md && md.stream) || {};
      var order = ['h264', 'h265', 'av1', 'h266'];
      for (var j = 0; j < order.length; j++) {
        var arr = streams[order[j]] || [];
        for (var k = 0; k < arr.length; k++) {
          var st = arr[k];
          if (st && st.masterUrl && st.masterUrl.length > 10) {
            out.streams.push({ u: st.masterUrl, w: st.width || 0, h: st.height || 0, sz: st.size || 0, codec: order[j] });
          }
        }
      }
      try {
        var cons = note.video && note.video.consumer;
        if (cons && cons.originVideoKey && String(cons.originVideoKey).length > 10) {
          out.origin = 'https://sns-video-hw.xhscdn.com/' + cons.originVideoKey;
        }
      } catch(e0) {}
      if (out.origin) { out.v = out.origin; }
      if (!out.v && out.streams.length) { out.v = out.streams[0].u; }
    } catch(e) {}
    try {
      var il = note.imageList || [];
      for (var m = 0; m < il.length; m++) {
        var u = pickImg(il[m]);
        if (u && out.imgs.indexOf(u) < 0) { out.imgs.push(u); }
      }
    } catch(e) {}
    if (out.imgs.length === 0) {
      try {
        var domImgs = document.querySelectorAll('img');
        for (var di = 0; di < domImgs.length && out.imgs.length < 12; di++) {
          var du = domImgs[di].currentSrc || domImgs[di].src || '';
          if (du && (du.indexOf('xhscdn') >= 0 || du.indexOf('xiaohongshu') >= 0) && out.imgs.indexOf(du) < 0) {
            out.imgs.push(du);
          }
        }
        if (!out.c && out.imgs.length) { out.c = out.imgs[0]; }
      } catch(e2) {}
    }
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
      v: v, aud: ad, mx: mx, hls: String(sd.hlsManifestUrl || '') });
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
    var PO = (window.__potS || '');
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
    var ck = 'n';
    try {
      var cs = String(document.cookie || '');
      ck = (cs.indexOf('SAPISID') >= 0 || cs.indexOf('__Secure-3PAPISID') >= 0) ? 'yes' : (cs.length > 0 ? 'some' : 'none');
    } catch (e) {}
    dbg.push('LOGIN=' + li + ' CK=' + ck + ' VIS=' + (vis ? String(vis).length : 0) + ' PO=' + PO.length);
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
        if (PO.length > 20) { body.serviceIntegrityDimensions = { poToken: PO }; }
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
      if(m[0].indexOf('.mp4') >= 0 || m[0].indexOf('.m3u8') >= 0 || m[0].indexOf('.mov') >= 0){ out.push(m[0]); }
      if(out.length >= 40){ break; }
    }
    var es = performance.getEntriesByType('resource');
    for(var i = 0; i < es.length; i++){
      var n = es[i].name;
      if(n && (n.indexOf('.mp4') >= 0 || n.indexOf('.m3u8') >= 0 || n.indexOf('.mov') >= 0) && out.indexOf(n) < 0){ out.push(n); }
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
    var imgs = [];
    try{
      var HOSTS = ['xhscdn', 'xiaohongshu', 'toutiaoimg', 'byteimg', 'pstatp', 'sinaimg', 'twimg', 'tumblr', 'hdslb', 'bilibili', 'ytimg', 'cdninstagram', 'fbcdn'];
      var okImg = function(u){
        if (!u || u.length < 20) { return false; }
        var low = u.toLowerCase();
        for (var h = 0; h < HOSTS.length; h++) { if (low.indexOf(HOSTS[h]) >= 0) { return true; } }
        return !!(cov && u === cov);
      };
      var addImg = function(u){
        if (!u) { return; }
        if (u.indexOf('//') === 0) { u = 'https:' + u; }
        if (!/^https?:\/\//i.test(u)) { return; }
        if (!okImg(u)) { return; }
        if (imgs.indexOf(u) < 0 && imgs.length < 12) { imgs.push(u); }
      };
      addImg(cov);
      var allImg = document.querySelectorAll('img');
      for (var ii = 0; ii < allImg.length && imgs.length < 12; ii++) {
        addImg(allImg[ii].currentSrc || allImg[ii].src || '');
      }
    }catch(e4){}
    return JSON.stringify({u: out, t: t, c: cov, gears: gears, imgs: imgs});
  }catch(e){
    return JSON.stringify({u: [], t: '', imgs: []});
  }
})()`;

/* 百度文库页面提取：正文/页面图片/安全验证检测 */
const WENKU_JS = `(async function(){
  function clean(t){ return String(t||'').replace(/\\r/g,'').replace(/[ \\t\\u00a0]+/g,' ').replace(/\\n{3,}/g,'\\n\\n').trim(); }
  function htmlText(h){
    var s=String(h||'');
    s=s.replace(/<(script|style)[^>]*>[\\s\\S]*?<\\/\\1>/gi,'');
    s=s.replace(/<br\\s*\\/?>/gi,'\\n').replace(/<\\/(p|div|li|h[1-6]|tr|section|article)>/gi,'\\n');
    s=s.replace(/<[^>]+>/g,'');
    s=s.replace(/&nbsp;/g,' ').replace(/&amp;/g,'&').replace(/&lt;/g,'<').replace(/&gt;/g,'>').replace(/&quot;/g,'"').replace(/&#39;/g,"'");
    return clean(s);
  }
  function imgOk(u){
    if(!/^https?:\\/\\//i.test(u)) return false;
    if(/avatar|icon|logo|qrcode|favicon|\\.svg(\\?|$)/i.test(u)) return false;
    return /\\/(retype|wkctoimage)\\//i.test(u) || /wkretype|bdimg|bcebos|wkctoimage/i.test(u) || /\\.(png|jpe?g|webp|bmp)(\\?|$)/i.test(u);
  }
  function walk(o,d,acc){
    if(d>9 || o===null || o===undefined) return;
    if(typeof o==='string'){
      var s=o.trim(); if(!s) return;
      if(s.length>30 && s.length<2000000 && (s.charAt(0)==='{' || s.charAt(0)==='[')){
        try{ var j=JSON.parse(s); if(j && typeof j==='object'){ walk(j,d+1,acc); return; } }catch(e){}
      }
      if(s.charAt(0)==='/' || s.indexOf('./')===0){
        try{ s=new URL(s,location.href).href; }catch(e){}
      }
      if(/^https?:\\/\\//i.test(s)){
        if(/(html|json|page|read|retype|docinfo|bdjson)/i.test(s) && acc.urls.length<60) acc.urls.push(s);
        if(imgOk(s) && acc.imgs.length<240) acc.imgs.push(s);
      }
      var um=s.match(/https?:\\/\\/[^"'\\\\\\s<>()]+/g)||[];
      for(var i=0;i<um.length && i<30;i++){
        var u=um[i].replace(/[),.;]+$/,'');
        if(imgOk(u) && acc.imgs.length<240) acc.imgs.push(u);
      }
      if(/<\\/?(p|div|span|section|br|img|li|h[1-6])\\b/i.test(s)){
        var t=htmlText(s); if(t.length>=12 && acc.texts.length<200) acc.texts.push(t);
        var re=/(?:src|data-src|data-original)\\s*=\\s*["']([^"']+)["']/gi; var mm;
        while((mm=re.exec(s))!==null){ var uu=mm[1].trim(); if(uu.indexOf('//')===0) uu='https:'+uu; if(imgOk(uu) && acc.imgs.length<240) acc.imgs.push(uu); }
      } else if(s.length>=35 && /[\\u4e00-\\u9fa5]/.test(s) && !/^(http|data:)/i.test(s) && acc.texts.length<200){
        acc.texts.push(s);
      }
      return;
    }
    if(Object.prototype.toString.call(o)==='[object Array]'){
      for(var ai=0; ai<o.length && ai<400; ai++) walk(o[ai],d+1,acc);
      return;
    }
    if(typeof o==='object'){
      var ks=Object.keys(o);
      for(var ki=0; ki<ks.length; ki++){
        var k=ks[ki], v=o[k];
        if(typeof v==='string'){
          if(!acc.t && /^(title|docTitle|doc_title)$/i.test(k) && v.trim().length>=2) acc.t=clean(v);
          if(!acc.a && /^(author|uname|userName|nickname|uploader|creator)$/i.test(k) && v.trim().length>=1 && v.length<60) acc.a=clean(v);
        }
        if(typeof v==='string' && /base64|avatar|icon|qrcode/i.test(k)) continue;
        walk(v,d+1,acc);
      }
    }
  }
  try{
    var title=document.title||'';
    var bodyText=(document.body && document.body.innerText)||'';
    if(title.indexOf('百度安全验证')>=0 || bodyText.indexOf('请依次点击')>=0 || bodyText.indexOf('百度安全验证')>=0 || bodyText.indexOf('校验失败')>=0){
      return JSON.stringify({err:'verify', t:title, url:location.href});
    }
    var out={t:'',a:'',cover:'',text:'',pages:[],imgs:[],urls:[]};
    out.t=clean(title.replace(/\\s*[-_]\\s*百度文库.*$/,''));
    try{ var h1=document.querySelector('h1'); var h1t=h1?clean(h1.innerText):''; if(h1t.length>2 && h1t.length>out.t.length && h1t.indexOf('百度安全')<0) out.t=h1t; }catch(e){}
    try{ var ogt=document.querySelector('meta[property="og:title"]'); if(ogt && ogt.content){ var ogt2=clean(ogt.content); if(ogt2.length>out.t.length) out.t=ogt2; } }catch(e){}
    try{ var oga=document.querySelector('meta[name="author"]'); if(oga && oga.content) out.a=clean(oga.content); }catch(e){}
    try{ var ogi=document.querySelector('meta[property="og:image"]'); if(ogi && ogi.content) out.cover=ogi.content; }catch(e){}
    var acc={texts:[],imgs:[],urls:[],t:'',a:''};
    // 页面中已渲染的正文区域
    var sels=['.reader-page','.reader-page-wrap','.reader-box','.doc-content','.doc-text','#pageContainer','[class*="reader-page"]','[class*="read-page"]','[class*="page-content"]','[class*="doc-content"]','[class*="content-wrap"]'];
    var best='';
    for(var si=0; si<sels.length; si++){
      var nodes=document.querySelectorAll(sels[si]);
      if(!nodes.length) continue;
      var buf=[];
      for(var ni=0; ni<nodes.length; ni++){
        var tx=clean(nodes[ni].innerText||'');
        if(tx.length>=25 && buf.indexOf(tx)<0) buf.push(tx);
      }
      var joined=buf.join('\\n\\n');
      if(joined.length>best.length) best=joined;
    }
    if(best.length<40){
      var all=clean(bodyText);
      if(all.length>40) best=all.slice(0, 120000);
    }
    if(best) acc.texts.push(best);
    // 页面图片（含懒加载与背景图）
    var imgs=[];
    try{
      var imgsEl=document.querySelectorAll('img');
      for(var ii=0; ii<imgsEl.length; ii++){
        var im=imgsEl[ii];
        var us=[im.currentSrc||'', im.src||'', im.getAttribute('data-src')||'', im.getAttribute('data-original')||'', im.getAttribute('data-lazy-src')||''];
        var w=im.naturalWidth||0, h=im.naturalHeight||0;
        if(w>0 && w<260 && h<260) continue;
        for(var ui=0; ui<us.length; ui++){
          var u=us[ui]; if(!u) continue; if(u.indexOf('//')===0) u='https:'+u; if(!/^https?:/i.test(u)) continue;
          if(!imgOk(u)) continue;
          imgs.push(u);
        }
      }
      var bgs=document.querySelectorAll('[style*="background-image"]');
      for(var bi=0; bi<bgs.length && bi<400; bi++){
        var bg=bgs[bi].getAttribute('style')||'';
        var re=/url\\(["']?([^"')]+)["']?\\)/g; var m;
        while((m=re.exec(bg))!==null){ var bu=m[1]; if(bu.indexOf('//')===0) bu='https:'+bu; if(imgOk(bu)) imgs.push(bu); }
      }
    }catch(e){}
    // 页面全局数据
    var states=[];
    try{ if(window.pageData) states.push(window.pageData); }catch(e){}
    try{ if(window.__INITIAL_STATE__) states.push(window.__INITIAL_STATE__); }catch(e){}
    try{ if(window.__NUXT__) states.push(window.__NUXT__); }catch(e){}
    for(var st=0; st<states.length; st++) walk(states[st],0,acc);
    // 尝试在页面上下文请求 htmlUrls/json 页
    var fetched=0;
    for(var ux=0; ux<acc.urls.length && ux<30 && fetched<18; ux++){
      try{
        var ju=acc.urls[ux];
        if(!/^https?:/i.test(ju)) continue;
        fetched++;
        var rr=await fetch(ju,{credentials:'include'});
        if(!rr.ok) continue;
        var tt=await rr.text();
        if(tt.length>2500000) continue;
        var jj=null; try{ jj=JSON.parse(tt); }catch(e){}
        if(jj && typeof jj==='object') walk(jj,0,acc);
        else if(/<p|<div|<span|shapes/i.test(tt)){ var ht=htmlText(tt); if(ht.length>=20) acc.texts.push(ht); }
      }catch(e){}
    }
    var uniq=[]; var seen={};
    var allImgs=imgs.concat(acc.imgs);
    for(var ai2=0; ai2<allImgs.length; ai2++){
      var iu=allImgs[ai2]; if(!iu) continue; if(iu.indexOf('//')===0) iu='https:'+iu; if(!imgOk(iu)) continue;
      if(seen[iu]) continue; seen[iu]=1; uniq.push(iu);
    }
    out.imgs=uniq.slice(0,150);
    out.urls=acc.urls.slice(0,20);
    if(!out.t && acc.t) out.t=acc.t;
    if(!out.a && acc.a) out.a=acc.a;
    var texts=[];
    for(var ti=0; ti<acc.texts.length; ti++){ var tx2=clean(acc.texts[ti]); if(tx2.length>=12 && texts.indexOf(tx2)<0) texts.push(tx2); }
    out.text=texts.join('\\n\\n').slice(0,300000);
    if(!out.cover && out.imgs.length) out.cover=out.imgs[0];
    return JSON.stringify(out);
  }catch(e){ return JSON.stringify({err:'js', msg:String((e&&e.message)||e).slice(0,120)}); }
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

const parseWinIds = new Set();

const DOC88_JS = `(function(){
  try {
    var title = (document.title || '').replace(/\\s*-\\s*道客巴巴.*$/, '');
    var bodyText = document.body ? (document.body.innerText || '') : '';
    var gate = title.indexOf('安全验证') >= 0 || bodyText.indexOf('滑动验证') >= 0 || bodyText.indexOf('拖动滑块') >= 0;
    if (gate) {
      window.__d88 = JSON.stringify({gate:1, title:title, pages:[], count:0});
      return;
    }
    var cs = document.querySelectorAll('canvas');
    var pages = [];
    for (var i = 0; i < cs.length && pages.length < 6; i++) {
      var c = cs[i];
      if (!c || c.width < 200 || c.height < 200) { continue; }
      try {
        var w = c.width, h = c.height;
        var scale = Math.min(1, 1600 / Math.max(w, h));
        var ow = Math.max(1, Math.round(w * scale));
        var oh = Math.max(1, Math.round(h * scale));
        var oc = document.createElement('canvas');
        oc.width = ow; oc.height = oh;
        var ctx = oc.getContext('2d');
        if (!ctx) { continue; }
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, ow, oh);
        ctx.drawImage(c, 0, 0, ow, oh);
        var du = oc.toDataURL('image/png');
        if (du && du.length > 5000) { pages.push(du); }
      } catch (e1) {}
    }
    window.__d88 = JSON.stringify({gate:0, title:title, pages:pages, count:cs.length});
  } catch (e) {
    window.__d88 = '';
  }
})()`;

const BG_JS = (() => {
  try { return fs.readFileSync(path.join(__dirname, 'bg.min.js'), 'utf8'); } catch (e) { return ''; }
})();

async function withWin(opts, fn) {
  opts = opts || {};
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
  parseWinIds.add(win.webContents.id);
  let hooked = false;
  if (opts.hook !== false) {
    try {
      // 必须等初始 about:blank 提交后 CDP 命令才会响应
      await win.loadURL('about:blank').catch(() => {});
      win.webContents.debugger.attach('1.3');
      await win.webContents.debugger.sendCommand('Page.enable');
      await win.webContents.debugger.sendCommand('Page.addScriptToEvaluateOnNewDocument', { source: HOOK_JS });
      hooked = true;
    } catch (e) { hooked = false; }
  }
  try {
    return await fn(win);
  } finally {
    if (hooked) {
      try { if (win.webContents.debugger.isAttached()) win.webContents.debugger.detach(); } catch (e) { /* ignore */ }
    }
    parseWinIds.delete(win.webContents.id);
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

const COOKIE_RULES = [
  { hosts: ['bilibili.com', 'b23.tv'], partition: 'persist:bilibili', keys: [
    { domain: '.bilibili.com', key: 'cookieBilibili' }] },
  { hosts: ['douyin.com', 'iesdouyin.com'], partition: 'persist:webparse', keys: [
    { domain: '.douyin.com', key: 'cookieDouyin' }] },
  { hosts: ['xiaohongshu.com', 'xhslink.com'], partition: 'persist:webparse', keys: [
    { domain: '.xiaohongshu.com', key: 'cookieXhs' }] },
  { hosts: ['kuaishou.com', 'chenzhongtech.com', 'gifshow.com'], partition: 'persist:webparse', keys: [
    { domain: '.kuaishou.com', key: 'cookieKuaishou' }] },
  { hosts: ['weibo.cn', 'weibo.com'], partition: 'persist:webparse', keys: [
    { domain: '.weibo.cn', key: 'cookieWeibo' }, { domain: '.weibo.com', key: 'cookieWeibo' }] },
  { hosts: ['ixigua.com'], partition: 'persist:webparse', keys: [
    { domain: '.ixigua.com', key: 'cookieXigua' }] },
  { hosts: ['youtube.com', 'youtu.be'], partition: 'persist:youtube', keys: [
    { domain: '.youtube.com', key: 'cookieYoutube' }] },
  { hosts: ['baidu.com'], partition: 'persist:wenku', keys: [
    { domain: '.baidu.com', key: 'cookieBaidu' }] }
];

function hostMatch(host, ruleHost) {
  const h = String(host || '').toLowerCase();
  return h === ruleHost || h.endsWith('.' + ruleHost);
}

/** 解析前把设置里保存的 Cookie 灌回隐藏浏览器，保证登录态跨启动保持 */
async function restoreCookiesForLink(link) {
  let host = '';
  try { host = new URL(link).hostname; } catch (e) { host = ''; }
  if (!host) return;
  let settings = {};
  try { settings = require('./store').getStore().settings || {}; } catch (e) { return; }
  for (const rule of COOKIE_RULES) {
    if (!rule.hosts.some((rh) => hostMatch(host, rh))) continue;
    for (const k of rule.keys) {
      const ck = String(settings[k.key] || '').trim();
      if (ck.indexOf('=') >= 0) await applySettingsCookie(rule.partition, k.domain, ck);
    }
  }
}

function isWindowAbort(err) {
  return /Object has been destroyed|destroyed/i.test(String(err && err.message || err));
}

module.exports = {
  isParseWindow(id) { return parseWinIds.has(id); },
  /** 抖音 detail 通道：在 www.douyin.com 首页上下文调 aweme/detail，拿全档码率表 */
  async runDouyinDiag(awemeId, timeoutMs = 40000) {
    await restoreCookiesForLink('https://www.douyin.com/');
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
    await restoreCookiesForLink(link);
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
    await restoreCookiesForLink(link);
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
    if (m) {
      target = /\/dx\//.test(link)
        ? ('https://m.ixigua.com/dx/' + m[0])
        : ('https://m.ixigua.com/video/' + m[0] + '/');
    }
    await restoreCookiesForLink(link);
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
    await restoreCookiesForLink(link);
    const tg = /(?:[?&]v=|youtu\.be\/|\/shorts\/|\/embed\/|\/live\/)([A-Za-z0-9_-]{11})/.exec(link);
    const target = tg ? ('https://www.youtube.com/watch?v=' + tg[1]) : link;
    return withWin({ partition: 'persist:youtube' }, async (win) => {
      const withPotField = (raw, pot) => {
        if (!raw || raw === 'null' || String(raw).indexOf('ERR:') === 0) return raw || '';
        try {
          const j = JSON.parse(raw);
          if (pot && !j.pot) j.pot = pot;
          return JSON.stringify(j);
        } catch (e) { return raw; }
      };
      const isOk = (raw) => {
        if (!raw || raw === 'null' || String(raw).indexOf('ERR:') === 0) return false;
        try {
          const j = JSON.parse(raw);
          return j.st === 'OK' && (((j.v && j.v.length) || (j.aud && j.aud.length)) || (j.hls && String(j.hls).length > 20));
        } catch (e) { return false; }
      };
      try {
        await loadUrl(win, target, USER_AGENTS.safari, 30000);
        await sleep(2500);
        const raw1 = String(await win.webContents.executeJavaScript(YT_JS, true).catch(() => 'null') || 'null');
        const saveRaw1 = isOk(raw1) ? raw1 : '';
        // 1) 向 InnerTube 要多客户端画质清单（浏览器页面直接 get 不到时靠这里）
        await win.webContents.executeJavaScript('window.__ytp = "";', true).catch(() => {});
        win.webContents.executeJavaScript(YT_INNER_JS, true).catch(() => {});
        let raw2 = String(await pollJs(win, '(window.__ytp || "")', 12, 1500) || '');
        if (raw2.indexOf('NOKEY') === 0) raw2 = '';
        let best = '';
        if (isOk(raw2)) {
          try { best = JSON.parse(raw2).hls ? raw2 : (saveRaw1 || raw2); } catch (e) { best = saveRaw1 || raw2; }
        } else {
          best = saveRaw1 || raw2 || raw1 || '';
        }
        // 2) 没有 HLS 且 URL 不带 pot：走 BotGuard 生成 PO Token 后重取（同鸿蒙 ytPotProbe/ytPotBuild/ytPotReparse）
        let hasHls = false, hasPot = false;
        try {
          const bj = JSON.parse(best);
          hasHls = !!(bj.hls && String(bj.hls).length > 20);
          hasPot = JSON.stringify(bj.v || []).indexOf('pot=') >= 0;
        } catch (e) { /* ignore */ }
        if (!hasHls && !hasPot && BG_JS.length > 1000) {
          win.webContents.executeJavaScript('(function(){try{var v=document.querySelector("video");if(!v)return 0;v.muted=true;var p=v.play();if(p&&p.catch)p.catch(function(){});return 1}catch(e){return 0}})()', true).catch(() => {});
          await sleep(2500);
          await win.webContents.executeJavaScript('(function(){if(!window.BgUtils){' + BG_JS + '}return 1})()', true).catch(() => {});
          await win.webContents.executeJavaScript(YT_POT_JS, true).catch(() => {});
          let pot = '', potS = '', st = '';
          for (let i = 0; i < 14; i++) {
            await sleep(1500);
            try {
              const v = String(await win.webContents.executeJavaScript('(window.__pot||"")+"|"+(window.__potS||"")+"|"+(window.__potStatus||"")', true) || '');
              const parts = v.split('|');
              pot = parts[0] || '';
              potS = parts[1] || '';
              st = parts[2] || '';
              if (pot.length > 10 || potS.length > 10) break;
              if (st.indexOf('err') === 0 || st === 'nobg') break;
            } catch (e) { break; }
          }
          if (pot.length > 10 || potS.length > 10 || st.indexOf('ok') === 0) {
            await win.webContents.executeJavaScript('window.__ytp = "";', true).catch(() => {});
            win.webContents.executeJavaScript(YT_INNER_JS, true).catch(() => {});
            const raw3 = String(await pollJs(win, '(window.__ytp || "")', 10, 1500) || '');
            if (isOk(raw3)) {
              let hasV = false;
              try { hasV = !!(JSON.parse(raw3).v || []).length; } catch (e) { /* ignore */ }
              if (hasV || !isOk(best)) best = raw3;
              if (hasV) best = withPotField(best, pot);
            }
          }
        }
        // 3) 页面自己的请求里若已出现 pot，也补进结果
        try {
          const cap = await win.webContents.executeJavaScript('(window.__ytPots && window.__ytPots.length) ? window.__ytPots[0] : ""', true).catch(() => '');
          if (cap && String(cap).length > 10) best = withPotField(best, String(cap));
        } catch (e) { /* ignore */ }
        return best || '';
      } catch (e) { return ''; }
    });
  },

  /** 通用浏览器兜底：真加载分享页，从页面/资源列表/video 标签抓直链 */
  async runGenericWeb(link) {
    await restoreCookiesForLink(link);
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

  /** 百度文库：隐藏浏览器加载文档页，抓取渲染后的正文/页面图/接口数据；遇到安全验证直接回传便于提示 */
  async runWenkuWeb(link) {
    await restoreCookiesForLink(link);
    return withWin({ partition: 'persist:wenku', hook: false }, async (win) => {
      const hits = [];
      let attached = false;
      let dbg = null;
      try {
        await win.loadURL('about:blank').catch(() => {});
        dbg = win.webContents.debugger;
        dbg.attach('1.3');
        attached = true;
        await dbg.sendCommand('Network.enable');
        dbg.on('message', (ev, method, params) => {
          if (method !== 'Network.responseReceived' || hits.length >= 24) return;
          const resp = (params && params.response) || {};
          const u = String(resp.url || '');
          const mime = String(resp.mimeType || '');
          if (/\.(?:js|css|png|jpe?g|webp|gif|svg|woff2?)(\?|$)/i.test(u)) return;
          if (/seccaptcha|passport|captcha|login|verify/i.test(u)) return;
          if (!/wenku\.baidu\.com|wk\.baidu\.com|wkretype|wkctoimage|bdimg|htmlUrls|getdocinfo|docInfo|retype/i.test(u)) return;
          if (mime.indexOf('json') < 0 && !/wkapi|bdjson|retype|htmlUrls|getdocinfo|reader|docInfo/i.test(u)) return;
          const rid = params.requestId;
          if (!rid || hits.some((x) => x._rid === rid)) return;
          hits.push({ _rid: rid, u, m: mime, b: '' });
          dbg.sendCommand('Network.getResponseBody', { requestId: rid }).then((r) => {
            const body = String((r && r.body) || '');
            const dec = r && r.base64Encoded ? Buffer.from(body, 'base64').toString('utf8') : body;
            if (dec.length > 60 && dec.length < 2500000) {
              const slot = hits.find((x) => x._rid === rid);
              if (slot) slot.b = dec;
            }
          }).catch(() => {});
        });
      } catch (e) { /* 调试器不可用时仅靠页面提取 */ }
      try {
        await loadUrl(win, link, USER_AGENTS.pc, 40000);
        await sleep(2500);
        // 逐段滚动触发懒加载的文档页图片/分页数据
        try {
          await win.webContents.executeJavaScript(`(async function(){
            var sc=document.scrollingElement||document.documentElement;
            for(var i=0;i<8;i++){ window.scrollBy(0,700); if(sc) sc.scrollTop+=700; await new Promise(function(r){setTimeout(r,350);}); }
            window.scrollTo(0,0); if(sc) sc.scrollTop=0;
            return 1;
          })()`, true);
        } catch (e) { /* ignore */ }
        await sleep(1200);
        let pageRaw = '';
        let page = null;
        for (let i = 0; i < 4; i++) {
          try {
            pageRaw = String(await win.webContents.executeJavaScript(WENKU_JS, true) || '');
            page = JSON.parse(pageRaw);
          } catch (e) { page = null; }
          if (page && page.err === 'verify') {
            if (i === 0) { await sleep(2500); continue; }
            break;
          }
          if (page && ((page.text && String(page.text).length >= 30) || (page.imgs && page.imgs.length > 0))) break;
          await sleep(1800);
        }
        await sleep(600); // 等最后一个接口响应体返回
        const cleanHits = hits.filter((h) => h.b && h.b.length > 60).map((h) => ({ u: h.u, m: h.m, b: h.b })).slice(0, 20);
        return JSON.stringify({ page: page || { err: 'empty' }, hits: cleanHits });
      } catch (e) {
        return JSON.stringify({ page: { err: 'load', msg: String((e && e.message) || e).slice(0, 120) }, hits: [] });
      } finally {
        try { if (dbg) dbg.removeAllListeners('message'); } catch (e) { /* ignore */ }
        if (attached) { try { if (dbg && dbg.isAttached()) dbg.detach(); } catch (e) { /* ignore */ } }
      }
    });
  },

  /** B站兜底：恢复登录态，在视频页上下文内 fetch view/playurl，按 qn 逐档降级直到拿到可用 DASH/durl */
  async runBiliWeb(link) {
    await restoreCookiesForLink(link);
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
          var out = { view: null, dash: null, mp4: null, qn: 0 };
          var v = await jget('https://api.bilibili.com/x/web-interface/view?bvid=${bvid}');
          if (!v || v.code !== 0 || !v.data) return JSON.stringify({ err: 'view' });
          out.view = v.data;
          var d = v.data;
          var cid = d.cid || (d.pages && d.pages[0] && d.pages[0].cid);
          var pi = ${pIndex} || 1;
          if (d.pages && d.pages.length >= pi && d.pages[pi - 1] && d.pages[pi - 1].cid) cid = d.pages[pi - 1].cid;
          if (!cid) return JSON.stringify({ err: 'cid' });
          var key = (d.aid && String(d.aid) !== '0') ? ('avid=' + d.aid) : ('bvid=' + d.bvid);
          var base = 'https://api.bilibili.com/x/player/playurl?' + key + '&cid=' + cid + '&fnver=0&fourk=1&try_look=1';
          var qns = [120, 116, 112, 80, 74, 64, 32];
          for (var qi = 0; qi < qns.length; qi++) {
            var r = await jget(base + '&qn=' + qns[qi] + '&fnval=4048');
            if (r && r.code === 0 && r.data) {
              var hasV = r.data.dash && r.data.dash.video && r.data.dash.video.length > 0;
              var hasD = r.data.durl && r.data.durl.length > 0;
              if (hasV || hasD) { out.dash = r; out.qn = qns[qi]; break; }
            }
          }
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


  /** 道客巴巴：隐藏窗口打开文档页，轮询 canvas 试读页（支持人工完成安全验证） */
  async runDoc88(link) {
    return withWin({ partition: 'persist:doc88', hook: false }, async (win) => {
      try {
        await loadUrl(win, link, USER_AGENTS.pc, 40000);
        for (let i = 0; i < 70; i++) {
          await sleep(i === 0 ? 2600 : 2200);
          if (win.isDestroyed()) return '';
          let raw = '';
          try { raw = String(await win.webContents.executeJavaScript(DOC88_JS, true) || ''); } catch (e) { raw = ''; }
          if (!raw) {
            try { raw = String(await win.webContents.executeJavaScript('window.__d88 || ""', true) || ''); } catch (e) { raw = ''; }
          }
          // 部分页面 executeJavaScript 返回 JSON 字符串本身，兼容双编码
          if (raw.length > 2 && raw.charAt(0) === '"') {
            try { raw = JSON.parse(raw); } catch (e) { /* ignore */ }
          }
          if (!raw || raw === 'null' || raw.length < 5) continue;
          let obj;
          try { obj = JSON.parse(raw); } catch (e) { continue; }
          if (obj.gate === 1) {
            try {
              if (!win.isDestroyed()) {
                if (!win.isVisible()) { win.show(); win.focus(); }
                win.setTitle('道客巴巴 - 请在页面完成安全验证（通过后自动继续）');
              }
            } catch (e) { /* ignore */ }
            continue;
          }
          if (obj.pages && obj.pages.length > 0) return JSON.stringify(obj);
        }
        return '';
      } catch (e) {
        return '';
      }
    });
  },

  /** 51CTO：新版 EdgeOne JS 挑战页由隐藏浏览器自动执行，拿到课时页 HTML 与 Cookie */
  async run51ctoWeb(link) {
    const target = String(link || '');
    const lid = (target.match(/\/lesson\/([0-9]{4,})/) || [])[1];
    const pageUrl = lid ? ('https://edu.51cto.com/lesson/' + lid + '.html') : target;
    return withWin({ partition: 'persist:51cto', hook: false }, async (win) => {
      try {
        await loadUrl(win, pageUrl, USER_AGENTS.pc, 35000);
        for (let i = 0; i < 18; i++) {
          await sleep(i === 0 ? 2200 : 1500);
          if (win.isDestroyed()) return '';
          let st = '';
          try {
            st = String(await win.webContents.executeJavaScript(`(function(){
              try {
                var h = document.documentElement.outerHTML || '';
                var ch = !!window.solveChallenge;
                if (!ch && h.length > 30000 && (h.indexOf('vod_video_id') >= 0 || h.indexOf('var mp4url') >= 0 || h.indexOf('playid') >= 0)) return 'VOD';
                return ch ? 'CHALLENGE' : ('LEN:' + h.length);
              } catch (e) { return 'ERR'; }
            })()`, true) || '');
          } catch (e) { st = ''; }
          if (st === 'VOD') {
            const html = String(await win.webContents.executeJavaScript('document.documentElement.outerHTML', true) || '');
            let cookies = '';
            try {
              const cs = await session.fromPartition('persist:51cto').cookies.get({ domain: '.51cto.com' });
              cookies = cs.map((c) => c.name + '=' + c.value).join('; ');
            } catch (e) { /* ignore */ }
            if (html.length > 30000) return JSON.stringify({ html: html, cookies: cookies });
          }
        }
        return '';
      } catch (e) {
        return '';
      }
    });
  },

  /** 打开可见登录窗口，登录后返回该域名的 Cookie 串 */
  async openLoginWindow(url, domain, partition, title, ua) {
    return new Promise((resolve) => {
      const win = new BrowserWindow({
        width: 1080, height: 760, title: title || '登录',
        webPreferences: { partition, nodeIntegration: false, contextIsolation: true }
      });
      if (ua) { try { win.webContents.setUserAgent(ua); } catch (e) { /* ignore */ } }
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