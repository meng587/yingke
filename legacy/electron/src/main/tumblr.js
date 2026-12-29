'use strict';
/**
 * Tumblr 原生解析：读取公开帖子页面，解析视频（iframe hdUrl/sdUrl、og:video、<video>）
 * 或图文帖图片列表。对应鸿蒙版 service/TumblrParser.ets
 */
const HTTP = require('./http');

function newItem() {
  return {
    platform: 'tumblr', platformName: '社交', shareText: '', sourceUrl: '',
    title: '', author: '', cover: '', durationSec: 0, videoUrl: '', audioUrl: '',
    images: [], variants: [], noWatermark: true, referer: 'https://www.tumblr.com/',
    createdAt: Date.now(), rawHint: '', collectionTitle: '', collection: []
  };
}

function clean(text) {
  return String(text || '').replace(/\\u002F/g, '/').replace(/\\u0026/g, '&')
    .replace(/&amp;/g, '&').replace(/\\\//g, '/');
}
function unescape(text) {
  return String(text || '').replace(/\\u002F/g, '/').replace(/\\u0026/g, '&')
    .replace(/&amp;/g, '&').replace(/&quot;/g, '"')
    .replace(/&#0*39;/g, "'").replace(/&#x0*27;/gi, "'")
    .replace(/&apos;/g, "'").replace(/&nbsp;/g, ' ')
    .replace(/\\\//g, '/');
}
function normUrl(raw) {
  let u = String(raw || '').trim();
  if (u.startsWith('//')) u = 'https:' + u;
  if (u.startsWith('http://')) u = 'https://' + u.slice(7);
  return u;
}
function host(url) {
  const m = /https?:\/\/([^/?#]+)/.exec(String(url || ''));
  return m ? m[1].toLowerCase() : '';
}
function grab(text, pattern) {
  const m = new RegExp(pattern).exec(String(text || ''));
  return m && m.length > 1 ? m[1] : '';
}
function allMatches(text, pattern) {
  const out = [];
  const re = new RegExp(pattern, 'g');
  let m, guard = 0;
  while ((m = re.exec(String(text || ''))) !== null && out.length < 60 && guard < 300) {
    guard++;
    if (m.length > 0) out.push(m[0]);
  }
  return out;
}
function attrValue(tag, name) {
  const esc = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const m = new RegExp('(?:^|[\\s])' + esc + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')').exec(String(tag || ''));
  if (m) {
    if (m[1] !== undefined && m[1] !== null) return m[1];
    if (m[2] !== undefined && m[2] !== null) return m[2];
  }
  return '';
}
function meta(html, key) {
  const esc = key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  let m = new RegExp('<meta\\b[^>]*(?:property|name|itemprop)=["\']' + esc + '["\'][^>]*>').exec(html);
  if (m) {
    const c = attrValue(m[0], 'content');
    if (c) return unescape(c);
  }
  m = new RegExp('<meta\\b[^>]*content=["\']([^"\']*)["\'][^>]*(?:property|name|itemprop)=["\']' + esc + '["\']').exec(html);
  if (m) return unescape(m[1]);
  return '';
}
function titleTag(html) {
  const m = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(String(html || ''));
  if (m) {
    return m[1].replace(/\s*\|\s*Tumblr\s*$/i, '').replace(/\s+on Tumblr\s*$/i, '');
  }
  return '';
}
function textOf(raw) {
  return unescape(String(raw || '').replace(/<[^>]+>/g, ' ')).replace(/\s+/g, ' ').trim();
}
function parseIntSafe(raw) {
  const m = /([0-9]+)/.exec(String(raw || ''));
  if (!m) return 0;
  const n = parseInt(m[1], 10);
  return Number.isNaN(n) ? 0 : n;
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
/** 从 Tumblr CDN 路径的 /s720/ 这类尺寸段推断清晰度 */
function urlGear(url) {
  const m = /\/s(\d{2,4})\//.exec(String(url || ''));
  if (!m) return 0;
  const n = parseInt(m[1], 10);
  return Number.isNaN(n) ? 0 : n;
}
/** 归一化帖子页地址；支持 blog.tumblr.com/post/id、自定义域名/post/id、tumblr.com/blog/id */
function postUrl(url) {
  const u = String(url || '').trim();
  let m = /^https?:\/\/([^/?#]+)\/post\/([0-9]{5,})/i.exec(u);
  if (m) return 'https://' + m[1].toLowerCase() + '/post/' + m[2];
  m = /^https?:\/\/(?:www\.)?tumblr\.com\/([a-z0-9-]+)\/(?:post\/)?([0-9]{5,})/i.exec(u);
  if (m) {
    const b = m[1].toLowerCase();
    if (b !== 'dashboard' && b !== 'explore' && b !== 'search' && b !== 'tagged') {
      return 'https://' + b + '.tumblr.com/post/' + m[2];
    }
  }
  return '';
}
function blogId(url) {
  const u = String(url || '').trim();
  let m = /^https?:\/\/([^/?#]+)\/(?:post|video)\/([0-9]{5,})/i.exec(u);
  if (m) {
    const h = m[1].toLowerCase();
    let name = h;
    if (h.endsWith('.tumblr.com')) name = h.slice(0, -11);
    else {
      const parts = h.split('.');
      name = parts.length >= 3 ? parts[parts.length - 2] : parts[0];
    }
    if (name && name !== 'www') return [name, m[2]];
  }
  m = /^https?:\/\/(?:www\.)?tumblr\.com\/([a-z0-9-]+)\/(?:post\/)?([0-9]{5,})/i.exec(u);
  if (m) {
    const b = m[1].toLowerCase();
    if (b !== 'dashboard' && b !== 'explore' && b !== 'search' && b !== 'tagged') return [b, m[2]];
  }
  return ['', ''];
}

class TumblrParser {
  static async parse(url) {
    const target = clean(url);
    let blog = '';
    let id = '';
    let pageUrl = '';
    const directUrl = postUrl(target);
    const direct = blogId(target);
    blog = direct[0];
    id = direct[1];
    if (directUrl && id && blog) {
      pageUrl = directUrl;
    } else if (host(target).indexOf('tmblr.co') >= 0) {
      let shortBody = '';
      try {
        const sr = await HTTP.getText(target, 'WhatsApp/2.0', 'https://www.tumblr.com/', '');
        shortBody = sr.body;
      } catch (e) { shortBody = ''; }
      const canon = grab(shortBody, 'rel=["\']canonical["\'][^>]+href=["\']([^"\']+)["\']');
      const canon2 = canon || grab(shortBody, 'href=["\']([^"\']*tumblr\\.com/(?:post|[A-Za-z0-9_-]+)/[0-9]{5,}[^"\']*)["\']');
      const canonClean = clean(canon2);
      const got = blogId(canonClean);
      blog = got[0];
      id = got[1];
      const canonPost = postUrl(canonClean);
      if (blog && id && canonPost) pageUrl = canonPost;
    }
    if (!blog || !id || !pageUrl) {
      throw new Error('没有识别到 Tumblr 帖子链接，请复制 xxx.tumblr.com/post/数字 的帖子链接');
    }

    const headers = {
      'User-Agent': 'WhatsApp/2.0',
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Referer': 'https://www.tumblr.com/'
    };
    let resp = null;
    try {
      resp = await HTTP.getTextH(pageUrl, headers, 20000);
    } catch (e) {
      throw new Error('Tumblr 连接失败，请检查网络或开启代理后重试');
    }
    if (!resp || !resp.ok) {
      const code = resp ? resp.code : 0;
      if (code === 404 || code === 410) throw new Error('Tumblr 帖子不存在或已删除');
      if (code === 401 || code === 403) throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');
      if (code === 429) throw new Error('请求过于频繁，请稍后重试');
      throw new Error('Tumblr 页面暂时无法访问（HTTP ' + code + '）');
    }

    let html = clean(resp.body);
    let low = html.toLowerCase();
    let restricted = html.length < 200 ||
      (low.indexOf('login_required') >= 0 && low.indexOf('og:video') < 0 && low.indexOf('og:image') < 0);
    const noMediaMark = low.indexOf('og:video') < 0 && low.indexOf('og:image') < 0 &&
      low.indexOf('media.tumblr.com') < 0 && low.indexOf('amp-video') < 0;
    if (restricted || noMediaMark) {
      try {
        const ar = await HTTP.getTextH(pageUrl + '/amp', headers, 15000);
        if (ar.ok && ar.body.length >= 200) {
          const ah = clean(ar.body);
          const al = ah.toLowerCase();
          if (al.indexOf('og:video') >= 0 || al.indexOf('og:image') >= 0 ||
            al.indexOf('media.tumblr.com') >= 0 || al.indexOf('amp-video') >= 0) {
            html = ah;
            low = al;
            restricted = false;
          }
        }
      } catch (e) { /* keep original judgment */ }
    }
    if (restricted) throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');

    const titleRaw = meta(html, 'og:title');
    let title = titleRaw || titleTag(html);
    title = textOf(title);
    if (title.length > 100) title = title.slice(0, 100);
    if (!title) title = blog + ' · Tumblr';
    let cover = normUrl(meta(html, 'og:image'));
    if (!cover) cover = normUrl(meta(html, 'og:image:secure_url'));
    if (!cover) cover = normUrl(meta(html, 'twitter:image'));
    const authorName = meta(html, 'og:site_name');
    let author = authorName ? textOf(authorName) : blog;
    if (author.toLowerCase() === 'tumblr' || !author) author = blog;

    const item = newItem();
    item.title = title;
    item.author = author;
    item.cover = cover;
    item.referer = pageUrl;
    item.sourceUrl = url;

    const variants = [];
    const seen = new Set();
    let durationSec = 0;
    const addVideo = (raw, label) => {
      const u = normUrl(unescape(raw));
      if (u.length < 10 || seen.has(u)) return;
      const ul = u.toLowerCase();
      if (ul.indexOf('.m3u8') >= 0 || ul.indexOf('mpegurl') >= 0) return;
      if (ul.indexOf('.mp4') < 0 && ul.indexOf('.webm') < 0 && ul.indexOf('.mov') < 0 &&
        ul.indexOf('/video_file/') < 0 && ul.indexOf('media.tumblr.com') < 0) return;
      seen.add(u);
      variants.push({ url: u, label: label });
    };

    let iframeUrl = grab(html, 'src=["\'](https?://(?:www\\.)?tumblr\\.com/video/[^"\']+)["\']');
    if (!iframeUrl) iframeUrl = grab(html, 'src=["\'](https?://va\\.media\\.tumblr\\.com/video_file/[^"\']+)["\']');
    iframeUrl = unescape(iframeUrl);
    if (iframeUrl.length > 10) {
      let iframeHtml = '';
      try {
        const ir = await HTTP.getTextH(normUrl(iframeUrl), headers, 15000);
        if (ir.ok) iframeHtml = clean(ir.body);
      } catch (e) { iframeHtml = ''; }
      if (iframeHtml) {
        const optStr = unescape(attrValue(iframeHtml, 'data-crt-options'));
        if (optStr) {
          let opt = {};
          try { opt = JSON.parse(optStr); } catch (e) { opt = {}; }
          const hd = opt.hdUrl || '';
          const sd = opt.sdUrl || '';
          const dur = opt.duration || 0;
          if (dur > 0) durationSec = Math.round(dur);
          // 最高清排第一，结果页默认选中的就是高清档
          addVideo(hd, '高清');
          addVideo(sd, '标清');
        }
        if (!optStr) {
          addVideo(grab(iframeHtml, '<video[^>]+src=["\']([^"\']+)["\']'), '视频直链');
        }
        addVideo(grab(iframeHtml, '<source[^>]+src=["\']([^"\']+)["\']'), '标清');
      }
    }

    addVideo(meta(html, 'og:video'), '视频直链');
    addVideo(meta(html, 'og:video:secure_url'), '视频直链');
    addVideo(meta(html, 'og:video:url'), '视频直链');
    addVideo(grab(html, '<amp-video[^>]+src=["\']([^"\']+)["\']'), '视频直链');
    addVideo(grab(html, '<video[^>]+(?:data-source|src)=["\']([^"\']+)["\']'), '视频直链');
    addVideo(grab(html, '<source[^>]+src=["\']([^"\']+)["\']'), '视频直链');
    // 页面 JSON 里常同时带原文件与 /s720/ 转码地址（CDN 主机可能是 64.media.tumblr.com 等数字子域）
    const cdnVideos = allMatches(html, 'https?://(?:[a-z0-9-]+\\.)*media\\.tumblr\\.com/[^"\'<>\\s]+?\\.(?:mp4|webm|mov)(?:\\?[^"\'<>\\s]*)?');
    for (let i = 0; i < cdnVideos.length && variants.length < 6; i++) addVideo(cdnVideos[i], '视频直链');

    if (variants.length > 0) {
      const vw = parseIntSafe(meta(html, 'og:video:width'));
      const vh = parseIntSafe(meta(html, 'og:video:height'));
      if (variants.length > 1) {
        // 多档直链补探真实分辨率，按清晰度从高到低排，并把“视频直链”改成 720P · 720×1280 这类标签
        const n = Math.min(6, variants.length);
        const dims = await Promise.all(variants.slice(0, n).map((v) =>
          v.url.indexOf('.m3u8') >= 0 || /\d{3,4}[Pp]/.test(v.label || '')
            ? Promise.resolve('')
            : HTTP.probeDims(v.url, 'WhatsApp/2.0', pageUrl, '').catch(() => '')
        ));
        const out = [];
        const ranks = [];
        for (let i = 0; i < n; i++) {
          const v = variants[i];
          const d = dims[i] || '';
          let rank = 0;
          if (d.indexOf('×') > 0) {
            const parts = d.split('×');
            const w = parseInt(parts[0], 10) || 0;
            const h = parseInt(parts[1], 10) || 0;
            if (w > 0 && h > 0) {
              rank = w * h;
              v.label = gearName(Math.min(w, h)) + ' · ' + d;
            }
          }
          if (!rank) {
            const g = urlGear(v.url);
            if (g > 0) {
              rank = g * 1000;
              v.label = gearName(g);
            } else if (!v.label || v.label === '视频直链') {
              v.label = '标清';
            }
          }
          out.push(v);
          ranks.push(rank);
        }
        for (let i = 0; i < out.length; i++) {
          for (let j = i + 1; j < out.length; j++) {
            if (ranks[j] > ranks[i]) {
              const tv = out[i]; out[i] = out[j]; out[j] = tv;
              const tr = ranks[i]; ranks[i] = ranks[j]; ranks[j] = tr;
            }
          }
        }
        variants.splice(0, variants.length, ...out);
      }
      for (const v of variants) {
        let lb = v.label;
        if (variants.length === 1 && vw > 0 && vh > 0) lb = gearName(Math.min(vw, vh)) + ' · ' + vw + '×' + vh;
        item.variants.push({ label: lb, url: v.url });
      }
      item.videoUrl = item.variants[0].url;
      if (!cover) cover = normUrl(meta(html, 'og:image'));
      if (durationSec > 0) item.durationSec = durationSec;
      item.noWatermark = true;
      return item;
    }

    const images = [];
    const imgSeen = new Set();
    const addImage = (raw) => {
      const u = normUrl(unescape(raw));
      if (u.length < 12) return;
      const ul = u.toLowerCase();
      if (ul.indexOf('media.tumblr.com') < 0 && ul.indexOf('assets.tumblr.com') < 0) return;
      if (ul.indexOf('.jpg') < 0 && ul.indexOf('.jpeg') < 0 && ul.indexOf('.png') < 0 &&
        ul.indexOf('.webp') < 0 && ul.indexOf('.gif') < 0) return;
      if (ul.indexOf('avatar') >= 0 || ul.indexOf('sprite') >= 0 || ul.indexOf('favicon') >= 0 ||
        ul.indexOf('logo') >= 0 || ul.indexOf('icon') >= 0) return;
      const key = ul.replace(/_(\d+|raw|original|master|small|large)\.(jpg|jpeg|png|webp|gif)$/, '.$2').split('?')[0];
      if (imgSeen.has(key)) return;
      imgSeen.add(key);
      images.push(u);
    };
    addImage(meta(html, 'og:image'));
    addImage(meta(html, 'og:image:secure_url'));
    addImage(meta(html, 'twitter:image'));
    const imgRe = /<img\b[^>]*>/g;
    let im, guard = 0;
    while ((im = imgRe.exec(html)) !== null && images.length < 30 && guard < 300) {
      guard++;
      const tag = im[0];
      const src = attrValue(tag, 'data-src');
      if (src) addImage(src);
      const src2 = attrValue(tag, 'src');
      if (src2) addImage(src2);
    }
    for (const raw of allMatches(html, 'https?://(?:[0-9]+\\.)?media\\.tumblr\\.com/[^"\'<>\\s]+?\\.(?:jpe?g|png|webp|gif)')) {
      if (images.length >= 30) break;
      addImage(raw);
    }
    if (images.length === 0) {
      if (low.indexOf('login_required') >= 0 || low.indexOf('safe-mode') >= 0 || low.indexOf('blog/view') >= 0) {
        throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');
      }
      throw new Error('未在该 Tumblr 帖子中找到可下载的视频或图片');
    }
    item.images = images;
    if (!item.cover) item.cover = images[0];
    return item;
  }
}

module.exports = { TumblrParser };