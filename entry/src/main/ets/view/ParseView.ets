import { pasteboard } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { webview } from '@kit.ArkWeb';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { CollectionPart, MediaItem, MediaVariant } from '../model/Types';
import { Parser, TextKit } from '../service/Parser';
import { StrategyStore } from '../service/StrategyStore';
import { ParseDiag } from '../service/ParseDiag';
import { Http, HttpResp, UA_IOS, UA_PC } from '../service/HttpClient';
import { Downloader } from '../service/Downloader';
import { YtNative } from '../service/YtNative';
import { AppStore } from '../store/AppStore';
import { Theme, PlatformStyle, Fmt, IconColor } from '../common/Theme';
import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Exporter } from '../service/Exporter';

interface BatchParseResult {
  item: MediaItem | null;
  msg: string;
}

/** 设备端生成 PO Token：att/get 取 challenge → 加载 interpreter → BotGuard snapshot → GenerateIT → mint */
const YT_POT_JS: string = `(function(){
  window.__pot = ''; window.__potStatus = 'start';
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
      window.__itj = JSON.stringify(itj).substring(0, 150);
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

/** 页面脚本执行前注入：劫持 fetch / XHR，把 aweme/detail 的响应体留在 window.__dyHits */
const HOOK_JS: string = `(function(){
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


/** 诊断脚本：检查签名入口、Cookie、detail 接口与码率表（不改动解析流程，只打日志） */
const DIAG_JS: string = `(async function(){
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

const DIAG_POLL_JS: string = '(window.__diag || "")';

interface GearItem {
  g?: string;
  b?: number;
  u?: string;
  w?: number;
  h?: number;
}

interface DetailCacheEntry {
  at: number;
  data: string;
}

interface DetailRes {
  gears?: GearItem[];
  t?: string;
  a?: string;
  cv?: string;
}

interface GrabRes {
  u?: string[];
  t?: string;
  c?: string;
  imgs?: string[];
  gears?: GearItem[];
}

/** 在网页上下文里扫一遍页面源码，把 mp4 / m3u8 直链抓出来 */
interface BiliVStream {
  id?: number;
  w?: number;
  h?: number;
  bw?: number;
  u?: string;
  c?: number;
  width?: number;
  height?: number;
  bandwidth?: number;
  baseUrl?: string;
  base_url?: string;
  codecid?: number;
}

interface BiliAStream {
  id?: number;
  bw?: number;
  u?: string;
  bandwidth?: number;
  baseUrl?: string;
  base_url?: string;
}

interface BiliDurl {
  u?: string;
  size?: number;
  url?: string;
  length?: number;
}

interface BiliDash {
  video?: BiliVStream[];
  audio?: BiliAStream[];
}

interface BiliPlayData {
  quality?: number;
  dash?: BiliDash;
  durl?: BiliDurl[];
  accept_quality?: number[];
}

interface BiliPlay {
  code?: number;
  data?: BiliPlayData;
}

interface BiliMeta {
  bvid?: string;
  cid?: string;
  aid?: string;
  t?: string;
  dur?: number;
  login?: boolean;
  /** 作者名 / 封面（view 接口 owner.name 与 pic） */
  a?: string;
  c?: string;
  /** 合集标题 + 合集/分P 全部单集（在 view 接口里取） */
  colTitle?: string;
  col?: CollectionPart[];
}

interface BiliPageData {
  cid?: number;
  page?: number;
  part?: string;
  duration?: number;
}

interface BiliSeasonEpisodeArc {
  duration?: number;
  pic?: string;
  title?: string;
  cid?: number;
  aid?: number;
  bvid?: string;
}

interface BiliSeasonEpisode {
  aid?: number;
  bvid?: string;
  cid?: number;
  title?: string;
  cover?: string;
  duration?: number;
  arc?: BiliSeasonEpisodeArc;
  page?: BiliPageData;
}

interface BiliSeasonSection {
  title?: string;
  episodes?: BiliSeasonEpisode[];
}

interface BiliSeason {
  title?: string;
  sections?: BiliSeasonSection[];
}

interface BiliOwner {
  name?: string;
}

interface BiliViewData {
  bvid?: string;
  aid?: number;
  cid?: number;
  title?: string;
  duration?: number;
  pic?: string;
  owner?: BiliOwner;
  pages?: BiliPageData[];
  ugc_season?: BiliSeason;
}

interface BiliView {
  code?: number;
  data?: BiliViewData;
}

/** 1) 视频页里读 __INITIAL_STATE__ 拿 cid / 标题（同源，无跨域） */
const BILI_META_JS: string = `(function(){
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

/** 2) 顶层导航到 playurl 接口后，页面正文就是 JSON（同 WebView 自动带登录 Cookie） */
const BILI_BODY_JS: string = `(function(){
  try {
    var t = (document.body ? document.body.innerText : '') || '';
    if (t.length > 1500000) { t = t.substring(0, 1500000); }
    return t;
  } catch (e) { return ''; }
})()`;

const BILI_POLL_JS: string = '(window.__bili || "")';

/* 长视频平台：公开视频的 playerResponse 直接挂在 window 上，就地裁剪只回传必要字段 */
interface YtStream {
  h?: number;
  w?: number;
  q?: string;
  b?: number;
  u?: string;
  m?: string;
}

interface YtVar {
  w?: number;
  h?: number;
  bw?: number;
  c?: string;
  u?: string;
  a?: string;
}

interface YtRes {
  st?: string;
  t?: string;
  by?: string;
  dur?: number;
  th?: string;
  v?: YtStream[];
  aud?: YtStream[];
  mx?: YtStream[];
  dbg?: string;
  hls?: string;
  hlsv?: YtVar[];
}

const YT_JS: string = `(function(){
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

const YT_INNER_JS: string = `(async function(){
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
    var PO = (window.__potS || '');
    var sts = 0;
    try { sts = Number(window.ytcfg.get('STS') || 0); } catch (e) {}
    var safariUA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)';
    var list0 = [
      { clientName: 'WEB', clientVersion: '2.20260708.00.00', id: '1',
        userAgent: navigator.userAgent, tag: 'WEB' },
      { clientName: 'WEB', clientVersion: '2.20260708.00.00', id: '1',
        userAgent: safariUA, tag: 'SAFARI' },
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
    var vi = 0;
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
    dbg.push('LOGIN=' + li + ' CK=' + ck + ' VIS=' + (vis ? String(vis).length : 0));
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
        if (PO.length > 20 && !cl.potOff) { body.serviceIntegrityDimensions = { poToken: PO }; }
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
        if (hls && String(hls).length > 20) {
          window.__ythls = String(hls);
        }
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

interface XhsRes {
  t?: string;
  a?: string;
  c?: string;
  v?: string;
  imgs?: string[];
}

/** 微博/西瓜页面回传的直链条目 */
interface WbVar {
  q?: string;
  u?: string;
  w?: number;
  h?: number;
}

interface WbRes {
  t?: string;
  a?: string;
  c?: string;
  d?: number;
  w?: number;
  h?: number;
  oid?: string;
  v?: WbVar[];
  imgs?: string[];
}

interface WbH5Info {
  title?: string;
  nickname?: string;
  duration?: string | number;
  cover_image?: string;
  stream_url?: string;
  urls?: Record<string, string>;
}

interface WbH5Data {
  Component_Play_Playinfo?: WbH5Info;
}

interface WbH5Res {
  data?: WbH5Data;
}

interface XgRes {
  t?: string;
  a?: string;
  c?: string;
  v?: WbVar[];
}

/** 图文平台笔记页：直接读页面自己的 __INITIAL_STATE__，拿走 masterUrl 与图集 */
const XHS_JS: string = `(function(){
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

const XHS_POLL_JS: string = '(window.__xhs || "")';

/** 社交平台 m 站状态页：读 $render_data，没有再同源 fetch /statuses/show（页面自带访客 Cookie） */
const WEIBO_JS: string = `(function(){
  window.__wb = '';
  try {
    var finish = function(st){
      if (!st) { return; }
      var out = {t: '', a: '', c: '', d: 0, w: 0, h: 0, oid: '', v: [], imgs: []};
      var pi = st.page_info || {};
      out.oid = pi.object_id ? String(pi.object_id) : '';
      var txt = pi.page_title || st.text_raw || st.text || '';
      out.t = String(txt).replace(/<[^>]+>/g, '').substring(0, 80);
      out.a = (st.user && st.user.screen_name) || '';
      out.c = (pi.page_pic && pi.page_pic.url) || '';
      var mi = pi.media_info || {};
      out.d = Number(mi.duration || mi.video_duration || 0) || 0;
      var bs = String.fromCharCode(92);
      var seen = {};
      var pushU = function(q2, u2) {
        if (!u2 || typeof u2 !== 'string') { return; }
        var s2 = u2.split(bs).join('');
        var k2 = s2.indexOf('http');
        if (k2 < 0) { return; }
        s2 = s2.substring(k2);
        var e2 = s2.length;
        for (var j2 = 0; j2 < s2.length; j2++) {
          var ch2 = s2.charAt(j2);
          if (ch2 === '"' || ch2 === "'" || ch2 === ' ' || ch2 === '<' || ch2 === ')') { e2 = j2; break; }
        }
        var pu = s2.substring(0, e2);
        if (!pu || pu.indexOf('http') !== 0 || seen[pu]) { return; }
        seen[pu] = 1;
        var w2 = 0, h2 = 0, qq = q2 || '';
        var tm = pu.match(/[?&]template=([0-9]+)x([0-9]+)/);
        if (tm) { w2 = Number(tm[1]) || 0; h2 = Number(tm[2]) || 0; }
        if (!qq) { var lm = pu.match(/[?&]label=([A-Za-z0-9_]+)/); if (lm) { qq = lm[1]; } }
        out.v.push({q: String(qq), u: pu, w: w2, h: h2});
      };
      try {
        var ur = pi.urls || {};
        var uk = Object.keys(ur);
        for (var ui = 0; ui < uk.length; ui++) { pushU('', ur[uk[ui]]); }
      } catch (e0) {}
      try {
        var pl = mi.playback_list || [];
        for (var i = 0; i < pl.length; i++) {
          var it = pl[i] || {};
          var mm = it.meta || {};
          var q = mm.quality || it.meta_quality || it.quality || mm.label || it.label || it.meta_label || '';
          if (mm.quality_desc && !q) { q = mm.quality_desc; }
          if (!out.d && mm.duration) { out.d = Number(mm.duration) || 0; }
          pushU(String(q || ''), (it.play_info && it.play_info.url) || it.url || '');
        }
      } catch (e3) {}
      try {
        if (mi.stream_url_hd) { pushU('', mi.stream_url_hd); }
        if (mi.stream_url) { pushU('', mi.stream_url); }
      } catch (e4) {}
      try {
        var vel = document.querySelector('video');
        if (vel) {
          if (!out.d && vel.duration && isFinite(vel.duration)) { out.d = Math.round(vel.duration); }
          if (!out.w && vel.videoWidth > 0) { out.w = vel.videoWidth; out.h = vel.videoHeight; }
          if (out.w > 0) {
            for (var vi = 0; vi < out.v.length; vi++) {
              if (!out.v[vi].w) { out.v[vi].w = out.w; out.v[vi].h = out.h; }
            }
          }
        }
      } catch (e6) {}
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
      if (typeof rd === 'string') { try { rd = JSON.parse(rd); } catch (e01) {} }
      if (Object.prototype.toString.call(rd) === '[object Array]') { rd = rd[0] || {}; }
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

const WB_POLL_JS: string = '(window.__wb || "")';

/** 中视频平台视频页：m 站 _SSR_DATA 给元数据，播放器解密后的 <video> src / document-start 钩子记录的媒体请求给直链 */
const XG_JS: string = `(function(){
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
    // 全量补扫：页面 HTML、SSR 数据与已加载资源里出现的所有 mp4/m3u8 直链
    var scanTxt = function(raw, lab){
      var tx = String(raw || '');
      tx = tx.split(String.fromCharCode(92) + 'u002F').join('/');
      tx = tx.split(String.fromCharCode(92) + 'u0026').join('&');
      var re2 = /https?:[^"'<>\s]+/g;
      var m2;
      while ((m2 = re2.exec(tx)) !== null) {
        var u2 = m2[0];
        if (u2.indexOf('.mp4') >= 0) { push(lab || '备源', u2); }
        else if (u2.indexOf('.m3u8') >= 0) { push('HLS', u2); }
        if (out.v.length >= 20) { break; }
      }
    };
    try { scanTxt(document.documentElement.outerHTML, '备源'); } catch (e7) {}
    try {
      var es = performance.getEntriesByType('resource');
      for (var ei = 0; ei < es.length; ei++) {
        var en = String(es[ei].name || '');
        if (en.indexOf('.mp4') >= 0) { push('备源', en); }
        else if (en.indexOf('.m3u8') >= 0) { push('HLS', en); }
      }
    } catch (e8) {}
    if (out.v.length) { window.__xg = JSON.stringify(out); }
  } catch (e) { window.__xg = ''; }
})()`;

const XG_POLL_JS: string = '(window.__xg || "")';

const EXTRACT_JS: string = `(function(){
  try{
    var bs = String.fromCharCode(92);
    var nl = String.fromCharCode(10);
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
    // 页面数据里的 masterUrl（小红书等平台视频流）
    try{
      var mre = /masterUrl"? *: *"?(https?:[^"]+)/g;
      var mm;
      while((mm = mre.exec(s)) !== null){
        var mu = mm[1];
        if(mu.length > 20 && out.indexOf(mu) < 0){ out.push(mu); }
        if(out.length >= 60){ break; }
      }
    }catch(e4){}
    var imgs = [];
    try{
      var is = document.getElementsByTagName('img');
      for(var ii = 0; ii < is.length; ii++){
        var im = is[ii].currentSrc || is[ii].src || '';
        if(im && im.indexOf('http') === 0 && im.indexOf('data:') < 0 && imgs.indexOf(im) < 0){ imgs.push(im); }
        if(imgs.length >= 30){ break; }
      }
    }catch(e5){}
    try{
      var ogi = document.querySelector('meta[property=\"og:image\"]');
      if(ogi && ogi.content && imgs.indexOf(ogi.content) < 0){ imgs.unshift(ogi.content); }
    }catch(e6){}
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
      var og = document.querySelector('meta[property=\"og:image\"]');
      var og2 = document.querySelector('meta[name=\"og:image\"]');
      cov = (og && og.content) || (og2 && og2.content) || '';
    }catch(e2){}
    return JSON.stringify({u: out, t: t, c: cov, imgs: imgs, gears: gears});
  }catch(e){
    return JSON.stringify({u: [], t: ''});
  }
})()`;

@Component
export struct ParseView {
  @State input: string = '';
  @State loading: boolean = false;
  @State batchText: string = '';
  @State histVer: number = 0;
  private batchBusy: boolean = false;
  @State batchCancel: boolean = false;
  @State retryLinks: string[] = [];
  private batchRest: string[] = [];
  @State hasResult: boolean = false;
  @State parseMs: number = 0;
  @State item: MediaItem = new MediaItem();
  @State selected: number = 0;
  @State errMsg: string = '';
  @State noWm: boolean = true;
  @State imgDim: string = '';
  @State imgBytesText: string = '';
  @State variantSize: string = '';
  /** 各画质直链的体积缓存：url -> 大小文案，切换画质时直接显示 */
  @State variantSizeMap: Record<string, string> = {};
  /** 合集单集勾选状态、批量入队进度 */
  @State colSel: boolean[] = [];
  @State colBusy: boolean = false;
  @State colBusyText: string = '';
  onGoTasks: () => void = () => {
  };
  onGoMine: () => void = () => {
  };
  onScrollDir: (down: boolean) => void = () => {
  };
  private scrollAcc: number = 0;

  /** 滚动方向累积：内容下滑（手指上滑）收起 Dock，下拉时重新露出；轻微抖动不触发 */
  private reportScroll(dy: number): void {
    this.scrollAcc = this.scrollAcc + dy;
    if (this.scrollAcc > 14) {
      this.scrollAcc = 0;
      this.onScrollDir(true);
    } else if (this.scrollAcc < -14) {
      this.scrollAcc = 0;
      this.onScrollDir(false);
    }
  }

  /** 从输入/历史文本里认平台，认不出返回空 */
  private platformOf(txt: string): string {
    const t: string = txt.toLowerCase();
    const h: string = TextKit.host(TextKit.firstUrl(txt)).split(':')[0];
    if (h === 'x.com' || h === 'www.x.com' || h === 'mobile.x.com'
      || h === 'twitter.com' || h === 'www.twitter.com' || h === 'mobile.twitter.com'
      || h === 'm.twitter.com' || h === 't.co'
      || h === 'fxtwitter.com' || h === 'www.fxtwitter.com'
      || h === 'vxtwitter.com' || h === 'www.vxtwitter.com'
      || h === 'fixupx.com' || h === 'www.fixupx.com') {
      return 'twitter';
    }
    if (h === 'tumblr.com' || h === 'www.tumblr.com' || h === 'tmblr.co'
      || (h.length > 11 && h.substring(h.length - 11) === '.tumblr.com')
      || t.indexOf('.tumblr.com') >= 0) {
      return 'tumblr';
    }
    if (t.indexOf('youtu') >= 0) {
      return 'youtube';
    }
    if (t.indexOf('douyin') >= 0 || t.indexOf('iesdouyin') >= 0) {
      return 'douyin';
    }
    if (t.indexOf('xhslink') >= 0 || t.indexOf('xiaohongshu') >= 0) {
      return 'xhs';
    }
    if (t.indexOf('b23.tv') >= 0 || t.indexOf('bilibili') >= 0) {
      return 'bilibili';
    }
    if (t.indexOf('kuaishou') >= 0 || t.indexOf('gifshow') >= 0) {
      return 'kuaishou';
    }
    if (t.indexOf('weibo') >= 0 || t.indexOf('t.cn') >= 0) {
      return 'weibo';
    }
    if (t.indexOf('edu.csdn.net') >= 0) {
      return 'csdn';
    }
    if (t.indexOf('51cto.com') >= 0) {
      return '51cto';
    }
    return '';
  }

  private platforms: string[] = ['youtube', 'douyin', 'xhs', 'bilibili'];
  /** 内容类型 chips（按设计稿：长/短/图/中，纯标识，不参与筛选） */
  private chipLabels: string[] = ['长视频', '短视频', '图文', '中长视频'];
  private chipMarks: string[] = ['长', '短', '图', '中'];

  /** 顶部内容类别标识配色：长视频紫 / 短视频玫红 / 图文绿 / 中长视频蓝 */
  chipColor(i: number): string {
    if (i === 0) {
      return IconColor.content('long');
    }
    if (i === 1) {
      return IconColor.content('short');
    }
    if (i === 2) {
      return IconColor.content('image');
    }
    return IconColor.content('mid');
  }
  /** 失败原因：标题|建议 */
  private failReasons: string[] = [
    '链接已过期|分享链接 7 天内有效，超时需重新复制',
    '作品已删除或仅粉丝可见|换一个公开作品试试',
    '当前网络被平台风控|关掉代理或换 Wi-Fi 后重试'
  ];

  /** 输入框有有效内容（或正在解析）才高亮“开始解析” */
  canParse(): boolean {
    return this.input.trim().length > 0 || this.loading;
  }

  /** 历史记录显示成短地址，原始链接仍保留在数据里 */
  histLabel(h: string): string {
    let s: string = h.replace('https://', '').replace('http://', '');
    const q: number = s.indexOf('?');
    if (q > 0) {
      s = s.substring(0, q);
    }
    return s.length > 40 ? s.substring(0, 40) + '…' : s;
  }

  private emptySteps: string[] = ['复制分享链接', '粘到上面的输入框', '点「开始解析」'];

  private platformMark(p: string): string {
    if (p === 'youtube') {
      return '长';
    }
    if (p === 'douyin') {
      return '短';
    }
    if (p === 'xhs') {
      return '图';
    }
    if (p === 'kuaishou') {
      return '短';
    }
    if (p === 'weibo' || p === 'twitter' || p === 'tumblr') {
      return '社';
    }
    if (p === 'bilibili') {
      return '中';
    }
    if (p === 'csdn' || p === '51cto') {
      return '课';
    }
    return '视';
  }

  /** 只显示内容类别，不出现任何平台名 */
  inputLinkCount(): number {
    return TextKit.allUrls(this.input).length;
  }

  histItems(): string[] {
    return this.histVer >= 0 ? AppStore.history.slice(0, 5) : [];
  }

  private sourceLabel(p: string): string {
    if (p === 'douyin') {
      return '抖音';
    }
    if (p === 'xhs') {
      return '小红书';
    }
    if (p === 'kuaishou') {
      return '快手';
    }
    if (p === 'bilibili') {
      return 'B 站';
    }
    if (p === 'youtube') {
      return 'YouTube';
    }
    if (p === 'weibo') {
      return '微博';
    }
    if (p === 'twitter') {
      return '推特';
    }
    if (p === 'tumblr') {
      return 'Tumblr';
    }
    if (p === 'csdn') {
      return 'CSDN';
    }
    if (p === '51cto') {
      return '51CTO';
    }
    if (p === 'wenku') {
      return '百度文库';
    }
    return '链接';
  }

  private platformName(p: string): string {
    if (p === 'youtube') {
      return '长视频';
    }
    if (p === 'douyin' || p === 'kuaishou') {
      return '短视频';
    }
    if (p === 'xhs') {
      return '图文';
    }
    if (p === 'bilibili') {
      return '中长视频';
    }
    if (p === 'weibo' || p === 'twitter' || p === 'tumblr') {
      return '社交';
    }
    if (p === 'csdn' || p === '51cto') {
      return '课程';
    }
    if (p === 'wenku') {
      return '百度文库';
    }
    return '视频';
  }

  // 浏览器内核兜底解析
  private diagPoll: number = -1;
  private pollN: number = 0;
  @State webOn: boolean = false;
  @State webUrl: string = '';
  @State loginMode: boolean = false;
  @State loginPf: string = '';
  @State needLoginPf: string = '';
  private loginPoll: number = -1;
  private loginResolve: ((ok: boolean) => void) | null = null;
  @State webTip: string = '正在用内置浏览器加载页面，稍候…';
  private webCtrl: webview.WebviewController | null = null;
  private webResolve: ((v: string) => void) | null = null;
  private webTimer: number = -1;
  private grabRound: number = 0;
  private awemeId: string = '';
  private reloaded: boolean = false;
  private diagMode: boolean = false;
  private diagDone: ((s: string) => void) | null = null;
  private xhsMode: boolean = false;
  private biliMode: boolean = false;
  private biliDone: ((s: string) => void) | null = null;
  private biliPoll: number = -1;
  /** 批量解析时不等用户扫码登录，直接匿名取可用画质 */
  private biliAuto: boolean = false;
  private biliN: number = 0;
  private biliTry: number = 0;
  private biliStep: number = 0;
  private biliQi: number = 0;
  private biliMeta: BiliMeta = {};
  private ytMode: boolean = false;
  private ytDone: ((s: string) => void) | null = null;
  private ytPoll: number = -1;
  private ytTry: number = 0;
  private ytInner: boolean = false;
  private ytRaw: string = '';
  private ytDesktop: boolean = false;
  private bgJs: string = '';
  private ytPot: string = '';
  private ytLogin: boolean = false;
  private ytReloaded: boolean = false;
  private ytCookieTried: boolean = false;

  private loadBgJs(): string {
    if (this.bgJs.length > 0) {
      return this.bgJs;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const buf: Uint8Array = ctx.resourceManager.getRawFileContentSync('bg.min.js');
      const dec: util.TextDecoder = util.TextDecoder.create('utf-8');
      this.bgJs = dec.decodeToString(buf);
    } catch (e) {
      this.bgJs = '';
      hilog.warn(0x0000, 'shiyi', 'load bg failed');
    }
    return this.bgJs;
  }
  @State biliWaitN: number = 0;
  /** 0=尚未尝试用本地存盘 cookie 恢复登录，1=已尝试过，避免死循环 */
  private biliCk: number = 0;
  private xhsDone: ((s: string) => void) | null = null;
  private xhsPoll: number = -1;
  private xhsN: number = 0;
  private wbMode: boolean = false;
  private wbDone: ((s: string) => void) | null = null;
  private wbPoll: number = -1;
  private wbN: number = 0;
  private xgMode: boolean = false;
  private xgDone: ((s: string) => void) | null = null;
  private xgPoll: number = -1;
  private xgN: number = 0;
  /** detail 结果缓存：同一 aweme_id 30 分钟内直接复用，二次解析秒出 */
  private static dCache: Map<string, DetailCacheEntry> = new Map<string, DetailCacheEntry>();
  private static readonly D_CACHE_TTL: number = 30 * 60 * 1000;
  /** 短链 → aweme_id 缓存，省掉每次换 id 的那次网络请求 */
  private static lCache: Map<string, DetailCacheEntry> = new Map<string, DetailCacheEntry>();

  /** 页面开始加载：记住作品 id；遇到短视频平台 App 深链就换成网页版 */
  private onWebBegin(url: string): void {
    let share: string = '/share/video/';
    let idx: number = url.indexOf(share);
    if (idx < 0) {
      share = '/video/';
      idx = url.indexOf(share);
    }
    if (idx >= 0) {
      const tail: string = url.substring(idx + share.length);
      let id: string = '';
      for (let i = 0; i < tail.length; i++) {
        const ch: string = tail.charAt(i);
        if (ch >= '0' && ch <= '9') {
          id += ch;
        } else {
          break;
        }
      }
      if (id.length >= 10) {
        this.awemeId = id;
      }
    }
  }

  aboutToAppear(): void {
    this.noWm = AppStore.settings.preferNoWatermark;
  }

  private async readClipboard(): Promise<string> {
    const sys = pasteboard.getSystemPasteboard();
    const data = await sys.getData();
    const text: string = data.getPrimaryText();
    return text !== null && text !== undefined ? text : '';
  }

  async doPaste(): Promise<void> {
    try {
      const text: string = await this.readClipboard();
      if (text.length > 0) {
        this.input = text;
        return;
      }
        promptAction.showToast({ message: '剪贴板里没有文字内容' });
    } catch (e) {
      // READ_PASTEBOARD 为受限权限，普通应用拿不到，只能引导用户手动粘贴
      promptAction.showToast({ message: '无权读取剪贴板，请长按输入框选择粘贴' });
    }
  }

  copyLink(): void {
    if (!this.hasResult) {
      return;
    }
    if (this.item.textContent.length > 0) {
      try {
        const td = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, this.item.textContent);
        pasteboard.getSystemPasteboard().setData(td);
        promptAction.showToast({ message: '正文已复制' });
      } catch (e) {
        promptAction.showToast({ message: '复制失败' });
      }
      return;
    }
    let url: string = this.item.videoUrl;
    let label: string = '';
    if (this.item.variants.length > 0 && this.selected >= 0
      && this.selected < this.item.variants.length) {
      url = this.item.variants[this.selected].url;
      label = this.item.variants[this.selected].label;
    }
    if (!this.hasResult || url.length === 0) {
      return;
    }
    try {
      const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, url);
      pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({
        message: (label.length > 0 ? label + ' ' : '') + '直链已复制，可用其他下载器打开'
      });
    } catch (e) {
      promptAction.showToast({ message: '复制失败' });
    }
  }

  /* ---------------- 网页登录态（抖音/微博/快手/小红书/西瓜） ---------------- */

  private static cookieDomains(pf: string): string[] {
    if (pf === 'weibo') {
      return ['https://m.weibo.cn', 'https://weibo.com'];
    }
    if (pf === 'xhs') {
      return ['https://www.xiaohongshu.com', 'https://xhslink.cn'];
    }
    if (pf === 'kuaishou') {
      return ['https://www.kuaishou.com', 'https://m.kuaishou.com'];
    }
    if (pf === 'xigua') {
      return ['https://www.ixigua.com', 'https://m.ixigua.com'];
    }
    if (pf === 'bilibili') {
      return ['https://www.bilibili.com'];
    }
    if (pf === 'douyin') {
      return ['https://www.douyin.com', 'https://www.iesdouyin.com'];
    }
    return [];
  }

  private static loginUrl(pf: string): string {
    if (pf === 'douyin') {
      return 'https://www.douyin.com/';
    }
    if (pf === 'weibo') {
      return 'https://passport.weibo.cn/signin/login';
    }
    if (pf === 'kuaishou') {
      return 'https://passport.kuaishou.com/pc/account/login';
    }
    if (pf === 'xhs') {
      return 'https://www.xiaohongshu.com/login';
    }
    if (pf === 'xigua') {
      return 'https://www.ixigua.com/';
    }
    return '';
  }

  private static hasLoginCookie(pf: string, ck: string): boolean {
    if (ck === undefined || ck === null || ck.length < 8) {
      return false;
    }
    if (pf === 'weibo') {
      return ck.indexOf('SSOLoginState=') >= 0 && ck.indexOf('SUB=') >= 0 && ck.indexOf('SUBP=') >= 0;
    }
    if (pf === 'xhs') {
      return ck.indexOf('web_session=') >= 0;
    }
    if (pf === 'kuaishou') {
      return ck.indexOf('passToken=') >= 0;
    }
    if (pf === 'xigua') {
      return ck.indexOf('sessionid=') >= 0 || ck.indexOf('sid_tt=') >= 0;
    }
    if (pf === 'douyin') {
      return ck.indexOf('sessionid=') >= 0 || ck.indexOf('sessionid_ss=') >= 0 || ck.indexOf('sid_tt=') >= 0;
    }
    return false;
  }

  private fetchCookies(pf: string): string {
    const doms: string[] = ParseView.cookieDomains(pf);
    const parts: string[] = [];
    for (const d of doms) {
      try {
        const ck: string = webview.WebCookieManager.fetchCookieSync(d, false);
        if (ck !== undefined && ck !== null && ck.length > 0 && parts.indexOf(ck) < 0) {
          parts.push(ck);
        }
      } catch (e) {
      }
    }
    return parts.join('; ');
  }

  private storePlatformCookie(pf: string, ck: string): void {
    const st = AppStore.settings;
    if (pf === 'weibo') {
      st.cookieWeibo = ck;
    } else if (pf === 'douyin') {
      st.cookieDouyin = ck;
    } else if (pf === 'xhs') {
      st.cookieXhs = ck;
    } else if (pf === 'kuaishou') {
      st.cookieKuaishou = ck;
    } else if (pf === 'xigua') {
      st.cookieXigua = ck;
    } else if (pf === 'bilibili') {
      st.cookieBilibili = ck;
    } else {
      return;
    }
    AppStore.save();
    try {
      webview.WebCookieManager.saveCookieAsync();
    } catch (e) {
    }
  }

  /** 解析前把已保存的登录 Cookie 灌回内置浏览器，保证登录态跨启动保持 */
  private restoreCookies(skipPf: string = ''): void {
    const st = AppStore.settings;
    const pfs: string[] = ['douyin', 'weibo', 'xhs', 'kuaishou', 'xigua', 'bilibili'];
    for (const pf of pfs) {
      if (pf === skipPf) {
        continue;
      }
      let ck: string = '';
      if (pf === 'douyin') {
        ck = st.cookieDouyin;
      } else if (pf === 'weibo') {
        ck = st.cookieWeibo;
      } else if (pf === 'xhs') {
        ck = st.cookieXhs;
      } else if (pf === 'kuaishou') {
        ck = st.cookieKuaishou;
      } else if (pf === 'xigua') {
        ck = st.cookieXigua;
      } else if (pf === 'bilibili') {
        ck = st.cookieBilibili;
      }
      if (ck === undefined || ck === null || ck.length < 8) {
        continue;
      }
      const doms: string[] = ParseView.cookieDomains(pf);
      for (const d of doms) {
        try {
          webview.WebCookieManager.configCookieSync(d, ck);
        } catch (e) {
        }
      }
    }
  }

  /** 页面抓取成功后：若浏览器里已有登录 Cookie，顺手落盘 */
  private saveLoginCookie(pf: string): boolean {
    const ck: string = this.fetchCookies(pf);
    if (ck.length < 8) {
      return false;
    }
    if (!ParseView.hasLoginCookie(pf, ck)) {
      return false;
    }
    this.storePlatformCookie(pf, ck);
    return true;
  }

  private endLogin(ok: boolean): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.loginPoll !== -1) {
      clearTimeout(this.loginPoll);
      this.loginPoll = -1;
    }
    const cb: ((ok: boolean) => void) | null = this.loginResolve;
    this.loginResolve = null;
    this.loginMode = false;
    this.loginPf = '';
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(ok);
    }
  }

  private loginTick(): void {
    if (!this.loginMode || this.loginPf.length === 0) {
      return;
    }
    this.loginPoll = setTimeout(() => {
      if (!this.loginMode) {
        return;
      }
      if (this.saveLoginCookie(this.loginPf)) {
        this.endLogin(true);
        return;
      }
      this.loginTick();
    }, 2500);
  }

  private startLogin(pf: string): Promise<boolean> {
    return new Promise<boolean>((resolve: (ok: boolean) => void) => {
      const u: string = ParseView.loginUrl(pf);
      if (u.length === 0) {
        resolve(false);
        return;
      }
      // 进入登录页前清空内置浏览器 Cookie（其他平台已保存的随后灌回），
      // 避免 WebView 里残留的匿名/过期 Cookie 被误判为已登录而跳过登录页
      try {
        webview.WebCookieManager.clearAllCookiesSync();
      } catch (e) {
      }
      this.restoreCookies(pf);
      this.loginMode = true;
      this.loginPf = pf;
      this.loginResolve = resolve;
      this.webCtrl = new webview.WebviewController();
      this.webUrl = u;
      this.webTip = '请在页面中登录平台账号，登录成功后会自动保存登录态并继续解析…';
      this.webOn = true;
      this.webTimer = setTimeout(() => {
        this.endLogin(false);
      }, 300000);
      this.loginTick();
    });
  }

  private async doWebLogin(): Promise<void> {
    const pf: string = Parser.detect(TextKit.firstUrl(this.input));
    if (pf !== 'weibo' && pf !== 'kuaishou' && pf !== 'xhs' && pf !== 'xigua' && pf !== 'douyin') {
      return;
    }
    const ok: boolean = await this.startLogin(pf);
    if (ok) {
      promptAction.showToast({ message: '登录成功，登录态已保存，正在重新解析…' });
      await this.doParse();
    } else {
      promptAction.showToast({ message: '未完成登录，可重试' });
    }
  }

  private confirmLoginDone(): void {
    const pf: string = this.loginPf;
    if (pf.length === 0) {
      this.endLogin(false);
      return;
    }
    if (this.saveLoginCookie(pf)) {
      this.endLogin(true);
      return;
    }
    const ck: string = this.fetchCookies(pf);
    if (ck.length > 20) {
      this.storePlatformCookie(pf, ck);
      this.endLogin(true);
      return;
    }
    promptAction.showToast({ message: '还没检测到登录状态，请先在页面完成登录' });
  }

  /* ---------------- 浏览器内核兜底 ---------------- */

  private finishWeb(raw: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    const cb: ((v: string) => void) | null = this.webResolve;
    this.webResolve = null;
    this.webOn = false;
    this.webCtrl = null;
    if (cb !== null) {
      cb(raw);
    }
  }

  private grabWeb(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.webOn) {
      return;
    }
    const round: number = this.grabRound;
    let p: Promise<string>;
    try {
      p = c.runJavaScript(EXTRACT_JS);
    } catch (e) {
      this.finishWeb('');
      return;
    }
    p.then((res: string) => {
      let txt: string = res !== null && res !== undefined ? res : '';
      // runJavaScript 会把字符串结果再 JSON 包一层，先解掉
      if (txt.length > 2 && txt.charAt(0) === '"') {
        try {
          txt = JSON.parse(txt) as string;
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'WEB unwrap fail');
        }
      }
      hilog.info(0x0000, 'shiyi', 'WEB js round=%{public}d len=%{public}d %{public}s',
        round, txt.length, txt.length > 240 ? txt.substring(0, 240) : txt);
      let got: boolean = false;
      try {
        const obj: GrabRes = JSON.parse(txt.length > 0 ? txt : '{}') as GrabRes;
        got = ParseView.pickLinks(obj).length > 0 ||
          (obj.imgs !== undefined && obj.imgs !== null && obj.imgs.length > 0);
      } catch (e) {
        got = false;
      }
      if (!got && round < 5 && this.webOn) {
        this.grabRound = round + 1;
        setTimeout(() => {
          this.grabWeb();
        }, 3000);
        return;
      }
      // 全轮没抓到：多半是首次访问被拦到验证页，重载一次（此时已有 ttwid 等 Cookie）再抓
      if (!got && this.webOn && !this.reloaded) {
        this.reloaded = true;
        this.grabRound = 0;
        hilog.info(0x0000, 'shiyi', 'WEB reload once');
        const wc: webview.WebviewController | null = this.webCtrl;
        if (wc !== null) {
          try {
            wc.loadUrl(this.webUrl);
            return;
          } catch (e) {
          }
        }
      }
      this.finishWeb(txt);
    }).catch(() => {
      this.finishWeb('');
    });
  }

  private runWeb(url: string): Promise<string> {
    return new Promise<string>((resolve: (v: string) => void) => {
      this.webCtrl = new webview.WebviewController();
      this.grabRound = 0;
      this.awemeId = '';
      this.reloaded = false;
      this.webResolve = resolve;
      this.webUrl = url;
      this.webTip = '正在用内置浏览器加载页面，稍候…';
      this.webOn = true;
      this.webTimer = setTimeout(() => {
        this.finishWeb('');
      }, 32000);
    });
  }

  private static desktopUa(): string {
    return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 ' +
      '(KHTML, like Gecko) Chrome/126.0 Safari/537.36';
  }

  /** 长视频平台 只对 Safari 发 h264 的 mp4（Chrome UA 只给 av01，原生合流端吃不了） */
  private static safariUa(): string {
    return 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 ' +
      '(KHTML, like Gecko) Version/17.0 Safari/605.1.15';
  }

  /* ---------------- 中长视频平台：视频页取 cid，再顶层导航 playurl（自动带登录态） ---------------- */
  private static readonly BILI_QNS: number[] = [120, 116, 112, 80, 74, 64, 32];

  private runBili(link: string, auto: boolean = false): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        this.biliMode = true;
        this.biliAuto = auto;
        this.biliDone = resolve;
        this.biliStep = 0;
        this.biliQi = 0;
        this.biliMeta = {};
        this.biliWaitN = 0;
        this.biliCk = 0;
        this.webTip = '正在打开视频页…';
        this.webCtrl = new webview.WebviewController();
        this.webUrl = link;
        this.webTip = '正在打开视频页，需要 4K 请先在页面右上角登录平台账号…';
        this.webOn = true;
        this.webTimer = setTimeout(() => {
          this.endBili('');
        }, auto ? 45000 : 480000);
      } catch (e) {
        this.biliMode = false;
        this.webOn = false;
        this.biliDone = null;
        resolve('');
      }
    });
  }

  private endBili(txt: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.biliPoll !== -1) {
      clearTimeout(this.biliPoll);
      this.biliPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.biliDone;
    this.biliDone = null;
    this.biliMode = false;
    this.biliAuto = false;
    this.biliStep = 0;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(txt);
    }
  }

  private biliApiUrl(qn: number): string {
    const m: BiliMeta = this.biliMeta;
    const bvid: string = m.bvid !== undefined && m.bvid !== null ? m.bvid : '';
    const cid: string = m.cid !== undefined && m.cid !== null ? m.cid : '';
    const aid: string = m.aid !== undefined && m.aid !== null ? m.aid : '';
    const key: string = aid.length > 2 && aid !== '0' ? ('avid=' + aid) : ('bvid=' + bvid);
    return 'https://api.bilibili.com/x/player/playurl?' + key + '&cid=' + cid +
      '&qn=' + qn + '&fnval=4048&fnver=0&fourk=1';
  }

  private static plainJs(res: string): string {
    let t: string = res !== null && res !== undefined ? res : '';
    if (t.length > 2 && t.charAt(0) === '"') {
      try {
        t = JSON.parse(t) as string;
      } catch (e) {
      }
    }
    return t;
  }

  /** 第 1 步：视频页里读 cid 与标题 */
  private biliMetaStep(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.biliMode) {
      return;
    }
    c.runJavaScript(BILI_META_JS).then((res: string) => {
      const txt: string = ParseView.plainJs(res);
      let m: BiliMeta = {};
      try {
        m = JSON.parse(txt) as BiliMeta;
      } catch (e) {
        m = {};
      }
      const bvid: string = m.bvid !== undefined && m.bvid !== null ? m.bvid : '';
      if (bvid.length < 12) {
        this.endBili('meta-fail:' + (txt.length > 120 ? txt.substring(0, 120) : txt));
        return;
      }
      this.biliMeta = m;
      const lg: boolean = this.biliLogged();
      if (lg) {
        this.biliSaveCookie();
      }
      if (!lg && this.biliCk === 0) {
        this.biliCk = 1;
        const ck: string = AppStore.settings.cookieBilibili;
        if (ck !== undefined && ck !== null && ck.indexOf('SESSDATA=') >= 0) {
          try {
            webview.WebCookieManager.configCookieSync('https://www.bilibili.com', ck);
            this.webTip = '正在恢复上次的登录态…';
            c.loadUrl(this.webUrl);
            return;
          } catch (e) {
            hilog.info(0x0000, 'shiyi', 'BILI cookie restore fail');
          }
        }
      }
      if (!lg && this.biliWaitN === 0) {
        if (this.biliAuto) {
          this.biliGoView();
          return;
        }
        this.biliWaitN = 1;
        this.webTip = '点右上角圆形头像图标登录平台账号（要 4K 需会员），登录后点「继续」';
        this.biliWaitTick();
        return;
      }
      this.biliGoView();
    }).catch((e: Error) => {
      this.endBili('meta-js-fail');
    });
  }

  /** 是否已登录：直接读 WebView 的 cookie（SESSDATA 是 HttpOnly，页面脚本读不到，这里不受限） */
  private biliLogged(): boolean {
    try {
      const ck: string = webview.WebCookieManager.fetchCookieSync('https://www.bilibili.com', false);
      const i: number = ck.indexOf('SESSDATA=');
      if (i < 0) {
        return false;
      }
      let v: string = ck.substring(i + 9);
      const j: number = v.indexOf(';');
      if (j >= 0) {
        v = v.substring(0, j);
      }
      return v.length > 8 && v.indexOf('deleted') < 0;
    } catch (e) {
      return false;
    }
  }

  /** 登录成功后把 中长视频平台 cookie 落到本地设置，下次直接恢复，不用再扫码 */
  private biliSaveCookie(): void {
    try {
      const ck: string = webview.WebCookieManager
        .fetchCookieSync('https://www.bilibili.com', false);
      if (ck.length > 0 && ck.indexOf('SESSDATA=') >= 0 && ck !== AppStore.settings.cookieBilibili) {
        AppStore.settings.cookieBilibili = ck;
        AppStore.save();
        webview.WebCookieManager.saveCookieAsync();
        hilog.info(0x0000, 'shiyi', 'BILI cookie saved %{public}d', ck.length);
      }
    } catch (e) {
      hilog.info(0x0000, 'shiyi', 'BILI save cookie fail');
    }
  }

  private biliGoView(): void {
    const m: BiliMeta = this.biliMeta;
    const bvid: string = m.bvid !== undefined && m.bvid !== null ? m.bvid : '';
    this.biliQi = 0;
    this.biliStep = 1;
    this.webTip = '正在获取作品信息…';
    this.biliNavView(bvid);
  }

  /** 等用户登录：每 3 秒重读一次，登录后自动继续；最多等 20 次 */
  private biliWaitTick(): void {
    if (!this.biliMode) {
      return;
    }
    if (this.biliWaitN > 200) {
      this.biliGoView();
      return;
    }
    this.biliWaitN++;
    // 登录可能较久：每次心跳都把总超时往后推
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
    }
    this.webTimer = setTimeout(() => {
      this.endBili('');
    }, 240000);
    this.biliPoll = setTimeout(() => {
      const c: webview.WebviewController | null = this.webCtrl;
      if (c === null || !this.biliMode) {
        return;
      }
      c.runJavaScript(BILI_META_JS).then((res: string) => {
        const txt: string = ParseView.plainJs(res);
        let m: BiliMeta = {};
        try {
          m = JSON.parse(txt) as BiliMeta;
        } catch (e) {
          m = {};
        }
        const lg: boolean = this.biliLogged();
        if (lg) {
          const cur: BiliMeta = this.biliMeta;
          m.t = m.t !== undefined && m.t !== null && m.t.length > 0 ? m.t : cur.t;
          this.biliMeta = m;
          this.webTip = '已登录，正在取作品信息…';
          this.biliGoView();
          return;
        }
        this.biliWaitTick();
      }).catch((e: Error) => {
        this.biliWaitTick();
      });
    }, 3000);
  }

  private biliNavView(bvid: string): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null) {
      this.endBili('');
      return;
    }
    try {
      c.loadUrl('https://api.bilibili.com/x/web-interface/view?bvid=' + bvid);
    } catch (e) {
      this.endBili('nav-view-fail');
    }
  }

  /** view 接口正文：拿 cid / aid / 标题 */
  private biliViewStep(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.biliMode) {
      return;
    }
    c.runJavaScript(BILI_BODY_JS).then((res: string) => {
      const txt: string = ParseView.plainJs(res);
      let vj: BiliView = {};
      try {
        vj = JSON.parse(txt) as BiliView;
      } catch (e) {
        this.endBili('view-not-json:' + (txt.length > 100 ? txt.substring(0, 100) : txt));
        return;
      }
      const code: number = vj.code !== undefined && vj.code !== null ? vj.code : -1;
      const d: BiliViewData = vj.data !== undefined && vj.data !== null ? vj.data : {};
      const pages: BiliPageData[] = d.pages !== undefined && d.pages !== null ? d.pages : [];
      let cid: number = d.cid !== undefined && d.cid !== null ? d.cid : 0;
      if (cid === 0 && pages.length > 0) {
        cid = pages[0].cid !== undefined && pages[0].cid !== null ? pages[0].cid : 0;
      }
      if (cid === 0) {
        // 兜底：直接从原始 JSON 文本里抓首个 cid / aid
        const cidS: string = TextKit.grab(txt, '\"cid\":(\\d+)');
        if (cidS.length > 3) {
          cid = Number(cidS);
        }
      }
      if (code !== 0 || cid === 0) {
        this.endBili('view-code' + code + ' cid=' + cid + ' ' + (txt.length > 900 ? txt.substring(0, 900) : txt));
        return;
      }
      const m: BiliMeta = this.biliMeta;
      m.cid = String(cid);
      if (d.aid !== undefined && d.aid !== null) {
        m.aid = String(d.aid);
      }
      if (d.title !== undefined && d.title !== null && d.title.length > 0) {
        m.t = d.title;
      }
      if (d.duration !== undefined && d.duration !== null && d.duration > 0) {
        m.dur = d.duration;
      }
      if (d.owner !== undefined && d.owner !== null &&
        d.owner.name !== undefined && d.owner.name !== null && d.owner.name.length > 0) {
        m.a = d.owner.name;
      }
      if (d.pic !== undefined && d.pic !== null && d.pic.length > 0) {
        let cp: string = d.pic;
        if (cp.indexOf('http://') === 0) {
          cp = 'https://' + cp.substring(7);
        }
        m.c = cp;
      }
      // 合集（ugc_season）优先，否则多 P（pages > 1）也按合集列出来
      let cols: CollectionPart[] = [];
      let colTitle: string = '';
      const season: BiliSeason | undefined = d.ugc_season;
      if (season !== undefined && season !== null &&
        season.sections !== undefined && season.sections !== null) {
        for (const sec of season.sections) {
          const eps: BiliSeasonEpisode[] = sec.episodes !== undefined && sec.episodes !== null ? sec.episodes : [];
          for (const ep of eps) {
            const arc: BiliSeasonEpisodeArc = ep.arc !== undefined && ep.arc !== null ? ep.arc : {};
            const epage: BiliPageData = ep.page !== undefined && ep.page !== null ? ep.page : {};
            const eb: string = ep.bvid !== undefined && ep.bvid !== null && ep.bvid.length > 0 ? ep.bvid :
              (arc.bvid !== undefined && arc.bvid !== null ? arc.bvid : '');
            let ecn: number = ep.cid !== undefined && ep.cid !== null ? ep.cid : 0;
            if (ecn === 0) {
              ecn = epage.cid !== undefined && epage.cid !== null ? epage.cid : 0;
            }
            if (ecn === 0 && arc.cid !== undefined && arc.cid !== null) {
              ecn = arc.cid;
            }
            let ean: number = ep.aid !== undefined && ep.aid !== null ? ep.aid : 0;
            if (ean === 0 && arc.aid !== undefined && arc.aid !== null) {
              ean = arc.aid;
            }
            const et: string = ep.title !== undefined && ep.title !== null && ep.title.length > 0 ? ep.title :
              (arc.title !== undefined && arc.title !== null ? arc.title : '');
            let edur: number = 0;
            if (arc.duration !== undefined && arc.duration !== null && arc.duration > 0) {
              edur = arc.duration;
            } else if (ep.duration !== undefined && ep.duration !== null && ep.duration > 0) {
              edur = ep.duration;
            } else if (epage.duration !== undefined && epage.duration !== null && epage.duration > 0) {
              edur = epage.duration;
            }
            let ecov: string = ep.cover !== undefined && ep.cover !== null ? ep.cover : '';
            if (ecov.length === 0 && arc.pic !== undefined && arc.pic !== null) {
              ecov = arc.pic;
            }
            if (ecn > 0 && (eb.length > 0 || ean > 0)) {
              const cp = new CollectionPart();
              cp.title = et;
              cp.bvid = eb;
              cp.cid = String(ecn);
              cp.aid = String(ean);
              cp.durationSec = edur;
              cp.cover = ecov;
              cols.push(cp);
            }
          }
        }
        if (season.title !== undefined && season.title !== null) {
          colTitle = season.title;
        }
      }
      if (cols.length <= 1 && pages.length > 1) {
        cols = [];
        colTitle = '多P视频';
        const bv0: string = m.bvid !== undefined && m.bvid !== null ? m.bvid :
          (d.bvid !== undefined && d.bvid !== null ? d.bvid : '');
        const aid0: string = m.aid !== undefined && m.aid !== null ? m.aid : '';
        const cov0: string = d.pic !== undefined && d.pic !== null ? d.pic : '';
        for (let pi = 0; pi < pages.length; pi++) {
          const pgx: BiliPageData = pages[pi];
          const pcid: number = pgx.cid !== undefined && pgx.cid !== null ? pgx.cid : 0;
          if (pcid === 0) {
            continue;
          }
          const cp = new CollectionPart();
          const pno: number = pgx.page !== undefined && pgx.page !== null && pgx.page > 0 ? pgx.page : (pi + 1);
          const pt: string = pgx.part !== undefined && pgx.part !== null ? pgx.part : '';
          cp.bvid = bv0;
          cp.aid = aid0;
          cp.cid = String(pcid);
          cp.page = pno;
          cp.title = pt.length > 0 ? pt : ('第 ' + pno + ' P');
          cp.durationSec = pgx.duration !== undefined && pgx.duration !== null ? pgx.duration : 0;
          cp.cover = cov0;
          cols.push(cp);
        }
      }
      m.colTitle = colTitle;
      m.col = cols;
      this.biliMeta = m;
      this.biliQi = 0;
      this.biliStep = 2;
      this.webTip = '作品信息已拿到，正在获取播放地址…';
      this.biliNav(ParseView.BILI_QNS[this.biliQi]);
    }).catch((e: Error) => {
      this.endBili('view-js-fail');
    });
  }

  private biliNav(qn: number): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null) {
      this.endBili('');
      return;
    }
    try {
      c.loadUrl(this.biliApiUrl(qn));
    } catch (e) {
      this.endBili('nav-fail-qn' + qn);
    }
  }

  /** 第 2 步：playurl 页面正文即 JSON */
  private biliBodyStep(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.biliMode) {
      return;
    }
    c.runJavaScript(BILI_BODY_JS).then((res: string) => {
      const txt: string = ParseView.plainJs(res);
      let pj: BiliPlay = {};
      try {
        pj = JSON.parse(txt) as BiliPlay;
      } catch (e) {
        // 不是 JSON：页面可能是错误页，直接失败
        this.endBili('body-not-json:' + (txt.length > 100 ? txt.substring(0, 100) : txt));
        return;
      }
      const code: number = pj.code !== undefined && pj.code !== null ? pj.code : -1;
      const d: BiliPlayData = pj.data !== undefined && pj.data !== null ? pj.data : {};
      const hasV: boolean = d.dash !== undefined && d.dash.video !== undefined
        && d.dash.video.length > 0;
      const hasD: boolean = d.durl !== undefined && d.durl.length > 0;
      if (code === 0 && (hasV || hasD)) {
        this.endBili(txt);
        return;
      }
      // 降一档再试
      this.biliQi++;
      if (this.biliQi < ParseView.BILI_QNS.length) {
        this.webTip = '当前账号拿不到这一档，正在降档尝试…';
        this.biliNav(ParseView.BILI_QNS[this.biliQi]);
        return;
      }
      this.endBili('code' + code + ':qns-all-fail');
    }).catch((e: Error) => {
      this.endBili('body-js-fail');
    });
  }

  /** 把 B 站解析的原始错误码转成用户看得懂的提示 */
  private static biliHint(raw: string): string {
    if (raw.length === 0) {
      return 'B站页面加载超时，请检查网络后重试';
    }
    if (raw.indexOf('"code":-101') >= 0 || raw.indexOf('"code": -101') >= 0
      || raw.indexOf('"code":-400') >= 0) {
      return 'B站登录状态已失效或未登录，请在 B 站登录入口重新登录后重试';
    }
    if (raw.indexOf('"code":-404') >= 0) {
      return 'B站视频不存在或已被删除';
    }
    if (raw.indexOf('qns-all-fail') >= 0 || raw.indexOf('code') === 0) {
      return '这个视频暂时拿不到可用画质，可能需要登录或会员，请稍后重试';
    }
    if (raw.indexOf('body-not-json') >= 0) {
      return '没有读到播放信息（页面可能被风控拦截），请稍后重试';
    }
    if (raw.indexOf('body-js-fail') >= 0 || raw.indexOf('nav-fail') >= 0) {
      return '读取B站播放信息失败，请重试';
    }
    return 'B站解析失败，请确认链接是公开视频后重试';
  }

  private static buildFromBili(raw: string, meta: BiliMeta): MediaItem | null {
    if (raw.length < 8) {
      return null;
    }
    let pj: BiliPlay = {};
    try {
      pj = JSON.parse(raw) as BiliPlay;
    } catch (e) {
      return null;
    }
    const code: number = pj.code !== undefined && pj.code !== null ? pj.code : -1;
    if (code !== 0) {
      return null;
    }
    return ParseView.buildFromPlayData(pj.data !== undefined && pj.data !== null ? pj.data : {}, meta);
  }

  private static buildFromPlayData(d: BiliPlayData, meta: BiliMeta): MediaItem | null {
    const dash: BiliDash = d.dash !== undefined && d.dash !== null ? d.dash : {};
    const vs: BiliVStream[] = dash.video !== undefined && dash.video !== null ? dash.video : [];
    const as: BiliAStream[] = dash.audio !== undefined && dash.audio !== null ? dash.audio : [];
    const durl: BiliDurl[] = d.durl !== undefined && d.durl !== null ? d.durl : [];
    if (vs.length === 0 && durl.length === 0) {
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'bilibili';
    item.platformName = '中长视频';
    item.referer = 'https://www.bilibili.com/';
    const tt: string = meta.t !== undefined && meta.t !== null ? meta.t : '';
    item.title = tt.length > 0 ? tt : (meta.bvid !== undefined && meta.bvid !== null ? meta.bvid : '中长视频平台视频');
    item.durationSec = meta.dur !== undefined && meta.dur !== null ? meta.dur : 0;
    item.author = meta.a !== undefined && meta.a !== null ? meta.a : '';
    item.cover = meta.c !== undefined && meta.c !== null ? meta.c : '';

    const usable: BiliVStream[] = vs.filter((v: BiliVStream): boolean => {
      /* codecid=13 是 AV1，原生合流端不支持，优先保留 AVC/HEVC/VP9 档 */
      return v.codecid === undefined || v.codecid === null || v.codecid !== 13;
    });
    if (usable.length > 0) {
      const got: BiliVStream[] = usable.slice(0);
      got.sort((a1: BiliVStream, b1: BiliVStream): number => {
        const ha: number = ParseView.vH(a1);
        const hb: number = ParseView.vH(b1);
        if (hb !== ha) {
          return hb - ha;
        }
        return ParseView.vBw(b1) - ParseView.vBw(a1);
      });
      const seen: Set<string> = new Set<string>();
      for (const v of got) {
        const w: number = ParseView.vW(v);
        const h: number = ParseView.vH(v);
        const bw: number = ParseView.vBw(v);
        const u: string = ParseView.vUrl(v);
        const key: string = w + 'x' + h;
        if (u.length < 10 || seen.has(key)) {
          continue;
        }
        seen.add(key);
        const mv = new MediaVariant();
        mv.url = u;
        let lb: string = ParseView.gearName(w > 0 && h > 0 ? Math.min(w, h) : h);
        if (w > 0 && h > 0) {
          lb = lb + ' · ' + w + '×' + h;
        }
        if (bw > 0) {
          lb = lb + ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
        }
        const cid: number = v.codecid !== undefined && v.codecid !== null ? v.codecid : 0;
        if (cid === 12) {
          lb = lb + ' · HEVC';
        } else if (cid === 7) {
          lb = lb + ' · H.264';
        }
        mv.label = lb + ' · 音画分离';
        item.variants.push(mv);
      }
      if (item.variants.length > 0) {
        item.videoUrl = item.variants[0].url;
      }
      let bestAudio: string = '';
      let bestBw: number = 0;
      for (const a of as) {
        const bw2: number = ParseView.vBw(a);
        const u2: string = ParseView.vUrl(a);
        if (u2.length > 10 && bw2 > bestBw) {
          bestBw = bw2;
          bestAudio = u2;
        }
      }
      if (bestAudio.length > 10) {
        item.audioUrl = bestAudio;
      }
    } else if (durl.length > 0) {
      const mv3 = new MediaVariant();
      const du: string = durl[0].url !== undefined && durl[0].url !== null ? durl[0].url
        : (durl[0].u !== undefined && durl[0].u !== null ? durl[0].u : '');
      mv3.url = du;
      if (mv3.url.length < 10) {
        return null;
      }
      const sz: number = durl[0].size !== undefined && durl[0].size !== null ? durl[0].size : 0;
      mv3.label = '单流含音轨' + (sz > 0 ? (' · ' + (Math.round(sz / 1048576 * 10) / 10) + 'MB') : '');
      item.variants.push(mv3);
      item.videoUrl = mv3.url;
    }
    if (item.variants.length === 0) {
      return null;
    }
    item.noWatermark = true;
    const cols: CollectionPart[] | undefined = meta.col;
    if (cols !== undefined && cols !== null && cols.length > 1) {
      item.collection = cols;
      item.collectionTitle = meta.colTitle !== undefined && meta.colTitle !== null ? meta.colTitle : '合集';
    }
    return item;
  }

  private static vW(v: BiliVStream): number {
    if (v.width !== undefined && v.width !== null) {
      return v.width;
    }
    return v.w !== undefined && v.w !== null ? v.w : 0;
  }

  private static vH(v: BiliVStream): number {
    if (v.height !== undefined && v.height !== null) {
      return v.height;
    }
    return v.h !== undefined && v.h !== null ? v.h : 0;
  }

  private static vBw(v: BiliVStream | BiliAStream): number {
    const a: BiliVStream = v as BiliVStream;
    if (a.bandwidth !== undefined && a.bandwidth !== null) {
      return a.bandwidth;
    }
    return a.bw !== undefined && a.bw !== null ? a.bw : 0;
  }

  private static vUrl(v: BiliVStream | BiliAStream): string {
    const a: BiliVStream = v as BiliVStream;
    if (a.baseUrl !== undefined && a.baseUrl !== null && a.baseUrl.length > 0) {
      return a.baseUrl;
    }
    if (a.base_url !== undefined && a.base_url !== null && a.base_url.length > 0) {
      return a.base_url;
    }
    return a.u !== undefined && a.u !== null ? a.u : '';
  }

  /** 只按短边算档位名，不含尺寸 */
  private static gearName(short: number): string {
    if (short >= 2000) {
      return '4K 2160P';
    }
    if (short >= 1400) {
      return '2K 1440P';
    }
    if (short >= 1000) {
      return '1080P';
    }
    if (short >= 700) {
      return '720P';
    }
    if (short >= 520) {
      return '540P';
    }
    if (short >= 460) {
      return '480P';
    }
    if (short >= 340) {
      return '360P';
    }
    if (short >= 250) {
      return '270P';
    }
    if (short >= 220) {
      return '240P';
    }
    if (short >= 130) {
      return '144P';
    }
    return short > 0 ? (short + 'P') : '原画';
  }

  /** 打开 长视频平台 登录页，拿受信任会话（HLS 直链只对登录态开放） */
  private startYtLogin(): void {
    if (this.ytMode) {
      return;
    }
    this.ytMode = true;
    this.ytLogin = true;
    this.ytDone = null;
    this.ytDesktop = true;
    this.ytTry = 0;
    this.ytInner = false;
    this.ytRaw = '';
    this.webCtrl = new webview.WebviewController();
    this.webUrl = 'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F';
    this.webTip = '在页面里登录 Google 账号，登录完成后点右上「完成」';
    this.webOn = true;
    this.webTimer = setTimeout(() => {
      this.ytLogin = false;
      this.endYoutube('');
    }, 600000);
  }

  private openYtPage(link: string): void {
    if (!this.ytMode) {
      return;
    }
    this.webCtrl = new webview.WebviewController();
    this.webUrl = link;
    this.webTip = '正在打开视频页…';
    this.webOn = true;
  }

  /* ---------------- 长视频平台：页面变量 ytInitialPlayerResponse，DASH 音画分离 ---------------- */
  private runYoutube(link: string): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        this.ytMode = true;
        this.ytDone = resolve;
        this.ytTry = 0;
        this.ytInner = false;
        this.ytRaw = '';
        this.ytDesktop = true;
        this.webTip = '正在获取播放信息…';
        this.webOn = false;
        this.webTimer = setTimeout(() => {
          this.endYoutube('');
        }, 120000);
        YtNative.resolve(link, () => !this.ytMode).then((raw: string) => {
          if (!this.ytMode) {
            return;
          }
          if (raw.length > 20) {
            this.endYoutube(raw);
            return;
          }
          this.openYtPage(link);
        }).catch(() => {
          if (this.ytMode) {
            this.openYtPage(link);
          }
        });
      } catch (e) {
        const err = e as Error;
        hilog.error(0x0000, 'shiyi', 'YT init fail %{public}s', err.message);
        this.ytMode = false;
        this.webOn = false;
        this.ytDone = null;
        resolve('');
      }
    });
  }

  /** 带 长视频平台 登录 Cookie 试直链：看 403 是否与登录态有关 */
  private ytCookieProbe(t: string): void {
    let r: YtRes = {};
    try {
      r = JSON.parse(t) as YtRes;
    } catch (e) {
      return;
    }
    const vs: YtStream[] = r.v !== undefined && r.v !== null ? r.v : [];
    const n: number = vs.length < 4 ? vs.length : 4;
    for (let i = 0; i < n; i++) {
      const one: YtStream = vs[i];
      const u: string = one.u !== undefined && one.u !== null ? one.u : '';
      if (u.length < 20) {
        continue;
      }
      const q: string = one.q !== undefined && one.q !== null ? one.q : '';
      const m: string = one.m !== undefined && one.m !== null ? one.m : '';
      const pu: string = u + '&pot=' + this.ytPot;
      Http.diag(pu, UA_PC, 'https://www.youtube.com/', '').then((a: string) => {
        hilog.info(0x0000, 'shiyi', 'YT probe %{public}d %{public}s potlen=%{public}d %{public}s',
          i, q, this.ytPot.length, a.substring(0, 40));
      });
    }
  }

  private endYoutube(txt: string): void {
    this.ytDesktop = false;
    this.ytLogin = false;
    this.ytReloaded = false;
    this.ytCookieTried = false;
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.ytPoll !== -1) {
      clearTimeout(this.ytPoll);
      this.ytPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.ytDone;
    this.ytDone = null;
    this.ytMode = false;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(txt);
    }
  }

  private doYoutube(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.ytMode) {
      return;
    }
    c.runJavaScript(YT_JS).then((res: string) => {
      if (!this.ytMode) {
        return;
      }
      const txt: string = ParseView.plainJs(res);
      let r: YtRes = {};
      let ok: boolean = false;
      if (txt.length > 8 && txt !== 'null' && txt.indexOf('ERR:') !== 0) {
        try {
          r = JSON.parse(txt) as YtRes;
          ok = true;
        } catch (e) {
          ok = false;
        }
      }
      if (ok) {
        const st: string = r.st !== undefined && r.st !== null ? r.st : '';
        const vs: YtStream[] = r.v !== undefined && r.v !== null ? r.v : [];
        const mx: YtStream[] = r.mx !== undefined && r.mx !== null ? r.mx : [];
        if (st === 'OK') {
          // 页面自带的 response 编码档位差（桌面端只给 av01）：再向 InnerTube 要一次 h264 多档
          if (!this.ytInner) {
            this.ytInner = true;
            this.ytRaw = txt;
            this.webTip = '正在获取画质清单…';
            this.ytInnerStep();
            return;
          }
          this.endYoutube(txt);
          return;
        }
        // 需要登录 / 人机验证：留在页面上，等用户自己点完再回读
        if ((st === 'LOGIN_REQUIRED' || st === 'ERROR') && this.ytTry < 20) {
          this.ytTry++;
          this.webTip = '平台要求验证身份，正在等待页面完成验证…';
          this.ytPoll = setTimeout(() => {
            this.doYoutube();
          }, 2000);
          return;
        }
        if (st !== '') {
          this.endYoutube(txt);
          return;
        }
      }
      if (!this.ytMode) {
        return;
      }
      this.ytTry++;
      if (this.ytTry < 40) {
        this.ytPoll = setTimeout(() => {
          this.doYoutube();
        }, 1500);
        return;
      }
      this.endYoutube(txt);
    }).catch((e: Error) => {
      if (!this.ytMode) {
        return;
      }
      this.ytTry++;
      if (this.ytTry < 40) {
        this.ytPoll = setTimeout(() => {
          this.doYoutube();
        }, 1500);
        return;
      }
      this.endYoutube('');
    });
  }

  /** 用 InnerTube 的客户端接口再取一次：页面 response 只给 av01，这里能拿到 h264 的 mp4 */
  private ytInnerStep(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.ytMode) {
      return;
    }
    c.runJavaScript('window.__ytp = "";').catch((e: Error) => {
    });
    c.runJavaScript(YT_INNER_JS).catch((e: Error) => {
      hilog.warn(0x0000, 'shiyi', 'YT inner start fail');
    });
    let n: number = 0;
    const poll = ((): void => {
      this.ytPoll = setTimeout(() => {
        const ctl: webview.WebviewController | null = this.webCtrl;
        if (ctl === null || !this.ytMode) {
          return;
        }
        ctl.runJavaScript('(window.__ytp || "")').then((res: string) => {
          if (!this.ytMode) {
            return;
          }
          const t: string = ParseView.plainJs(res);
          if (t.length > 10 && t.indexOf('ERR:') !== 0 && t !== 'NOKEY' && t !== 'NOPLAY') {
            let r2: YtRes = {};
            try {
              r2 = JSON.parse(t) as YtRes;
            } catch (e) {
              r2 = {};
            }
            const vs2: YtStream[] = r2.v !== undefined && r2.v !== null ? r2.v : [];
            const dbg: string = r2.dbg !== undefined && r2.dbg !== null ? r2.dbg : '';
            hilog.info(0x0000, 'shiyi', 'YT inner gears=%{public}d %{public}s',
              vs2.length, dbg.length > 600 ? dbg.substring(0, 600) : dbg);
            const hls1: string = r2.hls !== undefined && r2.hls !== null ? r2.hls : '';
            if (hls1.length > 20) {
              hilog.info(0x0000, 'shiyi', 'YT hls ok len=%{public}d', hls1.length);
              this.endYoutube(t);
              return;
            }
            if (vs2.length > 0) {
              const rawOk: boolean = ParseView.rawHasPot(this.ytRaw);
              hilog.info(0x0000, 'shiyi', 'YT prefer raw=%{public}s', rawOk ? 'yes' : 'no');
              this.ytPotProbe(rawOk ? this.ytRaw : t);
              return;
            }
            const st2: string = r2.st !== undefined && r2.st !== null ? r2.st : '';
            hilog.warn(0x0000, 'shiyi', 'YT inner empty st=%{public}s %{public}s', st2, dbg);
            this.endYoutube(this.ytRaw);
            return;
          } else if (t === 'NOKEY') {
            hilog.warn(0x0000, 'shiyi', 'YT inner NOKEY');
            this.endYoutube(this.ytRaw);
            return;
          }
          n++;
          if (n < 20) {
            poll();
            return;
          }
          this.endYoutube(this.ytRaw);
        }).catch((e: Error) => {
          n++;
          if (n < 20) {
            poll();
          } else {
            this.endYoutube(this.ytRaw);
          }
        });
      }, 1500);
    });
    poll();
  }

  /** 触发页面播放，抓页面自己的 googlevideo 请求与 pot，再看 att/get 能否给出 BotGuard challenge */
  private ytPotProbe(fallback: string): void {
    const c0: webview.WebviewController | null = this.webCtrl;
    if (c0 === null) {
      this.endYoutube(fallback);
      return;
    }
    c0.runJavaScript('(function(){try{var v=document.querySelector("video");' +
      'if(!v){window.__ytdiag="novideo";return 0}' +
      'v.muted=true;var p=v.play();if(p&&p.catch){p.catch(function(e){window.__ytplayerr=String(e)})}' +
      'window.__ytdiag="v"+(v.readyState||0)+" d"+(Math.round(v.duration||0));' +
      'return 1}catch(e){window.__ytdiag="err:"+e;return 0}})()').catch((e: Error) => {
    });
    setTimeout(() => {
      const c1: webview.WebviewController | null = this.webCtrl;
      if (c1 === null || !this.ytMode) {
        this.endYoutube(fallback);
        return;
      }
      c1.runJavaScript('(function(){var o=[];try{var rs=performance.getEntriesByType("resource");' +
        'for(var i=0;i<rs.length;i++){var n=rs[i].name||"";' +
        'if(n.indexOf("videoplayback")>=0){o.push(n)}}}catch(e){}' +
        'window.__ytres=o.join("|");return o.length})()').then((res: string) => {
        hilog.info(0x0000, 'shiyi', 'YT potres n=%{public}s', ParseView.plainJs(res).substring(0, 8));
        const c2: webview.WebviewController | null = this.webCtrl;
        if (c2 !== null) {
          c2.runJavaScript('(window.__ytres||"").split("|")[0]').then((d: string) => {
            const u1: string = ParseView.plainJs(d);
            if (u1.length > 40) {
              hilog.info(0x0000, 'shiyi', 'YT pageurl pot=%{public}s',
                u1.indexOf('pot=') >= 0 ? 'yes' : 'no');
            }
          }).catch((e: Error) => {
          });
        }
      }).catch((e: Error) => {
      });
      this.ytPotBuild(fallback);
    }, 5000);
  }

  /** 注入 BotGuard 库并跑 POT 脚本，轮询结果 */
  private ytPotBuild(fallback: string): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.ytMode) {
      this.endYoutube(fallback);
      return;
    }
    const bg: string = this.loadBgJs();
    if (bg.length < 1000) {
      hilog.warn(0x0000, 'shiyi', 'YT pot nobgjs');
      this.endYoutube(fallback);
      return;
    }
    c.runJavaScript('(function(){if(!window.BgUtils){' + bg + '}return 1})()').then((r1: string) => {
      const c1: webview.WebviewController | null = this.webCtrl;
      if (c1 === null || !this.ytMode) {
        this.endYoutube(fallback);
        return;
      }
      c1.runJavaScript(YT_POT_JS).then((r2: string) => {
        let n: number = 0;
        const poll = (): void => {
          setTimeout(() => {
            const c2: webview.WebviewController | null = this.webCtrl;
            if (c2 === null || !this.ytMode) {
              this.endYoutube(fallback);
              return;
            }
            c2.runJavaScript('(window.__pot||"")+"|"+(window.__potStatus||"")').then((r3: string) => {
              const t: string = ParseView.plainJs(r3);
              const parts: string[] = t.split('|');
              const pot: string = parts.length > 0 ? parts[0] : '';
              const st: string = parts.length > 1 ? parts[1] : '';
              if (pot.length > 10) {
                hilog.info(0x0000, 'shiyi', 'YT pot ok len=%{public}d', pot.length);
                this.ytPot = pot;
                this.ytPotReparse(fallback);
                return;
              }
              n++;
              if (n < 10 && st !== '' && st.indexOf('err') !== 0) {
                hilog.info(0x0000, 'shiyi', 'YT pot step %{public}s', st.substring(0, 40));
                poll();
                return;
              }
              hilog.warn(0x0000, 'shiyi', 'YT pot fail st=%{public}s', st.substring(0, 80));
              this.endYoutube(fallback);
            }).catch((e: Error) => {
              this.endYoutube(fallback);
            });
          }, 1500);
        };
        poll();
      }).catch((e: Error) => {
        this.endYoutube(fallback);
      });
    }).catch((e: Error) => {
      this.endYoutube(fallback);
    });
  }

  /** 带上 pot 重跑 player，取带 pot= 的直链 */
  private ytPotReparse(fallback: string): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.ytMode) {
      this.endYoutube(fallback);
      return;
    }
    c.runJavaScript('window.__ytp = "";').catch((e: Error) => {
    });
    c.runJavaScript(YT_INNER_JS).then((r: string) => {
      let n: number = 0;
      const poll = (): void => {
        setTimeout(() => {
          const c2: webview.WebviewController | null = this.webCtrl;
          if (c2 === null || !this.ytMode) {
            this.endYoutube(fallback);
            return;
          }
          c2.runJavaScript('(window.__ytp || "")').then((res: string) => {
            const t: string = ParseView.plainJs(res);
            if (t.length > 10 && t.indexOf('ERR:') !== 0 && t !== 'NOKEY' && t !== 'NOPLAY') {
              let r2: YtRes = {};
              try {
                r2 = JSON.parse(t) as YtRes;
              } catch (e) {
                r2 = {};
              }
              const vs: YtStream[] = r2.v !== undefined && r2.v !== null ? r2.v : [];
              const ok: boolean = ParseView.rawHasPot(t);
              hilog.info(0x0000, 'shiyi', 'YT potreparse gears=%{public}d pot=%{public}s',
                vs.length, ok ? 'yes' : 'no');
              if (vs.length > 0) {
                if (!this.ytCookieTried) {
                  this.ytCookieTried = true;
                  this.ytCookieProbe(t);
                }
                this.endYoutube(ok ? t : fallback);
                return;
              }
            }
            n++;
            if (n < 20) {
              poll();
              return;
            }
            this.endYoutube(fallback);
          }).catch((e: Error) => {
            n++;
            if (n < 20) {
              poll();
            } else {
              this.endYoutube(fallback);
            }
          });
        }, 1500);
      };
      poll();
    }).catch((e: Error) => {
      this.endYoutube(fallback);
    });
  }

  /** 探测 att/get（BotGuard challenge），为后续生成 pot 做准备 */
  private ytAttProbe(after: () => void): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null) {
      after();
      return;
    }
    c.runJavaScript('(function(){window.__att="";(async function(){try{'
      + 'var k=window.ytcfg&&ytcfg.get("INNERTUBE_API_KEY");'
      + 'var cx=window.ytcfg&&ytcfg.get("INNERTUBE_CONTEXT");'
      + 'var r=await fetch("/youtubei/v1/att/get?key="+k+"&prettyPrint=false",'
      + '{method:"POST",headers:{"Content-Type":"application/json"},'
      + 'body:JSON.stringify({context:cx,engagementType:"ENGAGEMENT_TYPE_UNBOUND"})});'
      + 'var ab=await r.arrayBuffer();var u8=new Uint8Array(ab);var str="";'
      + 'for(var i=0;i<u8.length;i++){str+=String.fromCharCode(u8[i])}'
      + 'var j=JSON.parse(str);var bg=j.bgChallenge||{};'
      + 'window.__att=JSON.stringify({bk:Object.keys(bg),pl:String(bg.program||"").length,'
      + 'g:bg.globalName||"",ty:bg.type||"",iu:String(bg.interpreterUrl||"").length,'
      + 'ph:String(bg.program||"").substring(0,60)});'
      + '}catch(e){window.__att="ERR:"+e}})();return 1})()').catch((e: Error) => {
    });
    setTimeout(() => {
      const c2: webview.WebviewController | null = this.webCtrl;
      if (c2 === null) {
        after();
        return;
      }
      c2.runJavaScript('(window.__att||"-")').then((d: string) => {
        hilog.info(0x0000, 'shiyi', 'YT att %{public}s', ParseView.plainJs(d).substring(0, 240));
        after();
      }).catch((e: Error) => {
        after();
      });
    }, 3000);
  }

  private static ytHint(raw: string): string {
    if (raw.length < 8 || raw === 'null') {
      return 'YouTube 未返回播放数据：请确认当前网络能直接访问 YouTube，并确认视频公开可播放后重试';
    }
    if (raw.indexOf('ERR:') === 0) {
      return '页面读取失败：' + raw.substring(0, 60);
    }
    let r: YtRes = {};
    try {
      r = JSON.parse(raw) as YtRes;
    } catch (e) {
      return '数据解析失败';
    }
    const st: string = r.st !== undefined && r.st !== null ? r.st : '';
    if (st === 'LOGIN_REQUIRED') {
      return '这条视频要求登录（会员/年龄限制/人机验证），请在弹出页面里登录后重试';
    }
    if (st === 'UNPLAYABLE') {
      return '这条视频不可在线播放（私享、地区或版权限制）';
    }
    if (st === 'ERROR') {
      return '平台拒绝播放请求（多半是"确认你不是机器人"），在页面里完成验证后重试';
    }
    if (st === 'OK') {
      return '这条只有 VP9/AV1 编码，暂不支持音画合流';
    }
    return '解析失败：' + st;
  }

  /** 页面通道给的直链是否带 pot（带 pot 才不会被 googlevideo 403） */
  private static rawHasPot(raw: string): boolean {
    if (raw.length < 10) {
      return false;
    }
    try {
      const r: YtRes = JSON.parse(raw) as YtRes;
      const vs: YtStream[] = r.v !== undefined && r.v !== null ? r.v : [];
      const as2: YtStream[] = r.aud !== undefined && r.aud !== null ? r.aud : [];
      let pot0: number = 0;
      for (let q = 0; q < vs.length; q++) {
        const u0: string = vs[q].u !== undefined && vs[q].u !== null ? vs[q].u as string : '';
        if (u0.indexOf('pot=') >= 0) {
          pot0++;
        }
      }
      hilog.info(0x0000, 'shiyi', 'YT rawcheck v=%{public}d aud=%{public}d pot=%{public}d st=%{public}s',
        vs.length, as2.length, pot0, r.st !== undefined && r.st !== null ? r.st as string : '');
      if (vs.length < 3) {
        return false;
      }
      for (let i = 0; i < vs.length; i++) {
        const u: string = vs[i].u !== undefined && vs[i].u !== null ? vs[i].u as string : '';
        if (u.indexOf('pot=') >= 0) {
          return true;
        }
      }
      return false;
    } catch (e) {
      return false;
    }
  }

  private static withPot(u: string, pot: string): string {
    if (u.length < 10 || pot.length < 20) {
      return u;
    }
    if (u.indexOf('pot=') >= 0) {
      return u;
    }
    return u + '&pot=' + pot;
  }

  private static buildFromYoutube(raw: string, pot: string): MediaItem | null {
    if (raw.length < 8 || raw === 'null' || raw.indexOf('ERR:') === 0) {
      return null;
    }
    let r: YtRes = {};
    try {
      r = JSON.parse(raw) as YtRes;
    } catch (e) {
      return null;
    }
    const st: string = r.st !== undefined && r.st !== null ? r.st : '';
    if (st !== 'OK') {
      return null;
    }
    const hlsU: string = r.hls !== undefined && r.hls !== null ? r.hls : '';
    const vs: YtStream[] = r.v !== undefined && r.v !== null ? r.v : [];
    const as: YtStream[] = r.aud !== undefined && r.aud !== null ? r.aud : [];
    const mx: YtStream[] = r.mx !== undefined && r.mx !== null ? r.mx : [];
    // Adaptive 多档清单优先：只有拿不到 adaptive 流时才退回单条 HLS 自动档
    if (hlsU.length > 20 && vs.length === 0 && as.length === 0 && mx.length === 0) {
      const hi: MediaItem = new MediaItem();
      hi.platform = 'youtube';
      hi.platformName = '长视频平台';
      hi.referer = 'https://www.youtube.com/';
      const ht: string = r.t !== undefined && r.t !== null ? r.t : '视频';
      hi.title = ht.length > 40 ? ht.substring(0, 40) : ht;
      hi.author = r.by !== undefined && r.by !== null ? r.by : '';
      hi.cover = r.th !== undefined && r.th !== null ? r.th : '';
      hi.durationSec = r.dur !== undefined && r.dur !== null ? r.dur : 0;
      hi.noWatermark = true;
      hi.audioUrl = '';
      hi.videoUrl = hlsU;
      const vv: YtVar[] = r.hlsv !== undefined && r.hlsv !== null ? r.hlsv : [];
      if (vv.length > 0) {
        // 同分辨率优先 h264（合流后兼容性最好），再按高度从高到低
        const sorted: YtVar[] = vv.slice(0);
        sorted.sort((a1: YtVar, b1: YtVar): number => {
          const ca: string = a1.c !== undefined && a1.c !== null ? a1.c : '';
          const cb: string = b1.c !== undefined && b1.c !== null ? b1.c : '';
          const xa: boolean = ca.indexOf('avc1') >= 0;
          const xb: boolean = cb.indexOf('avc1') >= 0;
          // h264 排前面：系统播放器/相册对 vp9-in-mp4 不一定支持
          if (xa !== xb) {
            return xa ? -1 : 1;
          }
          const ha: number = a1.h !== undefined && a1.h !== null ? a1.h : 0;
          const hb: number = b1.h !== undefined && b1.h !== null ? b1.h : 0;
          if (hb !== ha) {
            return hb - ha;
          }
          const ba: number = a1.bw !== undefined && a1.bw !== null ? a1.bw : 0;
          const bb: number = b1.bw !== undefined && b1.bw !== null ? b1.bw : 0;
          return bb - ba;
        });
        const seenH: Set<number> = new Set<number>();
        let vp9Drop: number = 0;
        for (const g of sorted) {
          const h: number = g.h !== undefined && g.h !== null ? g.h : 0;
          const w: number = g.w !== undefined && g.w !== null ? g.w : 0;
          if (h <= 0 || seenH.has(h)) {
            continue;
          }
          seenH.add(h);
          const u: string = g.u !== undefined && g.u !== null ? g.u : '';
          const a: string = g.a !== undefined && g.a !== null ? g.a : '';
          const ck: string = g.c !== undefined && g.c !== null ? g.c : '';
          if (u.length < 20) {
            continue;
          }
          // VP9 档（2K/4K 只有这个）走原生自封装 MP4，不再被系统封装器挡掉
          if (ck.length > 0 && ck.indexOf('avc1') < 0) {
            vp9Drop += 1;
          }
          const mv = new MediaVariant();
          mv.url = a.length > 20 ? (u + '#' + a) : u;
          let lb: string = ParseView.gearName(w > 0 && h > 0 ? Math.min(w, h) : h);
          lb = lb + ' · ' + w + '×' + h;
          const bw: number = g.bw !== undefined && g.bw !== null ? g.bw : 0;
          if (bw > 0) {
            lb = lb + ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
          }
          const cc: string = g.c !== undefined && g.c !== null ? g.c : '';
          if (cc.indexOf('avc1') < 0 && cc.length > 0) {
            lb = lb + ' · VP9';
          }
          mv.label = lb;
          hi.variants.push(mv);
        }
        if (hi.variants.length > 0) {
          hi.videoUrl = hi.variants[0].url;
          hi.rawHint = vp9Drop > 0 ? '2K/4K 档为 VP9 编码，输出为 VP9-MP4（部分旧播放器不认）' : '';
          return hi;
        }
      }
      const hv = new MediaVariant();
      hv.url = hlsU;
      hv.label = 'HLS · 音画合一 · 自动 1080P';
      hi.variants.push(hv);
      return hi;
    }
    // 原生合流端只吃 h264/hevc + aac：把 vp9/av01 全滤掉
    const keep: YtStream[] = [];
    for (const v of vs) {
      const m: string = v.m !== undefined && v.m !== null ? v.m : '';
      if (m.indexOf('video/mp4') < 0) {
        continue;
      }
      keep.push(v);
    }
    const keepMx: YtStream[] = [];
    for (const g of mx) {
      const m2: string = g.m !== undefined && g.m !== null ? g.m : '';
      if (m2.indexOf('video/mp4') < 0) {
        continue;
      }
      keepMx.push(g);
    }
    let bestAudio: string = '';
    let bestBw: number = 0;
    for (const a of as) {
      const am: string = a.m !== undefined && a.m !== null ? a.m : '';
      if (am.indexOf('audio/mp4') < 0) {
        continue;
      }
      const u: string = a.u !== undefined && a.u !== null ? a.u : '';
      const bw: number = a.b !== undefined && a.b !== null ? a.b : 0;
      if (u.length > 10 && bw > bestBw) {
        bestBw = bw;
        bestAudio = u;
      }
    }
    if (keep.length === 0 && keepMx.length === 0) {
      if (hlsU.length > 20) {
        const hf: MediaItem = new MediaItem();
        hf.platform = 'youtube';
        hf.platformName = '长视频平台';
        hf.referer = 'https://www.youtube.com/';
        const hft: string = r.t !== undefined && r.t !== null ? r.t : '视频';
        hf.title = hft.length > 40 ? hft.substring(0, 40) : hft;
        hf.author = r.by !== undefined && r.by !== null ? r.by : '';
        hf.cover = r.th !== undefined && r.th !== null ? r.th : '';
        hf.durationSec = r.dur !== undefined && r.dur !== null ? r.dur : 0;
        hf.noWatermark = true;
        const hfv = new MediaVariant();
        hfv.url = hlsU;
        hfv.label = 'HLS · 音画合一 · 自动 1080P';
        hf.variants.push(hfv);
        hf.videoUrl = hlsU;
        return hf;
      }
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'youtube';
    item.platformName = '长视频';
    item.referer = 'https://www.youtube.com/';
    const tt: string = r.t !== undefined && r.t !== null ? r.t : '视频';
    item.title = tt.length > 40 ? tt.substring(0, 40) : tt;
    item.author = r.by !== undefined && r.by !== null ? r.by : '';
    item.cover = r.th !== undefined && r.th !== null ? r.th : '';
    item.durationSec = r.dur !== undefined && r.dur !== null ? r.dur : 0;
    item.noWatermark = true;

    if (keep.length > 0 && bestAudio.length > 10) {
      const sorted: YtStream[] = keep.slice(0);
      sorted.sort((a1: YtStream, b1: YtStream): number => {
        const ha: number = a1.h !== undefined && a1.h !== null ? a1.h : 0;
        const hb: number = b1.h !== undefined && b1.h !== null ? b1.h : 0;
        if (hb !== ha) {
          return hb - ha;
        }
        const ma: string = a1.m !== undefined && a1.m !== null ? a1.m : '';
        const mb: string = b1.m !== undefined && b1.m !== null ? b1.m : '';
        if (ma.indexOf('avc1') >= 0 && mb.indexOf('avc1') < 0) {
          return -1;
        }
        if (mb.indexOf('avc1') >= 0 && ma.indexOf('avc1') < 0) {
          return 1;
        }
        const ba: number = a1.b !== undefined && a1.b !== null ? a1.b : 0;
        const bb: number = b1.b !== undefined && b1.b !== null ? b1.b : 0;
        return bb - ba;
      });
      const seen: Set<number> = new Set<number>();
      for (const v of sorted) {
        const h: number = v.h !== undefined && v.h !== null ? v.h : 0;
        const w: number = v.w !== undefined && v.w !== null ? v.w : 0;
        const bw: number = v.b !== undefined && v.b !== null ? v.b : 0;
        const u2: string = v.u !== undefined && v.u !== null ? v.u : '';
        if (u2.length < 10 || seen.has(h)) {
          continue;
        }
        seen.add(h);
        const mv = new MediaVariant();
        mv.url = ParseView.withPot(u2, pot);
        let lb: string = ParseView.gearName(w > 0 && h > 0 ? Math.min(w, h) : h);
        if (w > 0 && h > 0) {
          lb = lb + ' · ' + w + '×' + h;
        }
        if (bw > 0) {
          lb = lb + ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
        }
        const cm: string = v.m !== undefined && v.m !== null ? v.m : '';
        if (cm.indexOf('av01') >= 0) {
          lb = lb + ' · AV1';
        }
        mv.label = lb + ' · 音画分离';
        item.variants.push(mv);
      }
      item.audioUrl = ParseView.withPot(bestAudio, pot);
      if (item.variants.length > 0) {
        item.videoUrl = item.variants[0].url;
      }
    } else if (keepMx.length > 0) {
      // 没有可用独立音频：退回音画合一的单流（一般 ≤720P）
      const mSorted: YtStream[] = keepMx.slice(0);
      mSorted.sort((a1: YtStream, b1: YtStream): number => {
        const ha: number = a1.h !== undefined && a1.h !== null ? a1.h : 0;
        const hb: number = b1.h !== undefined && b1.h !== null ? b1.h : 0;
        if (hb !== ha) {
          return hb - ha;
        }
        const ba: number = a1.b !== undefined && a1.b !== null ? a1.b : 0;
        const bb: number = b1.b !== undefined && b1.b !== null ? b1.b : 0;
        return bb - ba;
      });
      const mv2 = new MediaVariant();
      mv2.url = ParseView.withPot(mSorted[0].u !== undefined && mSorted[0].u !== null ? mSorted[0].u : '', pot);
      if (mv2.url.length < 10) {
        return null;
      }
      const h2: number = mSorted[0].h !== undefined && mSorted[0].h !== null ? mSorted[0].h : 0;
      mv2.label = ParseView.gearName(h2) + ' · 单流含音轨';
      item.variants.push(mv2);
      item.videoUrl = mv2.url;
    }
    if (item.variants.length === 0 && hlsU.length > 20) {
      const hfv2 = new MediaVariant();
      hfv2.url = hlsU;
      hfv2.label = 'HLS · 音画合一 · 自动 1080P';
      item.variants.push(hfv2);
      item.videoUrl = hlsU;
    }
    return item.variants.length > 0 ? item : null;
  }

  /* ---------------- 图文平台：走笔记页自己的 __INITIAL_STATE__ ---------------- */
  private runXhs(link: string): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        this.xhsMode = true;
        this.xhsDone = resolve;
        this.webCtrl = new webview.WebviewController();
        this.webUrl = link;
        this.webTip = '正在读取图文平台笔记页…';
        this.webOn = true;
        this.webTimer = setTimeout(() => {
          this.endXhs('');
        }, 30000);
      } catch (e) {
        hilog.error(0x0000, 'shiyi', 'XHS init fail');
        this.xhsMode = false;
        this.webOn = false;
        this.xhsDone = null;
        resolve('');
      }
    });
  }

  private endXhs(txt: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.xhsPoll !== -1) {
      clearTimeout(this.xhsPoll);
      this.xhsPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.xhsDone;
    this.xhsDone = null;
    this.xhsMode = false;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(txt);
    }
  }

  private doXhs(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.xhsMode) {
      return;
    }
    this.xhsN = 0;
    const poll = ((): void => {
      this.xhsPoll = setTimeout(() => {
        const ctl: webview.WebviewController | null = this.webCtrl;
        if (ctl === null || !this.xhsMode) {
          return;
        }
        ctl.runJavaScript(XHS_POLL_JS).then((res: string) => {
          let txt: string = res !== null && res !== undefined ? res : '';
          if (txt.length > 2 && txt.charAt(0) === '"') {
            try {
              txt = JSON.parse(txt) as string;
            } catch (e) {
            }
          }
          if (txt.length > 4 && txt !== 'null') {
            hilog.info(0x0000, 'shiyi', 'XHS hit len=%{public}d', txt.length);
            this.endXhs(txt);
          } else if (this.xhsMode && this.xhsN < 8) {
            this.xhsN++;
            poll();
          } else {
            hilog.info(0x0000, 'shiyi', 'XHS empty');
            this.endXhs('');
          }
        }).catch((e: Error) => {
          hilog.error(0x0000, 'shiyi', 'XHS poll fail');
          this.endXhs('');
        });
      }, 1200);
    });
    c.runJavaScript(XHS_JS).catch((e: Error) => {
      hilog.error(0x0000, 'shiyi', 'XHS start fail');
    });
    poll();
  }

  private static buildFromXhs(raw: string, url: string): MediaItem | null {
    if (raw.length < 6) {
      return null;
    }
    let r: XhsRes = {};
    try {
      r = JSON.parse(raw) as XhsRes;
    } catch (e) {
      return null;
    }
    const v: string = r.v !== undefined && r.v !== null ? r.v : '';
    const imgs: string[] = r.imgs !== undefined && r.imgs !== null ? r.imgs : [];
    if (v.length < 10 && imgs.length === 0) {
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'xhs';
    item.platformName = '图文平台';
    item.referer = 'https://www.xiaohongshu.com/';
    let t: string = r.t !== undefined && r.t !== null ? r.t : '';
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    item.author = r.a !== undefined && r.a !== null ? r.a : '';
    item.cover = r.c !== undefined && r.c !== null ? r.c : '';
    if (v.length > 10) {
      item.videoUrl = v;
      item.noWatermark = true;
      const mv: MediaVariant = new MediaVariant();
      mv.label = '原画 · 无水印';
      mv.url = v;
      item.variants.push(mv);
    }
    item.images = imgs.length > 12 ? imgs.slice(0, 12) : imgs;
    return item;
  }

  /* ---------------- 社交平台（微博）专用通道 ---------------- */

  private runWeibo(link: string): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        let target: string = link;
        const bid: string = Parser.weiboBid(link);
        if (bid.length > 0) {
          target = 'https://m.weibo.cn/status/' + bid;
        }
        this.wbMode = true;
        this.wbDone = resolve;
        this.webCtrl = new webview.WebviewController();
        this.webUrl = target;
        this.webTip = '正在读取社交平台页面…';
        this.webOn = true;
        this.webTimer = setTimeout(() => {
          this.endWeibo('');
        }, 30000);
      } catch (e) {
        hilog.error(0x0000, 'shiyi', 'WB init fail');
        this.wbMode = false;
        this.webOn = false;
        this.wbDone = null;
        resolve('');
      }
    });
  }

  private endWeibo(txt: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.wbPoll !== -1) {
      clearTimeout(this.wbPoll);
      this.wbPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.wbDone;
    this.wbDone = null;
    this.wbMode = false;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(txt);
    }
  }

  private doWeibo(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.wbMode) {
      return;
    }
    this.wbN = 0;
    const poll = ((): void => {
      this.wbPoll = setTimeout(() => {
        const ctl: webview.WebviewController | null = this.webCtrl;
        if (ctl === null || !this.wbMode) {
          return;
        }
        ctl.runJavaScript(WB_POLL_JS).then((res: string) => {
          let txt: string = res !== null && res !== undefined ? res : '';
          if (txt.length > 2 && txt.charAt(0) === '"') {
            try {
              txt = JSON.parse(txt) as string;
            } catch (e) {
            }
          }
          if (txt.length > 4 && txt !== 'null' && txt !== '""') {
            hilog.info(0x0000, 'shiyi', 'WB hit len=%{public}d', txt.length);
            this.endWeibo(txt);
          } else if (this.wbMode && this.wbN < 8) {
            this.wbN++;
            poll();
          } else {
            hilog.info(0x0000, 'shiyi', 'WB empty');
            this.endWeibo('');
          }
        }).catch((e: Error) => {
          hilog.error(0x0000, 'shiyi', 'WB poll fail');
          this.endWeibo('');
        });
      }, 1200);
    });
    c.runJavaScript(WEIBO_JS).catch((e: Error) => {
      hilog.error(0x0000, 'shiyi', 'WB start fail');
    });
    poll();
  }

  /** 画质名 → 排序权重：数字档位按数值，hd 视作 800，其余 0 */
  private static wbQRank(q: string | undefined): number {
    const s: string = q !== undefined && q !== null ? q : '';
    if (s === 'hd') {
      return 800;
    }
    const n: number = Number(s);
    return Number.isNaN(n) ? 0 : n;
  }

  private static wbLabel(q: string, w: number, h: number): string {
    const shortSide: number = w > 0 && h > 0 ? Math.min(w, h) : 0;
    if (q.indexOf('1080') >= 0 || shortSide >= 1080) {
      return '高清 1080P';
    }
    if (q.indexOf('720') >= 0 || shortSide >= 720) {
      return '高清 720P';
    }
    if (q.indexOf('_sd') >= 0 || q.indexOf('标清') >= 0 || shortSide >= 480) {
      return '标清 480P';
    }
    if (q.indexOf('超清') >= 0) {
      return '超清';
    }
    if (q === 'hd' || q.indexOf('_hd') >= 0 || q.indexOf('高清') >= 0) {
      return '高清';
    }
    if (q.length > 0 && q.length <= 14) {
      return q;
    }
    return '视频直链';
  }

  /** 用微博 H5 详情接口补充更高画质（1080P）和准确档位名 */
  private static async applyWeiboH5(item: MediaItem, oid: string, cookie: string): Promise<void> {
    if (oid.length < 5) {
      return;
    }
    const mi: MediaItem | null = await Parser.parseWeiboH5(
      'https://h5.video.weibo.com/show/' + oid, cookie);
    if (mi === null) {
      hilog.warn(0x0000, 'shiyi', 'WB h5 fail');
      return;
    }
    if (item.durationSec === 0 && mi.durationSec > 0) {
      item.durationSec = mi.durationSec;
    }
    if (item.title.length === 0 && mi.title.length > 0) {
      item.title = mi.title;
    }
    if (item.author.length === 0 && mi.author.length > 0) {
      item.author = mi.author;
    }
    if (item.cover.length === 0 && mi.cover.length > 0) {
      item.cover = mi.cover;
    }
    if (mi.variants.length > 0 && mi.videoUrl.length > 0) {
      if (item.platform.length === 0) {
        item.platform = 'weibo';
        item.platformName = '社交';
      }
      item.variants = mi.variants;
      item.videoUrl = mi.videoUrl;
      item.noWatermark = false;
      item.referer = 'https://h5.video.weibo.com/';
    }
  }

  private static buildFromWeibo(raw: string): MediaItem | null {
    if (raw.length < 6) {
      return null;
    }
    let r: WbRes = {};
    try {
      r = JSON.parse(raw) as WbRes;
    } catch (e) {
      return null;
    }
    const vs: WbVar[] = r.v !== undefined && r.v !== null ? r.v : [];
    const imgs: string[] = r.imgs !== undefined && r.imgs !== null ? r.imgs : [];
    if (vs.length === 0 && imgs.length === 0) {
      return null;
    }    const item: MediaItem = new MediaItem();
    item.platform = 'weibo';
    item.platformName = '社交';
    item.referer = 'https://m.weibo.cn/';
    item.durationSec = r.d !== undefined && r.d !== null && r.d > 0 ? Math.round(r.d) : 0;
    let t: string = r.t !== undefined && r.t !== null ? r.t : '';
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    item.author = r.a !== undefined && r.a !== null ? r.a : '';
    item.cover = r.c !== undefined && r.c !== null ? r.c : '';
    // 按分辨率面积降序；没有分辨率时再按画质名排序
    vs.sort((a: WbVar, b: WbVar): number => {
      const aw: number = a.w !== undefined && a.w !== null ? a.w : 0;
      const ah: number = a.h !== undefined && a.h !== null ? a.h : 0;
      const bw: number = b.w !== undefined && b.w !== null ? b.w : 0;
      const bh: number = b.h !== undefined && b.h !== null ? b.h : 0;
      if (aw * ah > 0 && bw * bh > 0 && aw * ah !== bw * bh) {
        return bw * bh - aw * ah;
      }
      const qa: number = ParseView.wbQRank(a.q);
      const qb: number = ParseView.wbQRank(b.q);
      return qb - qa;
    });
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < vs.length; i++) {
      const uv: string | undefined = vs[i].u;
      const u: string = uv !== undefined && uv !== null ? uv : '';
      if (u.length < 10 || seen.has(u)) {
        continue;
      }
      seen.add(u);
      const qv: string | undefined = vs[i].q;
      const q: string = qv !== undefined && qv !== null ? qv : '';
      const wv0: number | undefined = vs[i].w;
      const hv0: number | undefined = vs[i].h;
      const wv: number = wv0 !== undefined && wv0 !== null ? wv0 : 0;
      const hv: number = hv0 !== undefined && hv0 !== null ? hv0 : 0;
      const mv: MediaVariant = new MediaVariant();
      mv.label = ParseView.wbLabel(q, wv, hv);
      if (wv > 0 && hv > 0) {
        mv.label = mv.label + ' · ' + wv + '×' + hv;
      }
      mv.url = u;
      item.variants.push(mv);
      if (item.videoUrl.length === 0) {
        item.videoUrl = u;
        // 微博视频号的水印是源站转码时直接烧进画面的，链接无法去除，不要误标「已去水印」
        item.noWatermark = false;
      }
    }
    item.images = imgs.length > 12 ? imgs.slice(0, 12) : imgs;
    if (item.cover.length === 0 && item.images.length > 0) {
      item.cover = item.images[0];
    }
    return item;
  }

  /* ---------------- 中视频平台（西瓜）专用通道 ---------------- */

  private runXigua(link: string): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        // PC 页有 VM 反爬挑战且水合数据不稳定，m 站 _SSR_DATA 匿名可读，统一转 m 站
        let target: string = link;
        const gid: string = TextKit.grab(link, '[0-9]{15,}');
        if (gid.length > 0 && link.indexOf('m.ixigua.com/video/') < 0) {
          target = 'https://m.ixigua.com/video/' + gid + '/';
        }
        this.xgMode = true;
        this.xgDone = resolve;
        this.webCtrl = new webview.WebviewController();
        this.webUrl = target;
        this.webTip = '正在读取中视频平台页面…';
        this.webOn = true;
        this.webTimer = setTimeout(() => {
          this.endXigua('');
        }, 30000);
      } catch (e) {
        hilog.error(0x0000, 'shiyi', 'XG init fail');
        this.xgMode = false;
        this.webOn = false;
        this.xgDone = null;
        resolve('');
      }
    });
  }

  private endXigua(txt: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.xgPoll !== -1) {
      clearTimeout(this.xgPoll);
      this.xgPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.xgDone;
    this.xgDone = null;
    this.xgMode = false;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    if (cb !== null) {
      cb(txt);
    }
  }

  private doXigua(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.xgMode) {
      return;
    }
    if (this.xgPoll !== -1) {
      return;
    }
    this.xgN = 0;
    const poll = ((): void => {
      this.xgPoll = setTimeout(() => {
        const ctl: webview.WebviewController | null = this.webCtrl;
        if (ctl === null || !this.xgMode) {
          return;
        }
        // 每轮都重跑提取脚本：<video> src / 媒体请求可能在页面加载后才出现
        ctl.runJavaScript(XG_JS).then(() => {
          return ctl.runJavaScript(XG_POLL_JS);
        }).then((res: string) => {
          let txt: string = res !== null && res !== undefined ? res : '';
          if (txt.length > 2 && txt.charAt(0) === '"') {
            try {
              txt = JSON.parse(txt) as string;
            } catch (e) {
            }
          }
          if (txt.length > 4 && txt !== 'null' && txt !== '""') {
            hilog.info(0x0000, 'shiyi', 'XG hit len=%{public}d', txt.length);
            this.endXigua(txt);
          } else if (this.xgMode && this.xgN < 8) {
            this.xgN++;
            poll();
          } else {
            hilog.info(0x0000, 'shiyi', 'XG empty');
            this.endXigua('');
          }
        }).catch((e: Error) => {
          hilog.error(0x0000, 'shiyi', 'XG poll fail');
          this.endXigua('');
        });
      }, 1500);
    });
    poll();
  }

  private static buildFromXigua(raw: string): MediaItem | null {
    if (raw.length < 6) {
      return null;
    }
    let r: XgRes = {};
    try {
      r = JSON.parse(raw) as XgRes;
    } catch (e) {
      return null;
    }
    const vs: WbVar[] = r.v !== undefined && r.v !== null ? r.v : [];
    if (vs.length === 0) {
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'xigua';
    item.platformName = '中视频';
    item.referer = 'https://www.ixigua.com/';
    let t: string = r.t !== undefined && r.t !== null ? r.t : '';
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    item.author = r.a !== undefined && r.a !== null ? r.a : '';
    item.cover = r.c !== undefined && r.c !== null ? r.c : '';
    const seen: Set<string> = new Set<string>();
    for (let i = 0; i < vs.length; i++) {
      const uv: string | undefined = vs[i].u;
      const u: string = uv !== undefined && uv !== null ? uv : '';
      if (u.length < 10 || seen.has(u)) {
        continue;
      }
      seen.add(u);
      const qv: string | undefined = vs[i].q;
      const q: string = qv !== undefined && qv !== null ? qv : '';
      const mv: MediaVariant = new MediaVariant();
      mv.label = q.length > 0 ? q + ' · 西瓜视频' : '视频直链';
      mv.url = u;
      item.variants.push(mv);
      if (item.videoUrl.length === 0) {
        item.videoUrl = u;
        item.noWatermark = true;
      }
    }
    return item;
  }

  /** 只读诊断：加载 PC 作品页，检查 acrawler/UIFID/detail/bit_rate，结果打日志 */
  private runDiag(id: string): Promise<string> {
    return new Promise<string>((resolve: (s: string) => void) => {
      try {
        this.diagMode = true;
        this.diagDone = resolve;
        this.webCtrl = new webview.WebviewController();
        this.webUrl = 'https://www.douyin.com/';
        this.webTip = '正在读取全档画质…';
        this.webOn = true;
        this.webTimer = setTimeout(() => {
          this.endDiag('');
        }, 32000);
      } catch (e) {
        const err = e as Error;
        hilog.error(0x0000, 'shiyi', 'DIAG init fail %{public}s', err.message);
        this.diagMode = false;
        this.webOn = false;
        this.diagDone = null;
        resolve('');
      }
    });
  }

  private endDiag(txt: string): void {
    if (this.webTimer !== -1) {
      clearTimeout(this.webTimer);
      this.webTimer = -1;
    }
    if (this.diagPoll !== -1) {
      clearTimeout(this.diagPoll);
      this.diagPoll = -1;
    }
    const cb: ((s: string) => void) | null = this.diagDone;
    this.diagDone = null;
    this.diagMode = false;
    this.webCtrl = null;
    this.webUrl = '';
    this.webOn = false;
    setTimeout(() => {
      this.webOn = false;
    }, 400);
    if (cb !== null) {
      cb(txt);
    }
  }

  private doDiag(): void {
    const c: webview.WebviewController | null = this.webCtrl;
    if (c === null || !this.diagMode) {
      return;
    }
    const js: string = DIAG_JS.replace('__ID__', this.awemeId);
    try {
      c.runJavaScript(js).catch((e: Error) => {
        hilog.error(0x0000, 'shiyi', 'DIAG start fail %{public}s', e.message);
      });
    } catch (e) {
      const er = e as Error;
      hilog.error(0x0000, 'shiyi', 'DIAG start sync fail %{public}s', er.message);
      this.endDiag('');
      return;
    }
    const poll = ((): void => {
      const rt: number = setTimeout(() => {
        const ctl: webview.WebviewController | null = this.webCtrl;
        if (ctl === null || !this.diagMode) {
          return;
        }
        let p: Promise<string>;
        try {
          p = ctl.runJavaScript(DIAG_POLL_JS);
        } catch (e) {
          this.endDiag('');
          return;
        }
        p.then((res: string) => {
          let txt: string = res !== undefined && res !== null ? res : '';
          if (txt.length > 2 && txt.charAt(0) === '"') {
            try {
              txt = JSON.parse(txt) as string;
            } catch (e) {
            }
          }
          txt = txt.replace(/\n/g, ' ');
          if (txt.length > 4 && txt !== 'null') {
            hilog.info(0x0000, 'shiyi', 'DIAG %{public}s',
              txt.length > 2200 ? txt.substring(0, 2200) : txt);
            this.endDiag(txt);
          } else if (this.diagMode && this.pollN < 12) {
            this.pollN++;
            poll();
          } else {
            hilog.info(0x0000, 'shiyi', 'DIAG empty after poll');
            this.endDiag('');
          }
        }).catch((e: Error) => {
          hilog.error(0x0000, 'shiyi', 'DIAG poll fail %{public}s', e.message);
          this.endDiag('');
        });
      }, 1200);
      this.diagPoll = rt;
    });
    this.pollN = 0;
    poll();
  }

  private static pickLinks(res: GrabRes): string[] {
    const list: string[] = res.u !== undefined && res.u !== null ? res.u : [];
    const uniq: string[] = [];
    for (let i = 0; i < list.length; i++) {
      let u: string = list[i];
      const cut: number = u.indexOf('.mp4');
      const cut2: number = u.indexOf('.m3u8');
      if (cut > 0) {
        u = u.substring(0, cut + 4);
      } else if (cut2 > 0) {
        u = u.substring(0, cut2 + 5);
      }
      // playwm 是带水印通道，换成 play 即无水印
      if (u.indexOf('/playwm/') >= 0) {
        u = u.split('/playwm/').join('/play/');
      }
      if (u.length < 30 || uniq.indexOf(u) >= 0) {
        continue;
      }
      uniq.push(u);
    }
    return uniq;
  }

  /** 从 play 直链里抠出 video_id */
  private static videoIdOf(u: string): string {
    const key: string = 'video_id=';
    const i: number = u.indexOf(key);
    if (i < 0) {
      return '';
    }
    const tail: string = u.substring(i + key.length);
    let id: string = '';
    for (let k = 0; k < tail.length; k++) {
      const ch: string = tail.charAt(k);
      if (ch === '&') {
        break;
      }
      id += ch;
    }
    return id;
  }

  /** 把 detail 里的 bit_rate 档位转成可选项：按码率从高到低，按分辨率给标签 */
  private static gearsToVariants(gears: GearItem[]): MediaVariant[] {
    const list: GearItem[] = [];
    const urls: string[] = [];
    for (let i = 0; i < gears.length; i++) {
      const g: GearItem = gears[i];
      let u: string = g.u !== undefined && g.u !== null ? g.u : '';
      u = u.split('\\u002F').join('/').split('\\/').join('/');
      if (u.length < 20 || urls.indexOf(u) >= 0) {
        continue;
      }
      urls.push(u);
      g.u = u;
      list.push(g);
    }
    list.sort((a: GearItem, b: GearItem) => {
      const ha: number = a.h !== undefined ? a.h : 0;
      const hb: number = b.h !== undefined ? b.h : 0;
      if (hb !== ha) {
        return hb - ha;
      }
      const ba: number = a.b !== undefined ? a.b : 0;
      const bb: number = b.b !== undefined ? b.b : 0;
      return bb - ba;
    });
    const out: MediaVariant[] = [];
    const seen: string[] = [];
    for (let i = 0; i < list.length; i++) {
      const g: GearItem = list[i];
      const h: number = g.h !== undefined ? g.h : 0;
      const w: number = g.w !== undefined ? g.w : 0;
      // 档位按短边算：竖屏作品 720×1280 应叫 720P，不是 1080P
      const short: number = w > 0 && h > 0 ? Math.min(w, h) : h;
      let name: string = '';
      if (short >= 2000) {
        name = '4K 2160P';
      } else if (short >= 1400) {
        name = '2K 1440P';
      } else if (short >= 1000) {
        name = '1080P';
      } else if (short >= 700) {
        name = '720P';
      } else if (short >= 520) {
        name = '540P';
      } else if (short >= 400) {
        name = '360P';
      } else {
        name = '240P';
      }
      const v: MediaVariant = new MediaVariant();
      v.label = name + ' · ' + w + '×' + h;
      v.url = g.u !== undefined ? g.u : '';
      if (v.url.length > 0 && seen.indexOf(name) < 0) {
        seen.push(name);
        out.push(v);
      }
    }
    return out;
  }

  /** 逐档试探 720P/1080P/2K/4K，用文件体积判断这档是否真实存在，结果按高→低排 */
  private static async probeGears(videoId: string): Promise<MediaVariant[]> {
    const ratios: string[] = ['540p', '720p', '1080p', '2k', '4k'];
    const labels: string[] = ['540P', '720P', '1080P', '2K', '4K'];
    const out: MediaVariant[] = [];
    const sizes: number[] = [];
    const tasks: Promise<number>[] = [];
    for (let i = 0; i < ratios.length; i++) {
      const u: string = 'https://www.iesdouyin.com/aweme/v1/play/?video_id=' + videoId +
        '&ratio=' + ratios[i] + '&line=0';
      tasks.push(Http.probeSize(u, UA_IOS, 'https://www.douyin.com/', ''));
    }
    // 并发探测各档体积，避免串行超时只拿到前几档
    const got: number[] = await Promise.all(tasks);
    for (let i = 0; i < ratios.length; i++) {
      const u: string = 'https://www.iesdouyin.com/aweme/v1/play/?video_id=' + videoId +
        '&ratio=' + ratios[i] + '&line=0';
      const sz: number = got[i];
      hilog.info(0x0000, 'shiyi', 'GEAR %{public}s size=%{public}d', ratios[i], sz);
      if (sz <= 0 || sizes.indexOf(sz) >= 0) {
        continue;
      }
      sizes.push(sz);
      const v: MediaVariant = new MediaVariant();
      v.label = labels[i] + ' · ' + Math.round(sz / 1048576) + 'MB';
      v.url = u;
      out.push(v);
    }
    out.reverse();
    return out;
  }

  /** 抖音原生/分享页通道只给一路默认播放地址（多为 720p），用 video_id 补齐真实存在的各档码率 */
  private static async ensureDouyinGears(item: MediaItem): Promise<void> {
    if (item.platform !== 'douyin' || item.variants.length > 1 || item.images.length > 0) {
      return;
    }
    let vid: string = ParseView.videoIdOf(item.videoUrl);
    if (vid.length < 10 && item.variants.length > 0) {
      vid = ParseView.videoIdOf(item.variants[0].url);
    }
    if (vid.length < 10) {
      return;
    }
    const gs: MediaVariant[] = await ParseView.probeGears(vid);
    if (gs.length === 0) {
      return;
    }
    item.videoUrl = gs[0].url;
    item.variants = [];
    for (let i = 0; i < gs.length; i++) {
      item.variants.push(gs[i]);
    }
    item.noWatermark = true;
    hilog.info(0x0000, 'shiyi', 'DY enrich gears=%{public}d top=%{public}s', gs.length, gs[0].label);
  }

  /** 用 detail 通道的完整码率表直接组装结果（标题/作者/封面/全档位都来自这里） */
  private static buildFromDetail(raw: string, url: string): MediaItem | null {
    if (raw.length < 6) {
      return null;
    }
    let dr: DetailRes = {};
    try {
      dr = JSON.parse(raw) as DetailRes;
    } catch (e) {
      return null;
    }
    const gs: MediaVariant[] = ParseView.gearsToVariants(dr.gears !== undefined && dr.gears !== null ? dr.gears : []);
    if (gs.length === 0) {
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'douyin';
    item.platformName = '短视频平台';
    let t: string = dr.t !== undefined && dr.t !== null ? dr.t : '';
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    item.author = dr.a !== undefined && dr.a !== null ? dr.a : '';
    item.cover = dr.cv !== undefined && dr.cv !== null ? dr.cv : '';
    item.videoUrl = gs[0].url;
    item.noWatermark = true;
    item.referer = 'https://www.douyin.com/';
    for (let i = 0; i < gs.length; i++) {
      item.variants.push(gs[i]);
    }
    return item;
  }

  private static async buildFromWeb(raw: string, url: string): Promise<MediaItem | null> {
    if (raw.length < 6) {
      return null;
    }
    let res: GrabRes;
    try {
      res = JSON.parse(raw) as GrabRes;
    } catch (e) {
      return null;
    }
    const links: string[] = ParseView.pickLinks(res);
    const rawImgs: string[] = res.imgs !== undefined && res.imgs !== null ? res.imgs : [];
    const imgs: string[] = [];
    const imgHosts: string[] = ['xhscdn', 'xiaohongshu', 'toutiaoimg', 'byteimg', 'pstatp', 'sinaimg',
      'twimg', 'tumblr', 'hdslb', 'bilibili', 'ytimg', 'cdninstagram', 'fbcdn'];
    const coverRaw: string = res.c !== undefined && res.c !== null ? res.c : '';
    for (let ii = 0; ii < rawImgs.length; ii++) {
      const iu: string = rawImgs[ii];
      if (iu.length <= 20 || imgs.indexOf(iu) >= 0) {
        continue;
      }
      let isContent: boolean = coverRaw.length > 10 && iu === coverRaw;
      for (let hk = 0; hk < imgHosts.length && !isContent; hk++) {
        if (iu.indexOf(imgHosts[hk]) >= 0) {
          isContent = true;
        }
      }
      if (isContent) {
        imgs.push(iu);
      }
    }
    hilog.info(0x0000, 'shiyi', 'WEB build raw=%{public}d links=%{public}d imgs=%{public}d',
      raw.length, links.length, imgs.length);
    if (links.length === 0 && imgs.length === 0) {
      return null;
    }
    const item: MediaItem = new MediaItem();
    item.platform = Parser.detect(url);
    item.platformName = Parser.platformName(item.platform);
    let title: string = res.t !== undefined && res.t !== null ? res.t : '';
    title = title.replace(' - 短视频平台', '').replace(' - 图文平台', '').replace(' - 短视频平台', '');
    if (title.length > 40) {
      title = title.substring(0, 40);
    }
    item.title = title;
    if (links.length === 0) {
      // 图文笔记兜底：浏览器渲染后的页面图片（小红书等）
      item.noWatermark = true;
      item.referer = item.platform === 'xhs' ? 'https://www.xiaohongshu.com/' : url;
      item.cover = res.c !== undefined && res.c !== null && res.c.length > 10 ? res.c : imgs[0];
      const pickImgs: string[] = imgs.length > 12 ? imgs.slice(0, 12) : imgs;
      for (let ii = 0; ii < pickImgs.length; ii++) {
        item.images.push(pickImgs[ii]);
      }
      return item;
    }
    if (item.platform === 'toutiao') {
      let cut: number = title.indexOf('：');
      if (cut < 0) {
        cut = title.indexOf(':');
      }
      if (cut >= 2 && cut <= 12) {
        const prefix: string = title.substring(0, cut).trim();
        if (prefix.length >= 2 && prefix.indexOf(' ') < 0 && prefix.indexOf('，') < 0) {
          item.author = prefix;
        }
      }
    }
    if (res.c !== undefined && res.c !== null && res.c.length > 10) {
      item.cover = res.c;
    }
    item.noWatermark = true;
    item.referer = 'https://www.douyin.com/';

    // 首选：页面 detail 接口里拿到的完整 bit_rate 码率表（含 2K / 4K）
    if (res.gears !== undefined && res.gears !== null && res.gears.length > 0) {
      const gs: MediaVariant[] = ParseView.gearsToVariants(res.gears);
      if (gs.length > 0) {
        item.videoUrl = gs[0].url;
        for (let i = 0; i < gs.length; i++) {
          item.variants.push(gs[i]);
        }
        hilog.info(0x0000, 'shiyi', 'GEARS detail=%{public}d top=%{public}s',
          gs.length, gs[0].label);
        return item;
      }
    }

    // 其次：短视频平台 play 直链：按 ratio 探档，取该作品真实存在的最高档
    if (links[0].indexOf('aweme/v1/play') >= 0) {
      const vid: string = ParseView.videoIdOf(links[0]);
      if (vid.length > 10) {
        const gears: MediaVariant[] = await ParseView.probeGears(vid);
        if (gears.length > 0) {
          item.videoUrl = gears[0].url;
          for (let i = 0; i < gears.length; i++) {
            item.variants.push(gears[i]);
          }
          return item;
        }
      }
    }

    item.videoUrl = links[0];
    // 全部链接按清晰度命名；同标签多条用「· 线路N」区分，不做数量截断
    const labCount: Record<string, number> = {};
    const max: number = links.length;
    for (let i = 0; i < max; i++) {
      const v: MediaVariant = new MediaVariant();
      const sc: number = Parser.qualityScore(links[i]);
      let lb: string = sc > 0 ? Parser.qualityLabel(links[i], sc) : '原始画质';
      if (links[i].indexOf('.m3u8') >= 0 && sc <= 0) {
        lb = 'HLS 流';
      }
      const prev: number = labCount[lb] !== undefined ? labCount[lb] : 0;
      labCount[lb] = prev + 1;
      v.label = prev === 0 ? lb : (lb + ' · 线路' + (prev + 1));
      v.url = links[i];
      item.variants.push(v);
    }
    return item;
  }

  /** 短暂延迟，用于临时性失败后自动重试前等待 */
  private delay(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  /** 单策略超时竞速：策略卡住时及时抛错，让解析循环切换到下一条通道 */
  private raceTimeout<T>(p: Promise<T>, ms: number, label: string): Promise<T> {
    const timer: Promise<T> = new Promise<T>((resolve: (v: T) => void, reject: (e: Error) => void) => {
      setTimeout(() => {
        reject(new Error(label + '超时'));
      }, ms);
    });
    return Promise.race([p, timer]);
  }

  /** 根据总预算给单条策略分配超时时间，既不超过剩余预算，也保留单策略上限 */
  private stratMs(deadline: number, maxMs: number): number {
    const left: number = deadline - Date.now();
    if (left < 3000) {
      return 3000;
    }
    return left < maxMs ? left : maxMs;
  }

  /** 当前平台是否已配置 Cookie */
  private hasCookieOf(platform: string): boolean {
    const st = AppStore.settings;
    let ck: string = '';
    if (platform === 'douyin') {
      ck = st.cookieDouyin;
    } else if (platform === 'xhs') {
      ck = st.cookieXhs;
    } else if (platform === 'kuaishou') {
      ck = st.cookieKuaishou;
    } else if (platform === 'bilibili') {
      ck = st.cookieBilibili;
    } else if (platform === 'csdn') {
      ck = st.cookieCsdn;
    } else if (platform === 'weibo') {
      ck = st.cookieWeibo;
    } else if (platform === 'xigua') {
      ck = st.cookieXigua;
    }
    return ck !== undefined && ck !== null && ck.trim().length > 0;
  }

  /** 普通平台单条解析（批量并发用）：失败自动重试一次瞬时错误 */
  private async parseGenericForBatch(u: string): Promise<BatchParseResult> {
    const st = AppStore.settings;
    let lastMsg: string = '';
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const p1: Promise<MediaItem> = Parser.parse(u, st.customApi, st.cookieDouyin, st.cookieXhs,
          st.cookieKuaishou, st.cookieBilibili, st.preferNoWatermark, st.cookieCsdn, st.cookieWeibo, st.cookieXigua);
        const p2: Promise<MediaItem> = new Promise<MediaItem>((resolve: (v: MediaItem) => void,
          reject: (e: Error) => void) => {
          setTimeout(() => {
            reject(new Error('解析超时'));
          }, 25000);
        });
        const it: MediaItem = await Promise.race([p1, p2]);
        return { item: it, msg: '' } as BatchParseResult;
      } catch (e) {
        const err = e as Error;
        lastMsg = err.message !== undefined ? err.message : '解析失败';
        if (attempt === 0 && Parser.isTransient(lastMsg)) {
          await this.delay(700);
          continue;
        }
        break;
      }
    }
    return { item: null, msg: lastMsg } as BatchParseResult;
  }

  /** 多条链接：普通平台 3 路并发解析，B站/YouTube 走共享 WebView 顺序解析；失败项按原因归类汇总 */
  async doBatch(urls: string[]): Promise<void> {
    if (this.batchBusy) {
      return;
    }
    this.batchBusy = true;
    this.batchCancel = false;
    let ok: number = 0;
    let stopped: number = urls.length;
    const fails: string[] = [];
    const okLinks: string[] = [];
    const failLinks: string[] = [];
    const preItems: (MediaItem | null)[] = [];
    const preMsgs: string[] = [];
    const preDone: boolean[] = [];
    for (let i = 0; i < urls.length; i++) {
      preItems.push(null);
      preMsgs.push('');
      preDone.push(false);
    }
    const genIdx: number[] = [];
    for (let i = 0; i < urls.length; i++) {
      const p: string = Parser.detect(urls[i]);
      if (p !== 'bilibili' && p !== 'youtube') {
        genIdx.push(i);
      }
    }
    let genDone: number = 0;
    for (let g = 0; g < genIdx.length; g += 3) {
      if (this.batchCancel) {
        break;
      }
      const batch: number[] = [];
      for (let k = 0; k < 3 && g + k < genIdx.length; k++) {
        batch.push(genIdx[g + k]);
      }
      this.batchText = '正在批量解析 ' + Math.min(genDone + 1, urls.length) + '/' + urls.length +
        ' · ' + this.sourceLabel(Parser.detect(urls[batch[0]])) + ' 等 ' + batch.length + ' 条';
      const tasks: Promise<BatchParseResult>[] = [];
      for (let k = 0; k < batch.length; k++) {
        tasks.push(this.parseGenericForBatch(urls[batch[k]]));
      }
      const rs: BatchParseResult[] = await Promise.all(tasks);
      for (let k = 0; k < batch.length; k++) {
        preItems[batch[k]] = rs[k].item;
        preMsgs[batch[k]] = rs[k].msg;
        preDone[batch[k]] = true;
        genDone++;
      }
    }
    for (let i = 0; i < urls.length; i++) {
      if (this.batchCancel && !preDone[i]) {
        stopped = i;
        break;
      }
      const u: string = urls[i];
      const plat: string = Parser.detect(u);
      let it: MediaItem | null = preItems[i];
      let lastMsg: string = preMsgs[i];
      let preHint: boolean = false;
      if (plat === 'bilibili') {
        this.batchText = '正在批量解析 ' + (i + 1) + '/' + urls.length + ' · ' + this.sourceLabel(plat);
        // B站需要在内置浏览器页面上下文里取 playurl（自动带登录态）
        // 先让上一次的 WebView 卸载并完成一帧渲染，再挂载全新的 WebView/控制器
        this.loading = false;
        await this.delay(700);
        const rawB: string = await this.runBili(u, true);
        it = ParseView.buildFromBili(rawB, this.biliMeta);
        lastMsg = ParseView.biliHint(rawB);
        preHint = true;
      } else if (plat === 'youtube') {
        this.batchText = '正在批量解析 ' + (i + 1) + '/' + urls.length + ' · ' + this.sourceLabel(plat);
        this.loading = false;
        await this.delay(700);
        const rawY: string = await this.runYoutube(u);
        it = ParseView.buildFromYoutube(rawY, this.ytPot);
        lastMsg = ParseView.ytHint(rawY);
        preHint = true;
      }
      if (it === null) {
        const hint: string = preHint ? lastMsg : Parser.errHint(plat, lastMsg, this.hasCookieOf(plat));
        if (fails.indexOf(hint) < 0) {
          fails.push(hint);
        }
        failLinks.push(u);
        continue;
      }
      if (it.images.length > 0 && it.videoUrl.length === 0) {
        for (let k = 0; k < it.images.length; k++) {
          Downloader.create(it, it.images[k], 'image');
        }
        ok++;
        okLinks.push(u);
        continue;
      }
      const v: string = it.variants.length > 0 ? it.variants[0].url : it.videoUrl;
      if (v.length === 0) {
        const hint: string = preHint ? lastMsg : Parser.errHint(plat, '', this.hasCookieOf(plat));
        if (fails.indexOf(hint) < 0) {
          fails.push(hint);
        }
        failLinks.push(u);
        continue;
      }
      Downloader.create(it, v);
      ok++;
      okLinks.push(u);
    }
    for (let hi = 0; hi < okLinks.length; hi++) {
      AppStore.addHistory(okLinks[hi]);
    }
    this.loading = false;
    const rest: string[] = urls.slice(stopped).concat(this.batchRest);
    this.batchRest = [];
    this.batchText = '';
    this.batchBusy = false;
    this.retryLinks = failLinks.slice();
    if (ok > 0) {
      const keep: string[] = failLinks.concat(rest);
      let msg: string = (this.batchCancel ? '已停止批量，已加入 ' : '已加入 ') + ok + ' 条下载任务';
      if (failLinks.length > 0) {
        msg += '，' + failLinks.length + ' 条失败';
      }
      if (rest.length > 0) {
        msg += '，' + rest.length + ' 条待解析已保留';
      }
      if (keep.length > 0) {
        msg += '（剩余链接已留在输入框）';
      }
      promptAction.showToast({ message: msg, duration: 3500 });
      // 部分失败或超出单次上限的链接留在输入框，方便直接继续解析
      this.input = keep.length > 0 ? keep.join(' ') : '';
      this.onGoTasks();
    } else {
      this.errMsg = this.batchCancel && fails.length === 0 ? '已停止批量解析'
        : (fails.length > 1 ? fails.slice(0, 2).join('；')
          : (fails.length > 0 ? fails[0] : Parser.errHint('generic', '', false)));
      promptAction.showToast({ message: this.errMsg, duration: 4000 });
    }
  }

  async doParse(): Promise<void> {
    const parseT0: number = Date.now();
    const parseDeadline: number = parseT0 + 45000;
    this.parseMs = 0;
    if (this.batchBusy) {
      promptAction.showToast({ message: '正在批量解析，请稍候' });
      return;
    }
    const text: string = this.input.trim();
    if (text.length === 0) {
      promptAction.showToast({ message: '先粘贴短视频平台/图文平台等平台的分享链接' });
      return;
    }
    this.loading = true;
    this.errMsg = '';
    this.retryLinks = [];
    this.needLoginPf = '';
    this.hasResult = false;
    this.restoreCookies();
    this.colSel = [];
    this.colBusy = false;
    this.colBusyText = '';
    this.awemeId = '';
    // 粘了多条链接：走批量入队，不逐个弹结果页
    const urlsRaw: string[] = TextKit.allUrls(text);
    const urlsAll: string[] = [];
    for (let ui = 0; ui < urlsRaw.length; ui++) {
      if (urlsAll.indexOf(urlsRaw[ui]) < 0) {
        urlsAll.push(urlsRaw[ui]);
      }
    }
    if (urlsAll.length > 1) {
      this.batchRest = urlsAll.length > 20 ? urlsAll.slice(20) : [];
      await this.doBatch(urlsAll.slice(0, 20));
      return;
    }
    let item: MediaItem | null = null;
    let firstErr: string = '';
    let hasDetail: boolean = false;
    // 中长视频平台：API 直连被风控，改在视频页上下文里取 playurl（自动带登录态）
    const linkB: string = TextKit.firstUrl(text);
    if (Parser.detect(linkB) === 'bilibili') {
      this.loading = false;
      let rawB: string = '';
      try {
        rawB = await this.raceTimeout(this.runBili(linkB), this.stratMs(parseDeadline, 30000), 'B站页面');
      } catch (e) {
        const eb = e as Error;
        this.loading = false;
        this.errMsg = 'B站解析超时或失败：' + (eb.message !== undefined ? eb.message : '');
        promptAction.showToast({ message: this.errMsg, duration: 5000 });
        return;
      }
      item = ParseView.buildFromBili(rawB, this.biliMeta);
      if (item !== null) {
        hilog.info(0x0000, 'shiyi', 'BILI ok gears=%{public}d', item.variants.length);
      } else {
        this.loading = false;
        this.errMsg = ParseView.biliHint(rawB);
        promptAction.showToast({ message: this.errMsg, duration: 6000 });
        hilog.warn(0x0000, 'shiyi', 'BILI fail raw=%{public}s', rawB.substring(0, 80));
        return;
      }
      this.loading = true;
    }
    // 长视频平台：公开视频在页面上下文读 ytInitialPlayerResponse，音画两轨各自下载后原生合流
    if (item === null && Parser.detect(linkB) === 'youtube') {
      this.loading = false;
      let rawY: string = '';
      try {
        rawY = await this.raceTimeout(this.runYoutube(linkB), this.stratMs(parseDeadline, 30000), 'YouTube页面');
      } catch (e) {
        const ey = e as Error;
        this.loading = false;
        this.errMsg = 'YouTube解析超时或失败：' + (ey.message !== undefined ? ey.message : '');
        promptAction.showToast({ message: this.errMsg, duration: 5000 });
        return;
      }
      item = ParseView.buildFromYoutube(rawY, this.ytPot);
      if (item === null) {
        this.loading = false;
        this.errMsg = ParseView.ytHint(rawY);
        promptAction.showToast({ message: this.errMsg, duration: 6000 });
        hilog.warn(0x0000, 'shiyi', 'YT fail len=%{public}d', rawY.length);
        return;
      }
      hilog.info(0x0000, 'shiyi', 'YT ok gears=%{public}d', item.variants.length);
      this.loading = true;
    }
    const link0: string = TextKit.firstUrl(text);
    const pf0: string = Parser.detect(link0);
    // 平台候选策略：内置接口、平台专用页面通道、通用浏览器兜底，按本地评分自动排序
    let fbBase: string[] = [];
    if (pf0 === 'douyin') {
      fbBase = ['detail', 'web'];
    } else if (pf0 === 'xhs' || pf0 === 'weibo' || pf0 === 'xigua') {
      fbBase = ['page', 'web'];
    } else if (pf0 !== 'generic' && pf0 !== 'pipix' && pf0 !== 'csdn' && pf0 !== '51cto'
      && pf0 !== 'twitter' && pf0 !== 'tumblr' && pf0 !== 'wenku') {
      fbBase = ['web'];
    }
    const s = AppStore.settings;
    const hasCustom: boolean = s.customApi.trim().length > 0;
    // 微博不走 native 通用网页正则（只能抓到一条直链，会提前命中导致缺作者/分辨率）
    // 抖音同理：native 只返回单一默认播放地址，详情通道才带完整 bit_rate 码率表（540P/720P/1080P 等）
    const stepBase: string[] = (pf0 === 'weibo' && !hasCustom) ? ['page', 'web']
      : ((pf0 === 'douyin' && !hasCustom) ? ['detail', 'native', 'web']
        : ((pf0 === 'xigua' && !hasCustom) ? ['page', 'native', 'web'] : ['native'].concat(fbBase)));
    // 配置了自建接口时保持它先走（Parser 内部再按评分排自建/内置），否则整体按评分排序
    let topOrder: string[] = hasCustom ? stepBase : StrategyStore.rank(pf0, stepBase);
    if (!hasCustom && pf0 === 'toutiao' && link0.indexOf('/w/') >= 0) {
      // 微头条图文页浏览器通道抓不到图片，直接走原生图文解析
      topOrder = ['native'];
    }
    if (!hasCustom && pf0 === 'toutiao' && link0.indexOf('/video/') >= 0) {
      // 头条视频页直链只在页面运行时数据里，直接走浏览器通道，避免原生误判成图文
      topOrder = ['web'];
    }
    hilog.info(0x0000, 'shiyi', 'STRAT %{public}s order=%{public}s custom=%{public}d',
      pf0, topOrder.join(','), hasCustom ? 1 : 0);
    for (let fi = 0; fi < topOrder.length && item === null; fi++) {
      if (Date.now() > parseDeadline) {
        firstErr = '解析超时（超过 45 秒）';
        hilog.warn(0x0000, 'shiyi', 'PARSE budget exceeded platform=%{public}s', pf0);
        break;
      }
      const fstrat: string = topOrder[fi];
      const stratT0: number = Date.now();
      try {
      if (fstrat === 'native') {
        for (let attempt = 0; attempt < 2; attempt++) {
          try {
            item = await this.raceTimeout(Parser.parse(text, s.customApi, s.cookieDouyin,
              s.cookieXhs, s.cookieKuaishou, s.cookieBilibili, s.preferNoWatermark, s.cookieCsdn,
              s.cookieWeibo, s.cookieXigua), this.stratMs(parseDeadline, 15000), '接口解析');
            firstErr = '';
            break;
          } catch (e) {
            const err = e as Error;
            firstErr = err.message !== undefined ? err.message : '解析失败';
            if (attempt === 0 && Parser.isTransient(firstErr)) {
              await this.delay(700);
              continue;
            }
            break;
          }
        }
      } else if (fstrat === 'detail' && pf0 === 'douyin') {

        // 短视频平台：先用短链换 aweme_id，直接跑 detail 通道拿完整码率表（含 2K/4K），一步到位
        let id: string = TextKit.grab(link0, 'video/([0-9]{15,25})');
        const lh: DetailCacheEntry | undefined = ParseView.lCache.get(link0);
        if (id.length < 10 && lh !== undefined && Date.now() - lh.at < ParseView.D_CACHE_TTL) {
          id = lh.data;
          hilog.info(0x0000, 'shiyi', 'DYL hit');
        }
        if (id.length < 10) {
          try {
            const r = await Http.getText(link0, UA_IOS, '', '');
            id = TextKit.grab(r.body, 'aweme_id=?(?:%22|\\"|:)([0-9]{15,25})');
            if (id.length < 10) {
              id = TextKit.grab(r.body, '/video/([0-9]{15,25})');
            }
            if (id.length > 10) {
              const le: DetailCacheEntry = { at: Date.now(), data: id };
              ParseView.lCache.set(link0, le);
            }
          } catch (e) {
          }
        }
        hilog.info(0x0000, 'shiyi', 'DY id=%{public}s', id);
        if (id.length > 10) {
          this.awemeId = id;
          let dtxt: string = '';
          const hit: DetailCacheEntry | undefined = ParseView.dCache.get(id);
          if (hit !== undefined && Date.now() - hit.at < ParseView.D_CACHE_TTL) {
            dtxt = hit.data;
            hilog.info(0x0000, 'shiyi', 'DYC hit age=%{public}ds',
              Math.floor((Date.now() - hit.at) / 1000));
          }
          item = ParseView.buildFromDetail(dtxt, link0);
          if (item === null) {
            this.webTip = '正在读取全档画质…';
            let tries: number = 0;
            while (item === null && tries < 2) {
              tries++;
              dtxt = await this.raceTimeout(this.runDiag(id), this.stratMs(parseDeadline, 15000), '全档读取');
              item = ParseView.buildFromDetail(dtxt, link0);
              if (item !== null) {
                const e: DetailCacheEntry = { at: Date.now(), data: dtxt };
                ParseView.dCache.set(id, e);
                break;
              }
              hilog.warn(0x0000, 'shiyi', 'DYC miss try=%{public}d', tries);
            }
          }
          hasDetail = item !== null;
          hilog.info(0x0000, 'shiyi', 'DY detail item=%{public}s',
            item === null ? 'null' : item.variants.length + '档');
        }
        StrategyStore.record('douyin', 'detail', item !== null);
        AppStore.save();
      } else if (fstrat === 'page' && pf0 === 'xhs') {
        // 图文平台：分享页正则命中率不稳，直接让笔记页自己吐出 __INITIAL_STATE__
        const xraw: string = await this.raceTimeout(this.runXhs(link0), this.stratMs(parseDeadline, 20000), '小红书页面');
        item = ParseView.buildFromXhs(xraw, link0);
        hilog.info(0x0000, 'shiyi', 'XHS item=%{public}s', item === null ? 'null' : 'ok');
        StrategyStore.record('xhs', 'page', item !== null);
        AppStore.save();
      } else if (fstrat === 'page' && pf0 === 'weibo') {
        // H5/TV 视频详情链接自带 oid，直接走 H5 详情接口，不用加载页面
        const oid0: string = Parser.weiboOid(link0);
        if (oid0.length > 0) {
          const it0: MediaItem = new MediaItem();
          it0.platform = 'weibo';
          it0.platformName = '社交';
          it0.shareText = text;
          it0.sourceUrl = link0;
          await this.raceTimeout(ParseView.applyWeiboH5(it0, oid0, ''),
            this.stratMs(parseDeadline, 10000), '微博详情');
          if (it0.videoUrl.length > 0) {
            item = it0;
          }
        }
        if (item === null) {
          // 社交平台：原生请求被游客授权页拦，m 站页面自带访客 Cookie，在页面上下文读状态数据
          const wraw: string = await this.raceTimeout(this.runWeibo(link0), this.stratMs(parseDeadline, 20000), '微博页面');
          item = ParseView.buildFromWeibo(wraw);
          if (item !== null) {
            let oid: string = '';
            try {
              const wr: WbRes = JSON.parse(wraw) as WbRes;
              oid = wr.oid !== undefined && wr.oid !== null ? wr.oid : '';
            } catch (e) {
              oid = '';
            }
            if (oid.length > 0) {
              await this.raceTimeout(ParseView.applyWeiboH5(item, oid, s.cookieWeibo),
                this.stratMs(parseDeadline, 10000), '微博详情');
            }
          }
        }
        hilog.info(0x0000, 'shiyi', 'WB item=%{public}s', item === null ? 'null' : 'ok');
        StrategyStore.record('weibo', 'page', item !== null);
        AppStore.save();
      } else if (fstrat === 'page' && pf0 === 'xigua') {
        // 中视频平台：页面数据由前端渲染，读 SSR 水合数据拿带签名直链
        const xgraw: string = await this.raceTimeout(this.runXigua(link0), this.stratMs(parseDeadline, 20000), '西瓜页面');
        item = ParseView.buildFromXigua(xgraw);
        hilog.info(0x0000, 'shiyi', 'XG item=%{public}s', item === null ? 'null' : 'ok');
        StrategyStore.record('xigua', 'page', item !== null);
        AppStore.save();
      } else if (fstrat === 'web') {
        // 内置接口失败 → 用浏览器内核加载页面再抓直链（和别的软件同一原理）
        if (link0.length > 0 && pf0 !== 'generic' && pf0 !== 'pipix' && pf0 !== 'csdn'
          && pf0 !== '51cto' && pf0 !== 'twitter' && pf0 !== 'tumblr' && pf0 !== 'wenku') {
          this.webTip = '接口解析未通过，改用浏览器取页面…';
          const raw: string = await this.raceTimeout(this.runWeb(link0), this.stratMs(parseDeadline, 25000), '网页抓取');
          item = await this.raceTimeout(ParseView.buildFromWeb(raw, link0), 10000, '结果整理');
          hilog.info(0x0000, 'shiyi', 'WEB item=%{public}s url=%{public}s',
            item === null ? 'null' : 'ok', item === null ? '' : item.videoUrl);
          StrategyStore.record(pf0, 'web', item !== null);
          AppStore.save();
        }
      }
      } catch (e) {
        const es = e as Error;
        firstErr = es.message !== undefined ? es.message : '解析失败';
        hilog.warn(0x0000, 'shiyi', 'STRAT %{public}s fail: %{public}s', fstrat, firstErr);
      }
      ParseDiag.add(pf0, fstrat, item !== null, Date.now() - stratT0,
        item !== null ? '' : firstErr, link0);
      AppStore.save();
    }
    // detail 前置没拿到档位时（极少数），这里再补一次
    if (item !== null && !hasDetail && this.awemeId.length > 10) {
      this.loading = true;
      let dtxt: string = '';
      try {
        dtxt = await this.raceTimeout(this.runDiag(this.awemeId), 15000, '全档读取');
      } catch (e) {
        hilog.error(0x0000, 'shiyi', 'DIAG call fail');
      }
      this.loading = false;
      item = ParseView.buildFromDetail(dtxt, TextKit.firstUrl(text)) !== null
        ? ParseView.buildFromDetail(dtxt, TextKit.firstUrl(text)) as MediaItem : item;
    }
    // 抖音：无论走哪条通道，只要结果只有一档，就按 video_id 探测 540P/720P/1080P/2K/4K 补齐档位
    if (item !== null && pf0 === 'douyin') {
      try {
        await this.raceTimeout(ParseView.ensureDouyinGears(item), 20000, '码率探测');
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'DY gear probe timeout');
      }
    }
    if (item !== null && (item.videoUrl.length > 0 || item.images.length > 0
      || item.textContent.length > 0)) {
      this.item = item;
      this.selected = 0;
      this.parseMs = Date.now() - parseT0;
      this.hasResult = true;
      this.imgDim = '';
      this.imgBytesText = '';
      this.variantSize = '';
      this.variantSizeMap = {};
      if (item.variants.length > 0) {
        this.probeSelectedVariant();
        this.probeAllVariants();
      }
      if (item.images.length > 0 && item.videoUrl.length === 0) {
        const firstImg: string = item.images[0];
        const multi: boolean = item.images.length > 1;
        const refUrl: string = item.referer;
        Http.probeSize(firstImg, UA_IOS, refUrl, '').then((sz: number) => {
          if (this.hasResult && this.item.images.length > 0 && this.item.images[0] === firstImg && sz > 0) {
            this.imgBytesText = multi ? '首图 ' + Fmt.size(sz) : Fmt.size(sz);
          }
        });
      }
      const selNew: boolean[] = [];
      for (let ci = 0; ci < item.collection.length; ci++) {
        selNew.push(true);
      }
      this.colSel = selNew;
      this.saveLoginCookie(Parser.detect(link0));
      AppStore.addHistory(link0);
    } else {
      const pfEnd: string = Parser.detect(link0);
      if (firstErr.length > 0 && (firstErr.indexOf('暂不支持') >= 0 || firstErr.indexOf('没有识别到') >= 0)) {
        this.errMsg = firstErr;
      } else if (pfEnd === 'pipix') {
        this.errMsg = '皮皮虾暂不支持直接解析，可在浏览器打开视频后用录屏或直链下载';
      } else if (pfEnd === 'weibo') {
        this.errMsg = '微博视频未取到直链：可能需要登录态，或该视频仅粉丝可见；可点下方「弹出页面登录」后重试';
        this.needLoginPf = 'weibo';
      } else if (pfEnd === 'xigua') {
        this.errMsg = '西瓜视频页面有登录/风控校验，未取到播放直链：请点下方「弹出页面登录」后重试';
        this.needLoginPf = 'xigua';
      } else if (pfEnd === 'douyin') {
        this.errMsg = '抖音解析未取到直链：可能需要登录态或触发风控，可点下方「弹出页面登录」后自动重试';
        this.needLoginPf = 'douyin';
      } else {
        const cat: string = Parser.classifyError(pfEnd, firstErr);
        let hint: string = Parser.errHint(pfEnd, firstErr, this.hasCookieOf(pfEnd));
        if (this.hasCookieOf(pfEnd) && (cat === '需要登录' || cat === '风控验证')) {
          hint = hint + ' 当前保存的登录 Cookie 可能已失效，可重新登录更新。';
        }
        this.errMsg = '[' + cat + '] ' + hint;
        if (pfEnd === 'xhs' || pfEnd === 'kuaishou') {
          this.needLoginPf = pfEnd;
        }
        if ((cat === '需要登录' || cat === '风控验证') &&
          (pfEnd === 'douyin' || pfEnd === 'xhs' || pfEnd === 'kuaishou' || pfEnd === 'weibo' ||
            pfEnd === 'xigua')) {
          this.needLoginPf = pfEnd;
        }
      }
      if (this.needLoginPf.length > 0 && this.hasCookieOf(pfEnd) &&
        this.errMsg.indexOf('失效') < 0) {
        this.errMsg = this.errMsg + '（已保存的登录态可能已失效，重新登录可更新）';
      }
    }
    this.loading = false;
  }

  colTitleText(): string {
    return this.item.collectionTitle.length > 0 ? this.item.collectionTitle : '合集';
  }

  colPicked(): number {
    let n: number = 0;
    for (let i = 0; i < this.colSel.length; i++) {
      if (this.colSel[i]) {
        n++;
      }
    }
    return n;
  }

  toggleCol(i: number): void {
    if (this.colBusy || i < 0 || i >= this.colSel.length) {
      return;
    }
    const a: boolean[] = this.colSel.slice(0);
    a[i] = !a[i];
    this.colSel = a;
  }

  toggleColAll(): void {
    if (this.colBusy) {
      return;
    }
    const all: boolean = this.colPicked() >= this.item.collection.length;
    const a: boolean[] = [];
    for (let i = 0; i < this.item.collection.length; i++) {
      a.push(!all);
    }
    this.colSel = a;
  }

  /** 批量解析合集选中单集并加入下载队列 */
  async downloadCollection(all: boolean): Promise<void> {
    if (this.colBusy || this.item.collection.length <= 1) {
      return;
    }
    const picks: number[] = [];
    for (let i = 0; i < this.item.collection.length; i++) {
      if (all || (i < this.colSel.length && this.colSel[i])) {
        picks.push(i);
      }
    }
    if (picks.length === 0) {
      promptAction.showToast({ message: '先勾选要下载的集数' });
      return;
    }
    this.colBusy = true;
    const ck: string = AppStore.settings.cookieBilibili;
    let ok: number = 0;
    let fail: number = 0;
    for (let k = 0; k < picks.length; k++) {
      const part: CollectionPart = this.item.collection[picks[k]];
      this.colBusyText = '正在解析第 ' + (k + 1) + '/' + picks.length + ' 集：' +
        (part.title.length > 0 ? part.title : ('第 ' + (picks[k] + 1) + ' 集'));
      let ep: MediaItem | null = null;
      try {
        if (this.item.platform === 'csdn') {
          ep = await Parser.parseCsdnEpisode(part, AppStore.settings.cookieCsdn);
        } else {
          ep = await Parser.parseBiliEpisode(part, ck);
        }
      } catch (e) {
        ep = null;
      }
      if (ep !== null && ep.variants.length > 0) {
        Downloader.create(ep, ep.variants[0].url);
        ok++;
      } else {
        fail++;
      }
    }
    this.colBusy = false;
    this.colBusyText = '';
    promptAction.showToast({
      message: '已加入 ' + ok + ' 集下载任务' + (fail > 0 ? '，' + fail + ' 集解析失败' : '')
    });
    if (ok > 0) {
      this.onGoTasks();
    }
  }

  downloadAll(): void {
    if (!this.hasResult) {
      return;
    }
    if (this.item.textContent.length > 0 && this.item.videoUrl.length === 0
      && this.item.images.length === 0) {
      this.saveText();
      return;
    }
    if (this.item.images.length > 0 && this.item.videoUrl.length === 0) {
      if (this.item.variants.length > 0) {
        const pick: MediaVariant = this.item.variants[this.selected < this.item.variants.length ? this.selected : 0];
        Downloader.create(this.item, pick.url, 'image');
        promptAction.showToast({ message: '已加入图片下载任务（' + pick.label + '）' });
        this.onGoTasks();
        return;
      }
      for (let i = 0; i < this.item.images.length; i++) {
        Downloader.create(this.item, this.item.images[i], 'image');
      }
      promptAction.showToast({ message: '已加入 ' + this.item.images.length + ' 个图片下载任务' });
      this.onGoTasks();
      return;
    }
    const url: string = this.item.variants.length > 0 ? this.item.variants[this.selected].url : this.item.videoUrl;
    if (url.length === 0) {
      return;
    }
    Downloader.create(this.item, url);
    promptAction.showToast({ message: '已加入下载队列' });
    this.onGoTasks();
  }

  @Builder
  chip(text: string, color: string) {
    Text(text)
      .fontSize(11)
      .fontColor(color)
      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
      .borderRadius(6)
      .backgroundColor(color + '1F')
  }

  @Builder
  webOverlay() {
    Column() {
      Row({ space: 8 }) {
        LoadingProgress().width(16).height(16).color(Theme.accent)
        Text(this.webTip).fontSize(12).fontColor(Theme.text).layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.loginMode ? '已完成' : (this.ytLogin ? '完成' : (this.biliMode && this.biliWaitN > 0 ? '继续' : '取消')))
          .fontSize(12)
          .fontColor(this.loginMode || this.ytLogin || (this.biliMode && this.biliWaitN > 0) ? Theme.accent : Theme.sub)
          .padding({ left: 8, right: 4, top: 4, bottom: 4 })
          .onClick(() => {
            if (this.loginMode) {
              this.confirmLoginDone();
              return;
            }
            if (this.biliMode && this.biliWaitN > 0) {
              this.biliGoView();
              return;
            }
            if (this.ytMode) {
              this.endYoutube('');
              return;
            }
            if (this.wbMode) {
              this.endWeibo('');
              return;
            }
            if (this.xgMode) {
              this.endXigua('');
              return;
            }
            this.finishWeb('');
          })
      }
      .width('100%')
      .padding({ left: 14, right: 10, top: 10, bottom: 10 })
      .backgroundColor(Theme.card)

      Web({ src: this.webUrl, controller: this.webCtrl })
        .javaScriptOnDocumentStart([{ script: HOOK_JS, scriptRules: ['*'] }])
        .width('100%')
        .layoutWeight(1)
        .javaScriptAccess(true)
        .domStorageAccess(true)
        .mediaPlayGestureAccess(false)
        .onSslErrorEventReceive((e) => {
          e.handler.handleConfirm();
        })
        .userAgent(this.ytDesktop || this.diagMode || (this.loginMode && this.loginPf !== 'weibo') ? ParseView.desktopUa()
          : 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_2 like Mac OS X) AppleWebKit/605.1.15 '
            + '(KHTML, like Gecko) Version/17.2 Mobile/15E148 Safari/604.1')
        .onPageBegin((e) => {
          hilog.info(0x0000, 'shiyi', 'WEB begin %{public}s', e.url);
          this.onWebBegin(e.url);
        })
        .onPageEnd((e) => {
          hilog.info(0x0000, 'shiyi', 'WEB end %{public}s', e.url);
          if (this.loginMode) {
            this.webTip = '登录完成后会自动继续，也可点右上「已完成」';
            return;
          }
          if (this.ytMode) {
            if (this.ytLogin) {
              this.webTip = '登录完成后点右上「完成」';
              return;
            }
            if (e.url.indexOf('consent') >= 0) {
              this.webTip = '长视频平台 先要确认隐私条款，请在页面上点同意，完成后会自动继续…';
              return;
            }
            if (e.url.indexOf('youtube') < 0 && e.url.indexOf('youtu.be') < 0) {
              return;
            }
            this.webTip = '页面已加载，正在读取播放数据…';
            setTimeout(() => {
              this.doYoutube();
            }, 2500);
            return;
          }
          if (this.biliMode) {
            if (this.biliStep === 0) {
              // 登录页 / passport / 验证页 不处理，等用户登录完跳回来
              const u0: string = e.url;
              if (u0.indexOf('/video/') < 0) {
                hilog.info(0x0000, 'shiyi', 'BILI wait-page');
                return;
              }
              this.webTip = '视频页已加载，正在读取作品信息…';
              setTimeout(() => {
                this.biliMetaStep();
              }, 2500);
            } else if (this.biliStep === 1) {
              this.webTip = '正在读取 中长视频平台 作品信息…';
              setTimeout(() => {
                this.biliViewStep();
              }, 1200);
            } else {
              this.webTip = '正在读取 中长视频平台 返回的播放地址…';
              setTimeout(() => {
                this.biliBodyStep();
              }, 1200);
            }
            return;
          }
          if (this.xhsMode) {
            this.webTip = '页面已加载，正在提取笔记数据…';
            setTimeout(() => {
              this.doXhs();
            }, 2500);
            return;
          }
          if (this.wbMode) {
            this.webTip = '页面已加载，正在提取社交平台数据…';
            setTimeout(() => {
              this.doWeibo();
            }, 2500);
            return;
          }
          if (this.xgMode) {
            this.webTip = '页面已加载，正在提取中视频数据…';
            setTimeout(() => {
              this.doXigua();
            }, 3000);
            return;
          }
          if (this.diagMode) {
            this.webTip = '页面已加载，正在取码率表…';
            setTimeout(() => {
              this.doDiag();
            }, 3500);
            return;
          }
          // PC 版页面只推自己的客户端安装包、拿不到作品详情，故不做 PC 重载（实测会误抓推广 mp4）
          this.webTip = '页面已加载，正在提取视频直链…';
          setTimeout(() => {
            this.grabWeb();
          }, 3000);
        })
        .onLoadIntercept((e) => {
          const u: string = e.data.getRequestUrl();
          if (u.indexOf('snssdk') === 0 || u.indexOf('douyin://') === 0
            || u.indexOf('aweme://') === 0 || u.indexOf('intent://') === 0
            || u.indexOf('bilibili://') === 0 || u.indexOf('weibo://') === 0
            || (u.indexOf('bilibili.com') < 0 && u.indexOf('biliapp') === 0)) {
            hilog.info(0x0000, 'shiyi', 'WEB block deeplink');
            return true;
          }
          if (this.xgMode && (u.indexOf('apps.apple.com') >= 0 || u.indexOf('itunes.apple.com') >= 0
            || u.indexOf('apps.apple.com.cn') >= 0)) {
            hilog.info(0x0000, 'shiyi', 'XG block appstore');
            return true;
          }
          return false;
        })
        .onErrorReceive((e) => {
          hilog.error(0x0000, 'shiyi', 'WEB err %{public}d %{public}s',
            e.error.getErrorCode(), e.error.getErrorInfo());
        })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }

  build() {
    Stack() {
    Scroll() {
      Column({ space: 14 }) {
        // 标题区
        Column({ space: 4 }) {
          Row({ space: 10 }) {
            Image($r('app.media.app_icon'))
              .width(42)
              .height(42)
              .objectFit(ImageFit.Cover)
              .borderRadius(11)
            Column({ space: 2 }) {
              Text('映刻').fontSize(17).fontWeight(FontWeight.Bold).fontColor(Theme.text)
              Text('IMPRINT').fontSize(9.5).fontColor(Theme.dim).letterSpacing(1.6)
            }
            .alignItems(HorizontalAlign.Start)
          }.width('100%').alignItems(VerticalAlign.Center)
          Text(this.headSub()).fontSize(12).fontColor(Theme.sub).width('100%')
          Row({ space: 8 }) {
            ForEach(this.chipLabels, (label: string, i: number) => {
              Row({ space: 5 }) {
                Text(this.chipMarks[i])
                  .fontSize(9)
                  .fontColor(this.chipColor(i))
                  .width(14)
                  .height(14)
                  .textAlign(TextAlign.Center)
                  .backgroundColor(IconColor.tint(this.chipColor(i), '26'))
                  .borderRadius(7)
                Text(label)
                  .fontSize(10.5)
                  .fontColor(Theme.sub)
              }
              .padding({ left: 7, right: 10, top: 5, bottom: 5 })
              .backgroundColor(Theme.card)
              .borderRadius(13)
              .border({ width: 1, color: Theme.line })
            }, (label: string) => label)
          }
          .width('100%')
          .margin({ top: 10 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ top: 12, bottom: 2 })

        // 输入区（有结果时折叠为单行）
        if (this.hasResult) {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('链接 / 分享文本').fontSize(11).fontColor(Theme.sub)
              Blank()
              Text(this.noWm ? '无水印优先' : '原始链接')
                .fontSize(10)
                .fontColor(this.noWm ? Theme.accent : Theme.sub)
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .borderRadius(11)
                .backgroundColor(Theme.soft('33'))
                .border({ width: 1, color: this.noWm ? (Theme.dark ? Theme.tint('55') : Theme.line2) : Theme.line })
                .onClick(() => {
                  this.noWm = !this.noWm;
                  AppStore.settings.preferNoWatermark = this.noWm;
                  AppStore.save();
                })
            }
            .width('100%')
            Row({ space: 8 }) {
              Text(this.input.length > 0 ? this.input : this.item.sourceUrl)
                .fontSize(12)
                .fontColor(Theme.text)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text('清空')
                .fontSize(10.5)
                .fontColor(Theme.sub)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(12)
                .backgroundColor(Theme.sunken)
                .onClick(() => {
                  this.input = '';
                  this.hasResult = false;
                  this.errMsg = '';
                  this.retryLinks = [];
                })
              Text('重新解析')
                .fontSize(10.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.accent)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(12)
                .backgroundColor(Theme.sunken)
                .onClick(() => {
                  this.doParse();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Theme.card)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
        } else {
          Column({ space: 8 }) {
            Row({ space: 8 }) {
              Text('链接 / 分享文本')
                .fontSize(11)
                .fontColor(Theme.sub)
              Blank()
              Text(this.noWm ? '无水印优先' : '原始链接')
                .fontSize(10)
                .fontColor(this.noWm ? Theme.accent : Theme.sub)
                .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                .borderRadius(11)
                .backgroundColor(Theme.soft('33'))
                .border({ width: 1, color: this.noWm ? (Theme.dark ? Theme.tint('55') : Theme.line2) : Theme.line })
                .onClick(() => {
                  this.noWm = !this.noWm;
                  AppStore.settings.preferNoWatermark = this.noWm;
                  AppStore.save();
                })
            }
            .width('100%')

            TextArea({ placeholder: '粘贴分享链接或分享文本…', text: this.input })
              .placeholderColor(Theme.dim2)
              .fontColor(Theme.text)
              .fontSize(12)
              .backgroundColor(Color.Transparent)
              .height(44)
              .onChange((v: string) => {
                this.input = v;
              })
            Divider().color(Theme.line).strokeWidth(1).margin({ top: 4 })
            Row({ space: 8 }) {
              /* 系统安全组件：点击即获临时剪贴板读取授权，普通 Button 读不到剪贴板 */
              PasteButton({ text: PasteDescription.PASTE })
                .fontSize(11.5)
                .fontColor(Theme.accent)
                .height(30)
                .borderRadius(15)
                .backgroundColor(Theme.soft('40'))
                .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.doPaste();
                  } else {
                    promptAction.showToast({ message: '未获得剪贴板授权，请长按输入框手动粘贴' });
                  }
                })
              Button('清空')
                .fontSize(11.5)
                .height(30)
                .backgroundColor(Color.Transparent)
                .fontColor(Theme.sub)
                .borderRadius(15)
                .onClick(() => {
                  this.input = '';
                  this.hasResult = false;
                  this.errMsg = '';
                })
              Blank()
              if (this.platformOf(this.input).length > 0) {
                Row({ space: 5 }) {
                  Text(this.platformMark(this.platformOf(this.input)))
                    .fontSize(9)
                    .fontColor(PlatformStyle.color(this.platformOf(this.input)))
                    .width(14)
                    .height(14)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(IconColor.tint(PlatformStyle.color(this.platformOf(this.input)), '26'))
                    .borderRadius(4)
                  Text(this.inputLinkCount() > 1
                    ? '已识别 ' + this.inputLinkCount() + ' 条链接'
                    : '已识别 ' + this.platformName(this.platformOf(this.input)))
                    .fontSize(10.5)
                    .fontColor(Theme.sub)
                }
              } else {
                Text('自动识别平台')
                  .fontSize(10.5)
                  .fontColor(Theme.dim)
              }
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(Theme.card)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
        }

        if (!this.hasResult) {
          Button(this.loading ? '解析中…' : '开始解析')
            .width('100%')
            .height(46)
            .margin({ top: 4 })
            .fontSize(13)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.canParse() ? Theme.onAccent : Theme.dim)
            .borderRadius(23)
            .backgroundColor(this.canParse() ? Theme.solid : Theme.card2)
            .border({ width: 1, color: this.canParse() ? Theme.solid : Theme.line })
            .shadow({ radius: this.input.trim().length > 0 ? 12 : 0, color: Theme.tint('30'), offsetX: 0, offsetY: 4 })
            .enabled(!this.loading)
            .onClick(() => {
              this.doParse();
            })
        }

        if (this.loading) {
          LoadingProgress().width(28).height(28).color(Theme.accent)
        }

        if (this.batchText.length > 0) {
          Button(this.batchCancel ? '正在停止…' : '停止批量')
            .width('100%')
            .height(36)
            .margin({ top: 6 })
            .fontSize(12)
            .fontColor(Theme.accent)
            .backgroundColor(Theme.soft('33'))
            .borderRadius(18)
            .enabled(!this.batchCancel)
            .onClick(() => {
              this.batchCancel = true;
              promptAction.showToast({ message: '将在当前这条解析完成后停止，剩余链接会保留在输入框' });
            })
        }

        if (!this.batchBusy && !this.loading && this.retryLinks.length > 0) {
          Button('仅重试失败 ' + this.retryLinks.length + ' 条')
            .width('100%')
            .height(36)
            .margin({ top: 6 })
            .fontSize(12)
            .fontColor(Theme.accent)
            .backgroundColor(Theme.soft('33'))
            .borderRadius(18)
            .onClick(() => {
              const links: string[] = this.retryLinks.slice();
              this.retryLinks = [];
              this.batchRest = [];
              this.input = links.join(' ');
              this.doBatch(links);
            })
        }

        // 失败状态卡
        if (this.errMsg.length > 0) {
          Column({ space: 0 }) {
            Row({ space: 10 }) {
              Text('!')
                .fontSize(17)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.red)
                .width(32)
                .height(32)
                .textAlign(TextAlign.Center)
                .borderRadius(16)
                .border({ width: 1.5, color: Theme.red })
              Column({ space: 2 }) {
                Text('这个链接暂时解析不了')
                  .fontSize(14.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Theme.text)
                  .width('100%')
                Text('链接已抓到，但拿不到资源地址')
                  .fontSize(10.5)
                  .fontColor(Theme.dim)
                  .width('100%')
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
            }
            .width('100%')
            .alignItems(VerticalAlign.Center)

            ForEach(this.failReasons, (line: string) => {
              Column({ space: 3 }) {
                Row({ space: 8 }) {
                  Text('')
                    .width(4)
                    .height(4)
                    .borderRadius(2)
                    .backgroundColor(Theme.red)
                    .margin({ top: 5 })
                  Text(this.failTitle(line))
                    .fontSize(11.5)
                    .fontColor(Theme.red)
                    .layoutWeight(1)
                }
                .width('100%')
                .alignItems(VerticalAlign.Top)

                Text(this.failTip(line))
                  .fontSize(10)
                  .fontColor(Theme.dim)
                  .width('100%')
                  .padding({ left: 12 })
              }
              .width('100%')
              .margin({ top: 12 })
            }, (line: string) => line)

            Divider().color(Theme.line).strokeWidth(1).margin({ top: 12, bottom: 10 })

            Text('解析失败 · ' + this.errMsg)
              .fontSize(10.5)
              .fontColor(Theme.dim)
              .maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')

            if (this.needLoginPf.length > 0) {
              Button('弹出页面登录（自动保持登录）')
                .width('100%')
                .height(36)
                .fontSize(11)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.onAccent)
                .backgroundColor(Theme.solid)
                .borderRadius(18)
                .margin({ top: 10 })
                .onClick(() => {
                  this.doWebLogin();
                })
            }
            if (this.errMsg.indexOf('Cookie') >= 0 || this.errMsg.indexOf('自建解析接口') >= 0) {
              Button(this.errMsg.indexOf('Cookie') >= 0 ? '去填写 Cookie' : '去配置解析接口')
                .width('100%')
                .height(34)
                .fontSize(10.5)
                .fontColor(Theme.accent)
                .backgroundColor(Theme.soft('33'))
                .borderRadius(17)
                .margin({ top: 8 })
                .onClick(() => {
                  const p: string = Parser.detect(TextKit.firstUrl(this.input));
                  let k: string = 'custom';
                  if (this.errMsg.indexOf('Cookie') >= 0) {
                    if (p === 'douyin' || p === 'xhs' || p === 'kuaishou' || p === 'bilibili' || p === 'csdn') {
                      k = p;
                    }
                  }
                  AppStore.cookieJump = k;
                  this.onGoMine();
                })
            }

            Row({ space: 8 }) {
              Button('复制错误信息')
                .height(36)
                .fontSize(10.5)
                .fontColor(Theme.red)
                .backgroundColor(Theme.sunken)
                .borderRadius(18)
                .border({ width: 1, color: Theme.line2 })
                .onClick(() => {
                  this.copyErr();
                })
              Button('重新解析')
                .layoutWeight(1)
                .height(36)
                .fontSize(11.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.onAccent)
                .backgroundColor(Theme.solid)
                .borderRadius(18)
                .onClick(() => {
                  this.doParse();
                })
            }
            .width('100%')
            .margin({ top: 10 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding(16)
          .backgroundColor(Theme.card)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
        }

        // 结果卡
        if (this.hasResult) {
          Column({ space: 10 }) {
            Stack({ alignContent: Alignment.BottomStart }) {
              if (this.item.cover.length > 0) {
                Image(this.item.cover)
                  .width('100%')
                  .height(176)
                  .objectFit(ImageFit.Cover)
                  .borderRadius({ topLeft: 12, topRight: 12 })
                  .onComplete((e) => {
                    if (e !== undefined && this.item.images.length > 0 && this.item.videoUrl.length === 0
                      && e.width > 0 && e.height > 0) {
                      this.imgDim = Math.round(e.width) + '×' + Math.round(e.height);
                    }
                  })
              } else {
                Column()
                  .width('100%')
                  .height(this.item.textContent.length > 0 ? 0 : 176)
                  .backgroundColor(Theme.card2)
                  .borderRadius({ topLeft: 12, topRight: 12 })
              }
              Row({ space: 6 }) {
                Text(this.item.images.length > 0 && this.item.videoUrl.length === 0 ? '图文' : this.item.platformName)
                  .fontSize(10.5)
                  .fontColor('#FFFFFF')
                  .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                  .backgroundColor('#AA000000')
                  .borderRadius(6)
                if (this.item.durationSec > 0) {
                  Text(Fmt.secs(this.item.durationSec))
                    .fontSize(9.5)
                    .fontColor('#FFFFFF')
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor('#AA000000')
                    .borderRadius(6)
                }
                if (this.item.videoUrl.length > 0 && this.item.noWatermark) {
                  Text('已去水印')
                    .fontSize(9.5)
                    .fontColor(Theme.onAccent)
                    .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                    .backgroundColor(Theme.green)
                    .borderRadius(6)
                }
              }
              .padding(10)
            }
            .width('100%')

            Column({ space: 4 }) {
              Text(this.item.title.length > 0 ? this.item.title : '未命名作品')
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.text)
                .maxLines(2)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(this.metaLine())
                .fontSize(10.5)
                .fontColor(Theme.dim)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16 })

            // 合集 / 分P：列出全部单集，可勾选后批量入队下载
            if (this.item.collection.length > 1) {
              Column() {
              Column({ space: 8 }) {
                Row({ space: 8 }) {
                  Column({ space: 2 }) {
                    Text(this.colTitleText())
                      .fontSize(12.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(Theme.text)
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.MARQUEE })
                      .marqueeOptions({ start: true, step: 1 })
                    Text('共 ' + this.item.collection.length + ' 集 · 已选 ' + this.colPicked() + ' 集' +
                      (this.colSelSizeText().length > 0 ? ' · ' + this.colSelSizeText() : ''))
                      .fontSize(10.5)
                      .fontColor(Theme.dim)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)

                  Text(this.colPicked() >= this.item.collection.length ? '取消全选' : '全选')
                    .fontSize(11.5)
                    .fontColor(Theme.accent)
                    .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                    .backgroundColor(Theme.soft('22'))
                    .borderRadius(8)
                    .onClick(() => {
                      this.toggleColAll();
                    })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)

                Scroll() {
                  Column({ space: 2 }) {
                    ForEach(this.item.collection, (p: CollectionPart, i: number) => {
                      Row({ space: 8 }) {
                        Text(this.colSel[i] === true ? '✓' : '')
                          .fontSize(10)
                          .fontColor(Theme.onAccent)
                          .width(17)
                          .height(17)
                          .textAlign(TextAlign.Center)
                          .borderRadius(9)
                          .backgroundColor(this.colSel[i] === true ? Theme.solid : Theme.sunken)
                          .border({ width: 1, color: this.colSel[i] === true ? Theme.solid : Theme.line })
                        Text(p.title.length > 0 ? p.title : ('第 ' + (i + 1) + ' 集'))
                          .fontSize(11.5)
                          .fontColor(Theme.text)
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.MARQUEE })
                          .marqueeOptions({ start: true, step: 1 })
                          .layoutWeight(1)
                        if (this.partSizeText(p.durationSec).length > 0) {
                          Text(this.partSizeText(p.durationSec))
                            .fontSize(10)
                            .fontColor(Theme.dim)
                        }
                        if (p.durationSec > 0) {
                          Text(Fmt.secs(p.durationSec))
                            .fontSize(10)
                            .fontColor(Theme.dim)
                        }
                      }
                      .width('100%')
                      .height(32)
                      .alignItems(VerticalAlign.Center)
                      .onClick(() => {
                        this.toggleCol(i);
                      })
                    }, (p: CollectionPart, i: number) => p.bvid + '_' + p.cid + '_' + i)
                  }
                  .width('100%')
                }
                .width('100%')
                .height(this.item.collection.length > 5 ? 168 : this.item.collection.length * 34)
                .scrollBar(BarState.Off)
                .edgeEffect(EdgeEffect.Spring)

                Row({ space: 8 }) {
                  Text('下载选中 (' + this.colPicked() + ')')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(this.colPicked() > 0 && !this.colBusy ? Theme.accent : Theme.dim)
                    .textAlign(TextAlign.Center)
                    .layoutWeight(1)
                    .height(38)
                    .borderRadius(19)
                    .backgroundColor(Theme.soft('22'))
                    .border({ width: 1, color: Theme.accent })
                    .onClick(() => {
                      this.downloadCollection(false);
                    })
                  Text('全部下载 (' + this.item.collection.length + ')')
                    .fontSize(12)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(Theme.onAccent)
                    .textAlign(TextAlign.Center)
                    .layoutWeight(1)
                    .height(38)
                    .borderRadius(19)
                    .backgroundColor(Theme.solid)
                    .onClick(() => {
                      this.downloadCollection(true);
                    })
                }
                .width('100%')

                if (this.colQualityTip().length > 0) {
                  Text(this.colQualityTip())
                    .fontSize(10.5)
                    .fontColor(Theme.amber)
                    .width('100%')
                    .margin({ top: 2 })
                }

                if (this.colBusyText.length > 0) {
                  Text(this.colBusyText)
                    .fontSize(10.5)
                    .fontColor(Theme.dim)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding(12)
              .backgroundColor(Theme.sunken)
              .borderRadius(10)
              .border({ width: 1, color: Theme.line })
              }
              .width('100%')
              .padding({ left: 16, right: 16 })
            }

            // 清晰度 / 资源选择：名称标签自动换行，规格明细单列一行
            if (this.item.variants.length > 0) {
              Column({ space: 2 }) {
                Flex({ wrap: FlexWrap.Wrap }) {
                  ForEach(this.item.variants, (v: MediaVariant, idx: number) => {
                    Text(this.varChipText(v))
                      .fontSize(11.5)
                      .fontWeight(this.selected === idx ? FontWeight.Medium : FontWeight.Regular)
                      .fontColor(this.selected === idx ? Theme.accent : Theme.sub)
                      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                      .borderRadius(8)
                      .backgroundColor(this.selected === idx ? Theme.soft('33') : Theme.sunken)
                      .border({ width: 1, color: this.selected === idx ? Theme.accent : Theme.line })
                      .margin({ right: 8, bottom: 8 })
                      .onClick(() => {
                        this.selected = idx;
                        this.probeSelectedVariant();
                      })
                  }, (v: MediaVariant) => v.url + v.label)
                }
                .width('100%')
                if (this.varDetailWithSize().length > 0 || this.item.variants.length > 1) {
                  Row({ space: 8 }) {
                    Text(this.varDetailWithSize())
                      .fontSize(10.5)
                      .fontColor(Theme.dim)
                      .layoutWeight(1)
                      .maxLines(2)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (this.selected === 0 && this.item.variants.length > 1) {
                      Text('推荐')
                        .fontSize(10)
                        .fontColor(Theme.green)
                        .padding({ left: 8, right: 8, top: 2, bottom: 2 })
                        .backgroundColor(Theme.card2)
                        .borderRadius(6)
                    }
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Center)
                  .margin({ bottom: 5 })
                }
                if (this.qualityTip().length > 0) {
                  Text(this.qualityTip())
                    .fontSize(10.5)
                    .fontColor(Theme.amber)
                    .width('100%')
                    .margin({ bottom: 4 })
                }
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 16, right: 16 })
            }

            if (this.item.rawHint.length > 0) {
              Text(this.item.rawHint)
                .fontSize(10.5)
                .fontColor(Theme.amber)
                .width('100%')
                .padding({ left: 16, right: 16 })
            }

            if (this.item.images.length > 0 && this.item.videoUrl.length === 0) {
              Row({ space: 5 }) {
                Text('图文作品 · 共 ' + this.item.images.length + ' 张图')
                  .fontSize(11)
                  .fontColor(Theme.amber)
                if (this.imgDim.length > 0) {
                  Text(this.imgDim)
                    .fontSize(11)
                    .fontColor(Theme.amber)
                }
                if (this.imgBytesText.length > 0) {
                  Text(this.imgBytesText)
                    .fontSize(11)
                    .fontColor(Theme.amber)
                }
              }
              .width('100%')
              .padding({ left: 16, right: 16 })
            }

            if (this.item.textContent.length > 0) {
              Column({ space: 8 }) {
                Row({ space: 6 }) {
                  Text('正文文本 · 共 ' + this.item.textContent.length + ' 字')
                    .fontSize(11)
                    .fontColor(Theme.amber)
                }
                .width('100%')
                Scroll() {
                  Text(this.item.textContent)
                    .fontSize(12)
                    .lineHeight(20)
                    .fontColor(Theme.text)
                    .copyOption(CopyOptions.LocalDevice)
                    .width('100%')
                }
                .width('100%')
                .height(260)
                .padding(12)
                .backgroundColor(Theme.sunken)
                .borderRadius(10)
                .border({ width: 1, color: Theme.line })
                .scrollBar(BarState.Auto)
                .edgeEffect(EdgeEffect.Spring)
              }
              .width('100%')
              .padding({ left: 16, right: 16 })
            }

            Row({ space: 8 }) {
              Row({ space: 8 }) {
                Image($r('app.media.i_download')).width(13).height(13).objectFit(ImageFit.Contain)
                Text(this.item.textContent.length > 0 ? '保存为 TXT' : '下载到本地').fontSize(12.5).fontWeight(FontWeight.Medium).fontColor(Theme.onAccent)
              }
              .layoutWeight(1)
              .height(52)
              .justifyContent(FlexAlign.Center)
              .backgroundColor(Theme.solid)
              .borderRadius(26)
              .onClick(() => {
                this.downloadAll();
              })
              Button(this.item.textContent.length > 0 ? '复制全文' : '复制直链')
                .height(52)
                .fontSize(11.5)
                .fontColor(Theme.sub)
                .backgroundColor(Theme.sunken)
                .borderRadius(26)
                .border({ width: 1, color: Theme.line2 })
                .onClick(() => {
                  this.copyLink();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 16, top: 2 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .backgroundColor(Theme.card)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
        }

        // 空态引导卡
        if (!this.hasResult && !this.loading && this.errMsg.length === 0 && AppStore.history.length === 0) {
          Column({ space: 0 }) {
            Column() {
              Text('+')
                .fontSize(22)
                .fontColor(Theme.dim2)
                .width(52)
                .height(52)
                .textAlign(TextAlign.Center)
                .borderRadius(26)
                .border({ width: 1.4, color: Theme.dim, style: BorderStyle.Dashed })
            }
            .width('100%')
            .padding({ top: 26, bottom: 14 })

            Text('把第一条链接放进来')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.text)
              .width('100%')
              .textAlign(TextAlign.Center)
            Text('三步，10 秒拿到无水印原片')
              .fontSize(10.5)
              .fontColor(Theme.dim)
              .width('100%')
              .textAlign(TextAlign.Center)
              .margin({ top: 4, bottom: 16 })

            ForEach(this.emptySteps, (t: string, i: number) => {
              Row({ space: 8 }) {
                Text('' + (i + 1))
                  .fontSize(10)
                  .fontColor(Theme.accent)
                  .width(14)
                  .height(14)
                  .textAlign(TextAlign.Center)
                  .backgroundColor(Theme.sunken)
                  .borderRadius(7)
                Text(t).fontSize(11).fontColor(Theme.sub)
              }
              .width('100%')
              .margin({ bottom: 8, left: 16 })
            }, (t: string) => t)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .padding({ bottom: 16 })
          .backgroundColor(Theme.bg2)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
        }

        // 历史
        Column({ space: 6 }) {
          Row() {
            Text('最近解析').fontSize(12).fontColor(Theme.sub).layoutWeight(1)
            if (this.histItems().length > 0) {
              Text('清空')
                .fontSize(10.5)
                .fontColor(Theme.dim)
                .padding({ left: 10, right: 4, top: 3, bottom: 3 })
                .onClick(() => {
                  AppStore.clearHistory();
                  this.histVer++;
                  promptAction.showToast({ message: '已清空最近解析' });
                })
            }
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ bottom: 2 })
          if (this.histItems().length === 0) {
            Row() {
              Text('解析过的链接会留在这里，方便二次下载')
                .fontSize(10)
                .fontColor(Theme.dim)
            }
            .width('100%')
            .height(50)
            .padding({ left: 16 })
            .backgroundColor(Theme.bg2)
            .borderRadius(10)
            .border({ width: 1, color: Theme.line })
          } else {
            ForEach(this.histItems(), (h: string) => {
              Row({ space: 9 }) {
                Text(h.indexOf('toutiao.com/w/') >= 0 ? '图' : this.platformMark(this.platformOf(h)))
                  .fontSize(9.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(PlatformStyle.color(this.platformOf(h)))
                  .width(22)
                  .height(22)
                  .textAlign(TextAlign.Center)
                  .backgroundColor('#' + '1F' + PlatformStyle.color(this.platformOf(h)).substring(1))
                  .borderRadius(7)
                Column({ space: 3 }) {
                  Text(this.histLabel(h))
                    .fontSize(12)
                    .lineHeight(16)
                    .fontColor(Theme.text)
                    .maxLines(2)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                  Text(this.sourceLabel(this.platformOf(h)) + ' · ' + (h.indexOf('toutiao.com/w/') >= 0 ? '图文' : this.platformName(this.platformOf(h))))
                    .fontSize(10.5)
                    .fontColor(Theme.dim)
                    .maxLines(1)
                    .width('100%')
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                .onClick(() => {
                  this.input = h;
                  this.doParse();
                })
                Text('重试')
                  .fontSize(10)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Theme.accent)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .borderRadius(11)
                  .backgroundColor(Theme.soft('33'))
                Text('移除')
                  .fontSize(10)
                  .fontColor(Theme.dim)
                  .padding({ left: 8, right: 8, top: 5, bottom: 5 })
                  .onClick(() => {
                    AppStore.removeHistory(h);
                    this.histVer++;
                    promptAction.showToast({ message: '已移除这条记录' });
                  })
              }
              .width('100%')
              .padding({ left: 11, right: 11, top: 10, bottom: 10 })
              .backgroundColor(Theme.card)
              .borderRadius(12)
            }, (h: string) => h)
          }
        }
        .width('100%')

        Blank().height(120)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 10 })
    }
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
    .onDidScroll((xOffset: number, yOffset: number, scrollState: ScrollState) => {
      /* Scroll 组件的 onDidScroll 是 (xOffset, yOffset, scrollState)，纵向取 yOffset */
      this.reportScroll(yOffset);
    })
    .onScrollStop(() => {
      this.scrollAcc = 0;
    })
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)

      if (this.webOn) {
        this.webOverlay()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }

  headSub(): string {
    if (this.batchText.length > 0) {
      return this.batchText;
    }
    if (this.loading) {
      return '正在解析 · 请稍候';
    }
    if (this.hasResult) {
      const base: string = '已解析 1 条 · ' + (this.item.images.length > 0 && this.item.videoUrl.length === 0 ? '图文' : this.item.platformName);
      return this.parseMs > 0 ? base + ' · ' + (this.parseMs / 1000).toFixed(1) + 's' : base;
    }
    if (this.errMsg.length > 0) {
      return '解析失败 · 刚刚';
    }
    if (AppStore.history.length === 0) {
      return '还没有解析记录';
    }
    return '发现好内容 · 轻松保存';
  }

  varName(v: MediaVariant): string {
    const i: number = v.label.indexOf(' · ');
    return i > 0 ? v.label.substring(0, i) : v.label;
  }

  varSelDetail(): string {
    if (this.selected < 0 || this.selected >= this.item.variants.length) {
      return '';
    }
    return this.varDetail(this.item.variants[this.selected]);
  }

  varDetail(v: MediaVariant): string {
    const i: number = v.label.indexOf(' · ');
    return i > 0 ? v.label.substring(i + 3) : '';
  }

  /** 标签里解析出的码率（Mbps），没有则 0 */
  bitrateOf(label: string): number {
    const m: RegExpMatchArray | null = label.match(/([\d.]+)Mbps/);
    if (m !== null && m.length > 1) {
      const n: number = Number.parseFloat(m[1]);
      return isNaN(n) ? 0 : n;
    }
    return 0;
  }

  /** 文件大小：标签自带体积优先，否则按 码率×时长 估算 */
  sizeOf(label: string, durSec: number): string {
    const m: RegExpMatchArray | null = label.match(/([\d.]+)(GB|MB)/);
    if (m !== null && m.length > 1) {
      return m[0];
    }
    const mbps: number = this.bitrateOf(label);
    if (mbps > 0 && durSec > 0) {
      return Fmt.size(mbps * 1000000 / 8 * durSec);
    }
    return '';
  }

  /** 当前所选画质的估算大小文案，如「约 2.9 GB」 */
  selSizeText(): string {
    if (this.selected < 0 || this.selected >= this.item.variants.length || this.item.durationSec <= 0) {
      return '';
    }
    const s: string = this.sizeOf(this.item.variants[this.selected].label, this.item.durationSec);
    return s.length > 0 ? '约 ' + s : '';
  }

  private sizeFromCache(v: MediaVariant): string {
    const fromLabel: string = this.sizeOf(v.label, this.item.durationSec);
    if (fromLabel.length > 0) {
      return fromLabel;
    }
    const c: string | undefined = this.variantSizeMap[v.url];
    return c !== undefined && c !== null ? c : '';
  }

  /** 画质按钮文案：名称 + 该档体积（探测到后自动补上） */
  varChipText(v: MediaVariant): string {
    const n: string = this.varName(v);
    const s: string = this.sizeFromCache(v);
    return s.length > 0 ? n + ' · ' + s : n;
  }

  varDetailWithSize(): string {
    const d: string = this.varSelDetail();
    let s: string = this.selSizeText();
    if (s.length === 0 && this.selected >= 0 && this.selected < this.item.variants.length) {
      const c: string | undefined = this.variantSizeMap[this.item.variants[this.selected].url];
      if (c !== undefined && c !== null && c.length > 0) {
        s = c;
      }
    }
    if (s.length > 0) {
      return d.length > 0 ? d + ' · ' + s : s;
    }
    return d;
  }

  private setVariantSize(u: string, text: string): void {
    const m: Record<string, string> = {};
    const ks: string[] = Object.keys(this.variantSizeMap);
    for (let i = 0; i < ks.length; i++) {
      m[ks[i]] = this.variantSizeMap[ks[i]];
    }
    m[u] = text;
    this.variantSizeMap = m;
  }

  private probeOneVariant(u: string): void {
    if (u.length < 10 || u.indexOf('.m3u8') >= 0) {
      return;
    }
    if (this.variantSizeMap[u] !== undefined) {
      return;
    }
    const refUrl: string = this.item.referer;
    Http.probeSize(u, UA_IOS, refUrl, '').then((sz: number) => {
      if (sz <= 0) {
        return;
      }
      let still: boolean = false;
      for (let i = 0; i < this.item.variants.length; i++) {
        if (this.item.variants[i].url === u) {
          still = true;
          break;
        }
      }
      if (still) {
        this.setVariantSize(u, Fmt.size(sz));
      }
    });
  }

  /** 预取各档体积，切画质时直接用缓存 */
  private probeAllVariants(): void {
    const lim: number = Math.min(this.item.variants.length, 8);
    for (let i = 0; i < lim; i++) {
      const v: MediaVariant = this.item.variants[i];
      if (this.sizeOf(v.label, this.item.durationSec).length > 0) {
        continue;
      }
      this.probeOneVariant(v.url);
    }
  }

  /** 码率估算不出大小时，探测当前所选资源真实 Content-Length */
  private probeSelectedVariant(): void {
    if (this.selected < 0 || this.selected >= this.item.variants.length) {
      this.variantSize = '';
      return;
    }
    const v: MediaVariant = this.item.variants[this.selected];
    if (this.sizeOf(v.label, this.item.durationSec).length > 0
      || this.variantSizeMap[v.url] !== undefined) {
      this.variantSize = '';
      return;
    }
    const u: string = v.url;
    const idx: number = this.selected;
    const refUrl: string = this.item.referer;
    this.variantSize = '';
    if (u.indexOf('.m3u8') >= 0) {
      return;
    }
    Http.probeSize(u, UA_IOS, refUrl, '').then((sz: number) => {
      if (this.selected === idx && this.item.variants.length > idx
        && this.item.variants[idx].url === u && sz > 0) {
        this.variantSize = Fmt.size(sz);
        this.setVariantSize(u, Fmt.size(sz));
      }
    });
  }

  /** 合集单集按最高画质估算大小 */
  partSizeText(sec: number): string {
    if (this.item.variants.length === 0 || sec <= 0) {
      return '';
    }
    const s: string = this.sizeOf(this.item.variants[0].label, sec);
    return s.length > 0 ? '约 ' + s : '';
  }

  /** 合集已选单集的合计大小估算 */
  colSelSizeText(): string {
    if (this.item.variants.length === 0) {
      return '';
    }
    const mbps: number = this.bitrateOf(this.item.variants[0].label);
    if (mbps <= 0) {
      return '';
    }
    let sec: number = 0;
    for (let i = 0; i < this.item.collection.length; i++) {
      if (i < this.colSel.length && this.colSel[i] && this.item.collection[i].durationSec > 0) {
        sec += this.item.collection[i].durationSec;
      }
    }
    return sec > 0 ? '约 ' + Fmt.size(mbps * 1000000 / 8 * sec) : '';
  }

  /** 4K 单集动辄 2–3 GB，选中或合集按 4K 下载时给个体积提醒 */
  is4KName(n: string): boolean {
    return n.indexOf('4K') >= 0 || n.indexOf('2160') >= 0;
  }

  qualityTip(): string {
    if (this.selected < 0 || this.selected >= this.item.variants.length) {
      return '';
    }
    if (this.is4KName(this.varName(this.item.variants[this.selected]))) {
      return '4K 单集约 2–3 GB，较占存储；空间紧张可改选 1080P';
    }
    return '';
  }

  colQualityTip(): string {
    if (this.item.collection.length <= 1 || this.item.variants.length === 0) {
      return '';
    }
    const n: string = this.varName(this.item.variants[0]);
    if (this.is4KName(n)) {
      return '合集按最高画质 ' + n + ' 下载，单集约 2–3 GB，注意存储空间';
    }
    return '';
  }

  metaLine(): string {
    if (this.item.platform === 'wenku') {
      return '百度文库 · 全部正文 ' + this.item.textContent.length + ' 字';
    }
    let s: string = this.item.author.length > 0 ? '@' + this.item.author : '未知作者';
    if (this.item.variants.length > 1) {
      s = s + ' · ' + this.item.variants.length + ' 个画质';
    }
    if (this.item.images.length > 0 && this.item.videoUrl.length === 0) {
      s = s + ' · 图文 ' + this.item.images.length + ' 张';
    }
    return s;
  }

  failTitle(line: string): string {
    const i: number = line.indexOf('|');
    return i > 0 ? line.substring(0, i) : line;
  }

  failTip(line: string): string {
    const i: number = line.indexOf('|');
    return i > 0 ? line.substring(i + 1) : '';
  }

  async saveText(): Promise<void> {
    if (this.item.textContent.length === 0) {
      return;
    }
    try {
      const base: string = this.item.title.replace(/[\\/:*?"<>|\s]+/g, '_').substring(0, 40);
      const name: string = (base.length > 0 ? base : '百度文库文档') + '.txt';
      const tmp: string = AppStore.filesDir() + '/wenku_export_' + Date.now() + '.txt';
      const f: fs.File = fs.openSync(tmp, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      const content: string = (this.item.title.length > 0 ? this.item.title + '\n\n' : '') + this.item.textContent;
      fs.writeSync(f.fd, content);
      fs.closeSync(f);
      const saved: string = await Exporter.saveAs(tmp, name);
      try {
        fs.unlinkSync(tmp);
      } catch (e) {
      }
      if (saved.length > 0) {
        promptAction.showToast({ message: 'TXT 已保存' });
      }
    } catch (e) {
      promptAction.showToast({ message: '保存失败，请重试' });
    }
  }

  copyErr(): void {
    const data = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, 'imprint parse error: ' + this.errMsg);
    pasteboard.getSystemPasteboard().setData(data);
    promptAction.showToast({ message: '错误信息已复制' });
  }
}
