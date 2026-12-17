'use strict';
/**
 * 推特（X）原生解析：调用公开 fxtwitter 接口，取视频/图片直链
 * 对应鸿蒙版 service/TwitterParser.ets
 */
const HTTP = require('./http');
const { UA_IOS, UA_PC } = HTTP;

function newItem() {
  return {
    platform: 'twitter', platformName: '社交', shareText: '', sourceUrl: '',
    title: '', author: '', cover: '', durationSec: 0, videoUrl: '', audioUrl: '',
    images: [], variants: [], noWatermark: true, referer: 'https://x.com/',
    createdAt: Date.now(), rawHint: '', collectionTitle: '', collection: []
  };
}

function grab(text, pattern) {
  const m = new RegExp(pattern).exec(String(text || ''));
  return m && m.length > 1 ? m[1] : '';
}
function host(url) {
  const m = /https?:\/\/([^/?#]+)/.exec(String(url || ''));
  return m ? m[1].toLowerCase() : '';
}
function unescape(text) {
  return String(text || '').replace(/\\u002F/g, '/').replace(/\\u0026/g, '&').replace(/\\\//g, '/');
}
async function tweetId(url) {
  let id = grab(url, '/(?:status|statuses)/([0-9]{5,25})');
  if (id) return id;
  const h = host(url).split(':')[0];
  if (h === 't.co') {
    try {
      const r = await HTTP.getText(url, UA_IOS, 'https://x.com/', '');
      const body = unescape(r.body);
      id = grab(body, '/(?:status|statuses)/([0-9]{5,25})');
      if (!id) id = grab(body, 'status%2F([0-9]{5,25})');
    } catch (e) { id = ''; }
  }
  return id;
}
function dimsFromUrl(url) {
  const m = /\/([0-9]{2,4})x([0-9]{2,4})\//.exec(String(url || ''));
  if (m) {
    const w = parseInt(m[1], 10), h = parseInt(m[2], 10);
    if (!Number.isNaN(w) && !Number.isNaN(h)) return [w, h];
  }
  return [];
}
function shortSide(w, h) {
  if (w <= 0 && h <= 0) return 0;
  if (w <= 0) return h;
  if (h <= 0) return w;
  return Math.min(w, h);
}
function gearName(short) {
  if (short >= 2160) return '4K';
  if (short >= 1440) return '2K';
  if (short >= 1080) return '1080P';
  if (short >= 720) return '720P';
  if (short >= 480) return '480P';
  if (short >= 360) return '360P';
  return short > 0 ? (short + 'P') : '视频直链';
}
function videoScore(v) {
  return (v && v.width ? v.width : 0) * (v && v.height ? v.height : 0);
}

class TwitterParser {
  static async parse(url) {
    const id = await tweetId(url);
    if (!id) throw new Error('没有识别到推文链接，请复制 x.com 或 twitter.com 的推文分享链接');
    const api = 'https://api.fxtwitter.com/status/' + id;
    const headers = {
      'User-Agent': UA_PC,
      'Accept': 'application/json,text/plain,*/*',
      'Referer': 'https://x.com/'
    };
    let resp = null;
    try {
      resp = await HTTP.getTextH(api, headers, 15000);
    } catch (e) {
      throw new Error('推特接口连接失败，请检查网络后重试');
    }
    if (!resp || !resp.ok) {
      const code = resp ? resp.code : 0;
      if (code === 404) throw new Error('推文不存在或已删除');
      if (code === 401 || code === 403) throw new Error('推文受保护或需要登录，暂无法直接解析');
      if (code === 429) throw new Error('请求过于频繁，请稍后重试');
      throw new Error('推特解析接口暂时不可用（HTTP ' + code + '）');
    }
    let root;
    try { root = JSON.parse(resp.body); } catch (e) { throw new Error('推特解析接口返回异常，请稍后重试'); }
    const code2 = root && root.code !== undefined && root.code !== null ? root.code : 200;
    if (code2 === 404) throw new Error('推文不存在或已删除');
    if (code2 === 401 || code2 === 403) throw new Error('推文受保护或需要登录，暂无法直接解析');
    if (code2 !== 200) throw new Error('推特解析接口返回异常（code ' + code2 + '），请稍后重试');
    const tweet = root && root.tweet;
    if (!tweet) throw new Error('推文不存在或已删除');
    const author = tweet.author || {};
    const authorName = author.name || '';
    const screenName = author.screen_name || '';
    const avatar = author.avatar_url || '';
    let title = String(tweet.text || '').replace(/\s+/g, ' ').trim();
    if (title.length > 100) title = title.slice(0, 100);
    if (!title) title = authorName || 'X 推文';
    let authorText = authorName;
    if (screenName) authorText = authorName ? (authorName + ' (@' + screenName + ')') : ('@' + screenName);

    const media = tweet.media || {};
    const videos = media.videos || [];
    const photos = media.photos || [];
    const item = newItem();
    item.title = title;
    item.author = authorText;
    item.cover = avatar;
    item.sourceUrl = url;

    if (videos.length > 0) {
      let pick = videos[0];
      let bestScore = videoScore(pick);
      for (let i = 1; i < videos.length; i++) {
        const sc = videoScore(videos[i]);
        if (sc > bestScore) { bestScore = sc; pick = videos[i]; }
      }
      const thumb = pick.thumbnail_url || '';
      if (thumb) item.cover = thumb;
      const dur = pick.duration || 0;
      if (dur > 0) item.durationSec = Math.round(dur);

      const got = [];
      const seen = new Set();
      const pushVariant = (rawUrl, bitrate, w, h) => {
        if (!rawUrl || rawUrl.length < 10 || seen.has(rawUrl)) return;
        const low = rawUrl.toLowerCase();
        if (low.indexOf('.m3u8') >= 0 || low.indexOf('mpegurl') >= 0) return;
        seen.add(rawUrl);
        const dims = dimsFromUrl(rawUrl);
        got.push({
          url: rawUrl, bitrate: bitrate || 0,
          width: w > 0 ? w : (dims.length > 1 ? dims[0] : 0),
          height: h > 0 ? h : (dims.length > 1 ? dims[1] : 0)
        });
      };
      for (const f of (pick.formats || [])) pushVariant(f.url || '', f.bitrate || 0, f.width || 0, f.height || 0);
      for (const v0 of (pick.variants || [])) pushVariant(v0.url || '', v0.bitrate || 0, 0, 0);
      const mainUrl = pick.url || '';
      if (mainUrl.length >= 10 && mainUrl.toLowerCase().indexOf('.m3u8') < 0 && !seen.has(mainUrl)) {
        seen.add(mainUrl);
        const dims = dimsFromUrl(mainUrl);
        got.push({
          url: mainUrl, bitrate: 0,
          width: pick.width > 0 ? pick.width : (dims.length > 1 ? dims[0] : 0),
          height: pick.height > 0 ? pick.height : (dims.length > 1 ? dims[1] : 0)
        });
      }
      got.sort((a, b) => {
        const ha = shortSide(a.width, a.height), hb = shortSide(b.width, b.height);
        if (hb !== ha) return hb - ha;
        return b.bitrate - a.bitrate;
      });
      for (const g of got) {
        const ss = shortSide(g.width, g.height);
        let lb = gearName(ss);
        if (g.width > 0 && g.height > 0) lb += ' · ' + g.width + '×' + g.height;
        if (g.bitrate > 0) lb += ' · ' + (Math.round(g.bitrate / 1048576 * 10) / 10) + 'Mbps';
        item.variants.push({ label: lb, url: g.url });
      }
      if (item.variants.length === 0) {
        if (mainUrl.length >= 10) {
          item.variants.push({ label: '视频直链', url: mainUrl });
        } else {
          throw new Error('该推文没有可下载的视频或图片');
        }
      }
      item.videoUrl = item.variants[0].url;
      item.noWatermark = true;
      return item;
    }

    if (photos.length > 0) {
      const imgs = [];
      for (const p of photos) {
        const u = p.url || '';
        if (u.length >= 10 && imgs.indexOf(u) < 0) imgs.push(u);
      }
      if (imgs.length === 0) throw new Error('该推文没有可下载的视频或图片');
      item.images = imgs;
      if (!avatar) item.cover = imgs[0];
      return item;
    }
    throw new Error('该推文没有可下载的视频或图片');
  }
}

module.exports = { TwitterParser };