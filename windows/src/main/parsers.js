'use strict';
/**
 * 平台解析器（Node 版）
 * 对应鸿蒙版 service/Parser.ets + XiguaParser.ets + CsdnParser.ets
 */
const crypto = require('crypto');
const HTTP = require('./http');
const YtNative = require('./ytnative');
const { UA_IOS, UA_ANDROID, UA_PC } = HTTP;
const { TwitterParser } = require('./twitter');
const { TumblrParser } = require('./tumblr');

/* ---------------- 文本工具 ---------------- */
class TextKit {
  static unescape(text) {
    return String(text || '')
      .replace(/\\u002F/g, '/')
      .replace(/\\u0026/g, '&')
      .replace(/\\u003D/g, '=')
      .replace(/\\u003F/g, '?')
      .replace(/\\\//g, '/')
      .replace(/\\"/g, '"')
      .replace(/&amp;/g, '&')
      .replace(/&#x2F;/gi, '/')
      .replace(/&#x2f;/g, '/')
      .replace(/&quot;/g, '"')
      .replace(/&#39;/g, '\'')
      .replace(/&#x27;/gi, '\'')
      .replace(/&#x3D;/gi, '=')
      .replace(/&#x3F;/gi, '?')
      .replace(/&#x26;/gi, '&')
      .replace(/&#x2B;/gi, '+')
      .replace(/&nbsp;/g, ' ')
      .replace(/&lt;/g, '<')
      .replace(/&gt;/g, '>');
  }
  static cleanTitle(t) {
    return TextKit.unescape(t).replace(/\s+/g, ' ').trim();
  }
  static grab(text, pattern) {
    const m = new RegExp(pattern).exec(String(text || ''));
    return m && m.length > 1 ? m[1] : '';
  }
  static grabAll(text, pattern) {
    const out = [];
    const re = new RegExp(pattern, 'g');
    let m;
    while ((m = re.exec(String(text || ''))) !== null) {
      if (m.length > 1 && m[1] && out.indexOf(m[1]) < 0) out.push(m[1]);
    }
    return out;
  }
  static cleanUrl(u) {
    let s = u;
    while (s.length > 0) {
      const c = s.charAt(s.length - 1);
      if (')]}.,;!?\'"'.indexOf(c) >= 0) s = s.slice(0, -1);
      else break;
    }
    return s;
  }
  static isPlatformHost(url) {
    const h = TextKit.host(url);
    if (!h) return false;
    const keys = ['douyin', 'iesdouyin', 'xhslink', 'xiaohongshu', 'kuaishou', 'chenzhongtech',
      'gifshow', 'b23.tv', 'bilibili', 'youtube', 'youtu.be', 'weibo', 't.cn', 'ixigua', 'xigua', 'acfun',
      'tiktok', 'instagram', 'instagr.am', 'facebook', 'fb.watch', 'vimeo', 'zhihu', 'haokan.baidu',
      'toutiao', 'csdn', 'pipix', 'qq.com', 'wetv', 'v.qq.com'];
    return keys.some((k) => h.indexOf(k) >= 0);
  }
  static firstUrl(text) {
    const src = String(text || '');
    const re = /https?:\/\/[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+/g;
    let m;
    let first = '';
    while ((m = re.exec(src)) !== null) {
      const u = TextKit.cleanUrl(m[0]);
      if (!first) first = u;
      if (TextKit.isPlatformHost(u)) return u;
    }
    if (first) return first;
    // 分享口令偶尔没有协议头（如「复制 v.douyin.com/xxxx/」），按常见平台域名补齐
    const bare = /(?:v\.douyin\.com|www\.douyin\.com|xhslink\.com|www\.xiaohongshu\.com|v\.kuaishou\.com|www\.kuaishou\.com|b23\.tv|www\.bilibili\.com|m\.weibo\.cn|weibo\.com|t\.cn|www\.ixigua\.com|m\.ixigua\.com|youtu\.be|www\.youtube\.com|m\.toutiao\.com|www\.toutiao\.com|haokan\.baidu\.com|www\.acfun\.cn|www\.vimeo\.com|www\.tiktok\.com|www\.instagram\.com)[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*/.exec(src);
    return bare ? TextKit.cleanUrl('https://' + bare[0]) : '';
  }
  static allUrls(text) {
    const src = String(text || '');
    const out = [];
    const re = /https?:\/\/[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+/g;
    let m;
    while ((m = re.exec(src)) !== null) {
      const u = TextKit.cleanUrl(m[0]);
      if (u.length > 10 && out.indexOf(u) < 0) out.push(u);
    }
    if (out.length === 0) {
      const one = TextKit.firstUrl(src);
      if (one.length > 10) out.push(one);
    }
    return out;
  }
  static host(url) {
    const m = /https?:\/\/([^/?#]+)/.exec(String(url || ''));
    return m ? m[1].toLowerCase() : '';
  }
  static encode(s) { return encodeURIComponent(s); }
}

/* ---------------- 工具 ---------------- */
function newItem(platform) {
  return {
    platform: platform || 'generic',
    platformName: Parser.platformName(platform || 'generic'),
    shareText: '',
    sourceUrl: '',
    title: '',
    author: '',
    cover: '',
    durationSec: 0,
    videoUrl: '',
    audioUrl: '',
    images: [],
    variants: [],
    noWatermark: true,
    referer: 'https://www.douyin.com/',
    createdAt: Date.now(),
    rawHint: '',
    collectionTitle: '',
    collection: []
  };
}
function mkVariant(label, url, extras) {
  const v = { label, url };
  if (extras && typeof extras === 'object') {
    if (Array.isArray(extras.backups) && extras.backups.length) v.backups = extras.backups;
    if (extras.isDash) v.isDash = true;
    if (extras.audioUrl) v.audioUrl = extras.audioUrl;
    if (Array.isArray(extras.audioBackups) && extras.audioBackups.length) v.audioBackups = extras.audioBackups;
    if (extras.height) v.height = extras.height;
    if (extras.bandwidth) v.bandwidth = extras.bandwidth;
  }
  return v;
}

function gearName(short) {
  if (short >= 2000) return '4K 2160P';
  if (short >= 1400) return '2K 1440P';
  if (short >= 1000) return '1080P';
  if (short >= 700) return '720P';
  if (short >= 520) return '540P';
  if (short >= 400) return '360P';
  return short > 0 ? (short + 'P') : '原画';
}

function gearLabel(short, w, h, size) {
  let out = gearName(short);
  if (w > 0 && h > 0) out += ' · ' + w + '×' + h;
  if (size > 0) out += ' · ' + (Math.round(size / 1048576 * 10) / 10) + 'MB';
  return out;
}

/* ---------------- 主解析器 ---------------- */
class Parser {
  static detect(url) {
    const bare = String(url || '').toLowerCase().split('#')[0].split('?')[0];
    if (/\.(mp4|m3u8|m4v|mov|webm|flv)$/.test(bare)) return 'direct';
    const h = TextKit.host(url);
    if (h.indexOf('douyin') >= 0) return 'douyin';
    if (h.indexOf('xhslink') >= 0 || h.indexOf('xiaohongshu') >= 0) return 'xhs';
    if (h.indexOf('kuaishou') >= 0 || h.indexOf('chenzhongtech') >= 0 || h.indexOf('gifshow') >= 0) return 'kuaishou';
    if (h.indexOf('bilibili') >= 0 || h.indexOf('b23.tv') >= 0) return 'bilibili';
    if (h.indexOf('youtube.com') >= 0 || h.indexOf('youtu.be') >= 0 || h.indexOf('youtube-nocookie') >= 0) return 'youtube';
    if (h.indexOf('weibo') >= 0 || h.indexOf('t.cn') >= 0) return 'weibo';
    if (h.indexOf('ixigua') >= 0 || h.indexOf('xigua') >= 0) return 'xigua';
    if (h.indexOf('pipix') >= 0) return 'pipix';
    if (h.indexOf('acfun.cn') >= 0) return 'acfun';
    if (h.indexOf('tiktok.com') >= 0) return 'tiktok';
    if (h.indexOf('instagram.com') >= 0 || h.indexOf('instagr.am') >= 0) return 'instagram';
    if (h.indexOf('facebook.com') >= 0 || h.indexOf('fb.watch') >= 0 || h.indexOf('fb.com') >= 0) return 'facebook';
    if (h.indexOf('vimeo.com') >= 0) return 'vimeo';
    if (h.indexOf('zhihu.com') >= 0) return 'zhihu';
    if (h.indexOf('haokan.baidu.com') >= 0) return 'haokan';
    if (h.indexOf('v.qq.com') >= 0) return 'tencent';
    if (h.indexOf('edu.csdn.net') >= 0) return 'csdn';
    if (h.indexOf('51cto.com') >= 0) return '51cto';
    const h0 = h.split(':')[0];
    if (h0 === 'x.com' || h0 === 'www.x.com' || h0 === 'mobile.x.com' ||
      h0 === 'twitter.com' || h0 === 'www.twitter.com' || h0 === 'mobile.twitter.com' ||
      h0 === 'm.twitter.com' || h0 === 't.co' ||
      h0 === 'fxtwitter.com' || h0 === 'www.fxtwitter.com' ||
      h0 === 'vxtwitter.com' || h0 === 'www.vxtwitter.com' ||
      h0 === 'fixupx.com' || h0 === 'www.fixupx.com') return 'twitter';
    const lowHost = h0.length > 11 ? h0.slice(h0.length - 11) : h0;
    if (h0 === 'tumblr.com' || h0 === 'www.tumblr.com' || h0 === 'tmblr.co' || lowHost === '.tumblr.com') return 'tumblr';
    if (h.indexOf('mp.weixin.qq.com') >= 0) return 'wechat';
    if (h.indexOf('mgtv.com') >= 0) return 'mgtv';
    if (h.indexOf('youku.com') >= 0) return 'youku';
    if (h.indexOf('iqiyi.com') >= 0) return 'iqiyi';
    if (h.indexOf('sohu.com') >= 0) return 'sohu';
    if (h.indexOf('ifeng.com') >= 0) return 'ifeng';
    if (h.indexOf('v.163.com') >= 0) return 'netease';
    if (h.indexOf('thepaper.cn') >= 0) return 'thepaper';
    if (h.indexOf('pearvideo.com') >= 0) return 'pear';
    if (h.indexOf('toutiao.com') >= 0) return 'toutiao';
    return 'generic';
  }

  static platformName(key) {
    if (key === 'direct') return '直链';
    if (key === 'douyin' || key === 'kuaishou') return '短视频';
    if (key === 'xhs') return '图文';
    if (key === 'bilibili') return '中长视频';
    if (key === 'youtube') return '长视频';
    if (key === 'weibo') return '社交';
    if (key === 'xigua') return '中视频';
    if (key === 'pipix') return '短视频';
    if (key === 'acfun' || key === 'vimeo') return '中长视频';
    if (key === 'tiktok' || key === 'instagram' || key === 'facebook') return '社交';
    if (key === 'zhihu' || key === 'haokan' || key === 'tencent') return '视频';
    if (key === 'mgtv' || key === 'youku' || key === 'iqiyi' || key === 'sohu') return '中长视频';
    if (key === 'ifeng' || key === 'netease' || key === 'thepaper' || key === 'pear' ||
      key === 'wechat' || key === 'toutiao') return '视频';
    if (key === 'csdn' || key === '51cto') return '课程';
    if (key === 'twitter' || key === 'tumblr') return '社交';
    return '通用';
  }

  /** 平台中文品牌名，用于错误提示 */
  static platformZh(key) {
    const m = {
      direct: '视频直链', douyin: '抖音', xhs: '小红书', kuaishou: '快手', bilibili: 'B 站',
      youtube: 'YouTube', weibo: '微博', xigua: '西瓜视频', pipix: '皮皮虾', acfun: 'AcFun',
      tiktok: 'TikTok', instagram: 'Instagram', facebook: 'Facebook', vimeo: 'Vimeo', zhihu: '知乎',
      haokan: '好看视频', tencent: '腾讯视频', csdn: 'CSDN', '51cto': '51CTO', twitter: '推特',
      tumblr: 'Tumblr', wechat: '微信公众号', mgtv: '芒果TV', youku: '优酷', iqiyi: '爱奇艺',
      sohu: '搜狐视频', ifeng: '凤凰视频', netease: '网易视频', thepaper: '澎湃视频', pear: '梨视频',
      toutiao: '今日头条'
    };
    return m[key] || '该链接';
  }

  /** 是否属于可自动重试一次的临时性错误（超时/断网等） */
  static isTransient(raw) {
    const m = String(raw === undefined || raw === null ? '' : raw).toLowerCase();
    return m.indexOf('timeout') >= 0 || m.indexOf('timed out') >= 0 || m.indexOf('超时') >= 0 ||
      m.indexOf('econnreset') >= 0 || m.indexOf('enotfound') >= 0 || m.indexOf('econnrefused') >= 0 ||
      m.indexOf('network') >= 0 || m.indexOf('socket') >= 0 || m.indexOf('failed to connect') >= 0 ||
      m.indexOf('连接失败') >= 0;
  }

  /** 把原始错误归类，用于诊断记录与登录态失效提示 */
  static classifyError(platform, msg) {
    const low = String(msg === undefined || msg === null ? '' : msg).toLowerCase();
    if (low.indexOf('时间') >= 0 || low.indexOf('timeout') >= 0 || low.indexOf('超时') >= 0 ||
      low.indexOf('network') >= 0 || low.indexOf('网络') >= 0 || low.indexOf('econn') >= 0 ||
      low.indexOf('abort') >= 0 || low.indexOf('dns') >= 0) return '网络异常';
    if (low.indexOf('login') >= 0 || low.indexOf('cookie') >= 0 || low.indexOf('登录') >= 0 ||
      low.indexOf('sessdata') >= 0 || low.indexOf('session') >= 0 || low.indexOf('会员') >= 0) return '需要登录';
    if (low.indexOf('验证') >= 0 || low.indexOf('风控') >= 0 || low.indexOf('captcha') >= 0 ||
      low.indexOf('verify') >= 0 || low.indexOf('412') >= 0 || low.indexOf('429') >= 0 ||
      low.indexOf('403') >= 0 || low.indexOf('封禁') >= 0) return '风控验证';
    if (low.indexOf('不存在') >= 0 || low.indexOf('已删除') >= 0 || low.indexOf('下架') >= 0 ||
      low.indexOf('not found') >= 0 || low.indexOf('404') >= 0) return '内容不可见';
    if (low.indexOf('暂不支持') >= 0 || low.indexOf('没有识别') >= 0) return '不支持';
    if (low.indexOf('解析失败') >= 0 || low.indexOf('格式') >= 0 || low.indexOf('改版') >= 0 ||
      low.indexOf('parse') >= 0) return '接口变更';
    return platform ? '未知原因' : '未知原因';
  }

  /** 把原始错误归类成用户能直接照做的提示 */
  static errHint(platform, raw, hasCookie) {
    const m = String(raw === undefined || raw === null ? '' : raw).toLowerCase();
    const zh = Parser.platformZh(platform);
    if (platform === '51cto') return '51CTO 学堂课程有动态加密与登录校验，暂不支持直接下载；可在浏览器打开课程使用录制';
    if (platform === 'twitter') {
      if (m.indexOf('受保护') >= 0 || m.indexOf('登录') >= 0 || m.indexOf('401') >= 0 || m.indexOf('403') >= 0) {
        return 'X 推文受保护或需要登录，暂无法直接解析；可在浏览器中打开，或配置自建解析接口';
      }
      if (m.indexOf('不存在') >= 0 || m.indexOf('删除') >= 0 || m.indexOf('404') >= 0) return '推文不存在或已删除';
      if (m.indexOf('频繁') >= 0 || m.indexOf('429') >= 0) return '请求过于频繁，请稍后重试';
      if (m.indexOf('没有可下载') >= 0 || (m.indexOf('没有') >= 0 && m.indexOf('视频') >= 0)) return '该推文没有可下载的视频或图片';
      if (m.indexOf('接口') >= 0 || m.indexOf('http 5') >= 0) return '推特解析接口暂时不可用，请稍后重试，或在「我的」里配置自建解析接口';
      return raw && raw.length > 0 ? raw : '推特解析失败：请确认推文公开且包含视频或图片，可稍后重试';
    }
    if (platform === 'vimeo' && m.indexOf('drm') >= 0) return '该 Vimeo 视频受 DRM 版权保护，暂不支持直接下载；可在浏览器中在线观看';
    if ((platform === 'vimeo' || platform === 'instagram' || platform === 'tiktok') &&
      (m.indexOf('timeout') >= 0 || m.indexOf('连接失败') >= 0 || m.indexOf('network') >= 0 ||
        m.indexOf('解析失败') >= 0 || m.length === 0)) {
      return zh + ' 无法访问或未返回播放地址，请确认当前网络可访问该平台（必要时开启代理）后重试';
    }
    if (platform === 'tencent' && (m.indexOf('vip') >= 0 || m.indexOf('会员') >= 0 || m.indexOf('付费') >= 0)) {
      return '该腾讯视频需要会员或付费观看，当前无法直接解析';
    }
    if (platform === 'youku' || platform === 'iqiyi' || platform === 'mgtv' || platform === 'sohu') {
      return zh + '页面多为动态加载或会员内容，当前仅支持公开页面直链解析；可在浏览器打开或开启 Cookie 后重试';
    }
    if (platform === 'tumblr') {
      if (m.indexOf('受保护') >= 0 || m.indexOf('登录') >= 0 || m.indexOf('401') >= 0 || m.indexOf('403') >= 0) {
        return 'Tumblr 帖子受保护或需要登录，暂无法直接解析；可在浏览器中打开查看';
      }
      if (m.indexOf('不存在') >= 0 || m.indexOf('删除') >= 0 || m.indexOf('404') >= 0) return 'Tumblr 帖子不存在或已删除';
      if (m.indexOf('频繁') >= 0 || m.indexOf('429') >= 0) return '请求过于频繁，请稍后重试';
      if (m.indexOf('连接失败') >= 0 || m.indexOf('代理') >= 0) return 'Tumblr 连接失败，当前网络可能无法访问，请开启代理后重试';
      if (m.indexOf('没有') >= 0 && (m.indexOf('视频') >= 0 || m.indexOf('图片') >= 0)) return '未在该 Tumblr 帖子中找到可下载的视频或图片';
      return raw && raw.length > 0 ? raw : 'Tumblr 解析失败：请确认是公开帖子链接，私密或敏感内容无法直接解析';
    }
    if (Parser.isTransient(m)) return '网络连接超时，请检查网络后重试';
    if (platform === 'youtube' && (m.indexOf('geoblock') >= 0 || m.indexOf('country') >= 0 ||
      m.indexOf('region') >= 0 || m.indexOf('地区') >= 0)) {
      return '该视频有地区限制，当前网络无法访问';
    }
    if (m.indexOf('login') >= 0 || m.indexOf('cookie') >= 0 || m.indexOf('登录') >= 0 ||
      m.indexOf('unauthorized') >= 0 || m.indexOf('forbidden') >= 0 || m.indexOf('403') >= 0 ||
      m.indexOf('401') >= 0 || m.indexOf('captcha') >= 0 || m.indexOf('验证码') >= 0) {
      if (hasCookie) return zh + '登录态已失效，请在「我的」页更新 Cookie 后重试';
      if (platform === 'weibo' || platform === 'xigua' || platform === 'pipix' || platform === 'generic' || platform === 'youtube') {
        return zh + '页面需要登录或验证，请稍后重试；也可在「我的」里配置自建解析接口';
      }
      return '该内容需要登录后观看，请在「我的」页填写' + zh + ' Cookie 后重试';
    }
    if (m.indexOf('404') >= 0 || m.indexOf('not found') >= 0 || m.indexOf('删除') >= 0 ||
      m.indexOf('不存在') >= 0 || m.indexOf('下架') >= 0 || m.indexOf('已失效') >= 0) {
      return '作品可能已删除或链接已失效，请确认链接是否有效';
    }
    return zh + '解析失败：平台可能已改版或该链接暂不支持，可稍后重试，或在「我的」里配置自建解析接口';
  }

  static weiboBid(url) {
    let id = TextKit.grab(url, '/(?:status|detail)/([0-9A-Za-z]+)');
    if (!id) id = TextKit.grab(url, 'weibo\\.(?:com|cn)/(?:u)?[0-9]+/([0-9A-Za-z]+)');
    return id;
  }

  /** 微博视频 oid（形如 1034:5376843830984743），来自 H5/TV 详情链接或 oid 参数 */
  static weiboOid(url) {
    let id = TextKit.grab(url, '/(?:show|video)/([0-9]{3,}:[0-9]{5,})');
    if (!id) id = TextKit.grab(url, '[?&](?:oid|fid)=([0-9]{3,}:[0-9]{5,})');
    return id;
  }

  static cookieFor(platform, settings) {
    const s = settings || {};
    if (platform === 'douyin') return s.cookieDouyin || '';
    if (platform === 'xhs') return s.cookieXhs || '';
    if (platform === 'kuaishou') return s.cookieKuaishou || '';
    if (platform === 'bilibili') return s.cookieBilibili || '';
    if (platform === 'csdn') return s.cookieCsdn || '';
    if (platform === 'weibo') return s.cookieWeibo || '';
    if (platform === 'xigua') return s.cookieXigua || '';
    if (platform === 'youtube') return s.cookieYoutube || '';
    return '';
  }

  /** 按平台调用内置解析器（不含隐藏浏览器兜底） */
  static async parseNative(url, platform, settings) {
    const s = settings || {};
    const cookie = Parser.cookieFor(platform, s);
    const preferNoWm = s.preferNoWatermark !== false;
    const hasMedia = (it) => it && (it.videoUrl || (it.images && it.images.length > 0));
    let ni = null;
    if (platform === 'douyin') {
      ni = await Parser.parseDouyin(url, cookie, preferNoWm);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'xhs') {
      ni = await Parser.parseXhs(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'kuaishou') {
      ni = await Parser.parseKuaishou(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'bilibili') {
      ni = await Parser.parseBilibili(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'xigua') {
      ni = await XiguaParser.parse(url, cookie);
    } else if (platform === 'csdn') {
      ni = await CsdnParser.parse(url, cookie);
    } else if (platform === 'twitter') {
      ni = await TwitterParser.parse(url);
    } else if (platform === 'tumblr') {
      ni = await TumblrParser.parse(url);
    } else if (platform === 'weibo') {
      ni = await Parser.parseWeiboH5(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'instagram') {
      ni = await Parser.parseInstagram(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'tiktok') {
      ni = await Parser.parseTiktok(url, cookie);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'toutiao') {
      // 今日头条：微头条图文解析 largeImageList；视频页不降级成图文，交给浏览器通道抓直链
      ni = await Parser.parseToutiao(url, cookie);
      const ttVideoPage = url.indexOf('/video/') >= 0;
      if (!ttVideoPage && !hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
      if (ttVideoPage && (!ni || !ni.videoUrl)) ni = null;
    } else if (platform === 'haokan') {
      ni = await Parser.parseHaokan(url);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'tencent') {
      ni = await Parser.parseTencent(url);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'vimeo') {
      ni = await Parser.parseVimeo(url);
    } else if (platform === 'acfun') {
      ni = await Parser.parseAcfun(url);
      if (!hasMedia(ni)) ni = await Parser.parseByPage(url, platform, cookie);
    } else if (platform === 'youtube') {
      // 先走纯 HTTP InnerTube（HLS + 多档变体），失败再抓页面 HTML
      try {
        const yraw = await YtNative.resolve(url, cookie);
        if (yraw) ni = Parser.buildFromYoutube(yraw, '');
      } catch (e) { /* fall through */ }
      if (!hasMedia(ni)) {
        const r = await HTTP.getText(url, UA_PC, 'https://www.youtube.com/', cookie, 20000);
        if (r.ok) ni = Parser.parseYoutubeHtml(r.body);
      }
    } else {
      ni = await Parser.parseByPage(url, platform, cookie);
    }
    return ni;
  }

  /** 主入口：从分享文本/链接解析出媒体信息（保留给测试/直接调用；主进程 parseFull 另含浏览器兜底策略） */
  static async parse(input, settings) {
    const s = settings || {};
    const url = TextKit.firstUrl(input);
    if (!url) throw new Error('没有识别到链接，请粘贴完整分享内容');
    const platform = Parser.detect(url);
    if (platform === 'direct') {
      const di = newItem('direct');
      di.platform = 'direct';
      di.platformName = '直链';
      const dp = url.split('#')[0].split('?')[0];
      const ds = dp.lastIndexOf('/');
      di.title = ds >= 0 ? dp.slice(ds + 1) : dp;
      di.videoUrl = url;
      di.referer = url;
      di.noWatermark = true;
      if (url.toLowerCase().indexOf('.m3u8') >= 0) {
        const added = await Parser.addHlsVariants(url, url, '', di);
        if (!added) di.variants.push(mkVariant('HLS 流', url));
      } else {
        di.variants.push(mkVariant('视频直链', url));
      }
      di.shareText = input;
      di.sourceUrl = url;
      di.createdAt = Date.now();
      return di;
    }
    if (platform === '51cto') {
      throw new Error('51CTO 学堂课程有动态加密与登录校验，暂不支持直接下载；可在浏览器打开课程使用录制');
    }
    const cookie = Parser.cookieFor(platform, s);
    const custom = String(s.customApi || '').trim();
    const hasMedia = (it) => it && (it.videoUrl || (it.images && it.images.length > 0));
    let item = null;
    const order = custom ? ['custom', 'native'] : ['native'];
    let nativeErr = null;
    for (const strat of order) {
      if (strat === 'custom') {
        let ci = null;
        try { ci = await Parser.tryCustomApi(url, platform, custom, cookie); } catch (e) { ci = null; }
        if (hasMedia(ci)) item = ci;
      } else {
        let ni = null;
        try { ni = await Parser.parseNative(url, platform, s); } catch (e) { nativeErr = e; ni = null; }
        if (hasMedia(ni)) item = ni;
      }
      if (item) break;
    }
    if (!hasMedia(item)) {
      if (nativeErr) throw nativeErr;
      throw new Error('解析失败：平台可能已改版或需要登录 Cookie，可在「我的」里配置自建解析接口');
    }
    item.shareText = input;
    item.sourceUrl = url;
    item.createdAt = Date.now();
    return item;
  }

  /* ---------------- 微博 H5 / 视频详情 ---------------- */
  static async parseWeiboH5(url, cookie) {
    const oid = Parser.weiboOid(url);
    if (oid.length < 5) {
      // 普通微博正文链接：走 m.weibo.cn 状态接口，视频和图文都能取
      const bid = Parser.weiboBid(url);
      if (bid.length < 3) return null;
      try {
        const sapi = 'https://m.weibo.cn/api/statuses/show?id=' + bid + '&locale=zh-CN';
        const sr = await HTTP.getText(sapi, UA_IOS, 'https://m.weibo.cn/', cookie);
        if (!sr.ok || sr.body.length < 20) return null;
        const sb = TextKit.unescape(sr.body);
        if (sb.indexOf('"ok":0') >= 0 || sb.indexOf('"ok": 0') >= 0) return null;
        const si = newItem('weibo');
        si.referer = 'https://m.weibo.cn/';
        let st = TextKit.grab(sb, '"text_raw":"([^"]{1,200})');
        st = st.replace(/<[^>]+>/g, '');
        si.title = st.length > 40 ? st.slice(0, 40) : st;
        si.author = TextKit.grab(sb, '"screen_name":"([^"]{1,40})');
        si.cover = TextKit.grab(sb, '"page_pic":"([^"]+)"');
        const vkeys = ['stream_url_hd', 'mp4_720p_mp4', 'stream_url', 'mp4_hd_url', 'mp4_sd_url'];
        const vlabels = ['高清', '720P', '原画', '高清', '标清'];
        const seenV = new Set();
        for (let vi = 0; vi < vkeys.length && si.variants.length < 4; vi++) {
          const vu = TextKit.grab(sb, '"' + vkeys[vi] + '":"([^"]+)"');
          if (vu.length > 8 && !seenV.has(vu)) {
            seenV.add(vu);
            if (!si.videoUrl) si.videoUrl = vu;
            si.variants.push(mkVariant(vlabels[vi] + (si.variants.length === 0 ? '' : (' · 线路' + (si.variants.length + 1))), vu));
          }
        }
        if (si.videoUrl) si.noWatermark = true;
        const pics = TextKit.grabAll(sb, '"large":\\{"url":"([^"]+)"');
        const seenP = new Set();
        for (let i = 0; i < pics.length && si.images.length < 12; i++) {
          if (pics[i].length > 10 && !seenP.has(pics[i])) { seenP.add(pics[i]); si.images.push(pics[i]); }
        }
        if (!si.cover && si.images.length) si.cover = si.images[0];
        if (!si.videoUrl && si.images.length) si.platformName = '图文';
        if (si.videoUrl || si.images.length) return si;
        return null;
      } catch (e) { return null; }
    }
    try {
      const api = 'https://h5.video.weibo.com/api/component?page=/show/' + oid;
      const body = 'data={"Component_Play_Playinfo":{"oid":"' + oid + '"}}';
      const headers = {
        'User-Agent': UA_IOS,
        'Referer': 'https://h5.video.weibo.com/show/' + oid,
        'Accept': 'application/json',
        'X-Requested-With': 'XMLHttpRequest'
      };
      let resp = await HTTP.postFormH(api, body, headers);
      if (!resp.ok || resp.body.length < 20) {
        await HTTP.sleep(500);
        resp = await HTTP.postFormH(api, body, headers);
      }
      if (!resp.ok) return null;
      let res;
      try { res = JSON.parse(resp.body); } catch (e) { return null; }
      const data = res && res.data;
      const pi = data && data.Component_Play_Playinfo;
      if (!pi) return null;
      const urls = pi.urls;
      const vs = [];
      if (urls) {
        for (const key of Object.keys(urls)) {
          let u = urls[key];
          if (!u || u.length < 8) continue;
          if (u.indexOf('//') === 0) u = 'https:' + u;
          let w = 0, h = 0;
          const tm = /[?&]template=([0-9]+)x([0-9]+)/.exec(u);
          if (tm) { w = Number(tm[1]); h = Number(tm[2]); }
          vs.push({ q: key, u, w, h });
        }
      }
      if (vs.length === 0 && pi.stream_url && pi.stream_url.length > 8) {
        let su = pi.stream_url;
        if (su.indexOf('//') === 0) su = 'https:' + su;
        let sw = 0, sh = 0;
        const stm = /[?&]template=([0-9]+)x([0-9]+)/.exec(su);
        if (stm) { sw = Number(stm[1]); sh = Number(stm[2]); }
        vs.push({ q: '默认', u: su, w: sw, h: sh });
      }
      if (vs.length === 0) return null;
      vs.sort((a, b) => b.w * b.h - a.w * a.h);
      const item = newItem('weibo');
      item.referer = 'https://h5.video.weibo.com/';
      item.noWatermark = false;
      if (pi.title) item.title = pi.title.length > 40 ? pi.title.slice(0, 40) : pi.title;
      if (pi.nickname) item.author = pi.nickname;
      if (pi.cover_image) item.cover = pi.cover_image.indexOf('//') === 0 ? 'https:' + pi.cover_image : pi.cover_image;
      if (pi.duration !== undefined && pi.duration !== null) {
        if (typeof pi.duration === 'number' && pi.duration > 0) item.durationSec = Math.round(pi.duration);
        else if (typeof pi.duration === 'string') {
          let ds = 0;
          for (const part of pi.duration.split(':')) {
            const dn = Number(part);
            if (!Number.isNaN(dn) && dn >= 0) ds = ds * 60 + dn;
          }
          if (ds > 0) item.durationSec = ds;
        }
      }
      const seen = new Set();
      for (const v of vs) {
        if (v.u.length < 10 || seen.has(v.u)) continue;
        seen.add(v.u);
        let lab = v.q || '视频';
        if (v.w > 0 && v.h > 0) lab += ' · ' + v.w + '×' + v.h;
        item.variants.push(mkVariant(lab, v.u));
        if (!item.videoUrl) item.videoUrl = v.u;
      }
      if (!item.videoUrl) return null;
      return item;
    } catch (e) { return null; }
  }

  /* ---------------- Instagram / TikTok（embed 页直取） ---------------- */
  static async parseInstagram(url, cookie) {
    const code = TextKit.grab(url, 'instagram\\.com/(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,})');
    if (code.length < 5) return null;
    const api = 'https://www.instagram.com/p/' + code + '/embed/captioned/';
    const resp = await HTTP.getText(api, UA_PC, 'https://www.instagram.com/', cookie, 15000);
    if (!resp.ok || resp.body.length < 200) return null;
    const body = TextKit.unescape(resp.body);
    const item = newItem('instagram');
    item.referer = 'https://www.instagram.com/';
    item.noWatermark = true;
    item.title = TextKit.cleanTitle(TextKit.grab(body, '"caption"\\s*:\\s*"([^"]{1,120})'));
    if (!item.title) item.title = TextKit.cleanTitle(TextKit.grab(body, '"accessibility_caption"\\s*:\\s*"([^"]{1,120})'));
    if (!item.title) item.title = 'Instagram ' + code;
    item.author = TextKit.grab(body, '"username"\\s*:\\s*"([^"]{1,40})');
    const vids = TextKit.grabAll(body, '"video_url"\\s*:\\s*"([^"]+)"');
    for (const raw of vids) {
      let vu = raw;
      if (vu.indexOf('//') === 0) vu = 'https:' + vu;
      if (vu.indexOf('http') === 0 && item.variants.length === 0) {
        item.videoUrl = vu;
        item.variants.push(mkVariant('视频直链', vu));
      }
    }
    const imgs = TextKit.grabAll(body, '"display_url"\\s*:\\s*"([^"]+)"');
    for (let i = 0; i < imgs.length && item.images.length < 12; i++) {
      let iu = imgs[i];
      if (iu.indexOf('//') === 0) iu = 'https:' + iu;
      if (iu.indexOf('http') === 0 && item.images.indexOf(iu) < 0) item.images.push(iu);
    }
    item.cover = item.images.length > 0 ? item.images[0] : TextKit.grab(body, '"thumbnail_src"\\s*:\\s*"([^"]+)"');
    if (!item.videoUrl && item.images.length === 0) return null;
    return item;
  }

  static async parseTiktok(url, cookie) {
    let vid = TextKit.grab(url, '/video/(\\d{12,})');
    if (!vid) vid = TextKit.grab(url, 'embed(?:/v2)?/(\\d{12,})');
    if (!vid) return null;
    const api = 'https://www.tiktok.com/embed/v2/' + vid;
    const resp = await HTTP.getText(api, UA_IOS, 'https://www.tiktok.com/', cookie, 15000);
    if (!resp.ok || resp.body.length < 200) return null;
    const body = TextKit.unescape(resp.body);
    const item = newItem('tiktok');
    item.referer = 'https://www.tiktok.com/';
    item.noWatermark = true;
    item.title = TextKit.cleanTitle(TextKit.grab(body, '"desc"\\s*:\\s*"([^"]{1,120})'));
    if (!item.title) item.title = 'TikTok ' + vid;
    item.author = TextKit.grab(body, '"unique_id"\\s*:\\s*"([^"]{1,40})');
    if (!item.author) item.author = TextKit.grab(body, '"nickname"\\s*:\\s*"([^"]{1,40})');
    item.cover = TextKit.grab(body, '"originCover"\\s*:\\s*"([^"]+)"');
    if (!item.cover) item.cover = TextKit.grab(body, '"cover"\\s*:\\s*"([^"]+)"');
    let best = '';
    for (const key of ['playAddr', 'downloadAddr', 'play_api', 'playUrl', 'play_url']) {
      let pv = TextKit.grab(body, '"' + key + '"\\s*:\\s*"([^"]+)"');
      if (pv.indexOf('//') === 0) pv = 'https:' + pv;
      if (pv.indexOf('http') === 0) { best = pv; break; }
    }
    if (!best) return null;
    item.videoUrl = best;
    item.variants.push(mkVariant('视频直链', best));
    return item;
  }

  /* ---------------- 腾讯视频 ---------------- */
  static tencentVid(url) {
    let m = /\/x\/page\/([A-Za-z0-9]+)\.html/.exec(url);
    if (m) return m[1];
    m = /\/x\/cover[^/]*\/(?:[^/]+\/)?([A-Za-z0-9]+)\.html/.exec(url);
    if (m) return m[1];
    m = /[?&]vid=([A-Za-z0-9]+)/.exec(url);
    if (m) return m[1];
    m = /\/([A-Za-z0-9]{10,12})\.html/.exec(url);
    if (m) return m[1];
    return '';
  }
  static tencentParseJson(raw) {
    let s = String(raw || '');
    const i = s.indexOf('{');
    if (i < 0) return null;
    s = s.slice(i);
    const end = s.lastIndexOf('}');
    if (end > 0) s = s.slice(0, end + 1);
    try { return JSON.parse(s); } catch (e) { return null; }
  }
  static async tencentInfo(vid, defn) {
    const api = 'https://vv.video.qq.com/getinfo?vids=' + vid +
      '&platform=101001&charge=0&otype=json&defn=' + defn;
    const resp = await HTTP.getText(api, UA_PC, 'https://v.qq.com/', '');
    if (!resp.ok) return null;
    return Parser.tencentParseJson(resp.body);
  }
  static async parseTencent(url) {
    const vid = Parser.tencentVid(url);
    if (vid.length < 5) return null;
    const first = await Parser.tencentInfo(vid, 'shd');
    if (!first) return null;
    const fis = (first.fl && first.fl.fi) || [];
    if (fis.length === 0) return null;
    const item = newItem('tencent');
    item.referer = 'https://v.qq.com/';
    item.noWatermark = true;
    let firstVi = null;
    if (first.vl && first.vl.vi && first.vl.vi.length) firstVi = first.vl.vi[0];
    if (firstVi) {
      const ti = firstVi.ti || '';
      if (ti && ti.indexOf('http') !== 0) item.title = ti;
      if (firstVi.td !== undefined && firstVi.td !== null) {
        const td = Number(firstVi.td);
        if (!Number.isNaN(td) && td > 0) item.durationSec = Math.round(td);
      }
    }
    if (!item.title) {
      const pg = await HTTP.getText(url, UA_PC, 'https://v.qq.com/', '');
      if (pg.ok) {
        const t = TextKit.grab(pg.body, '<title>([^<]{1,120})</title>');
        if (t && t !== '腾讯视频') item.title = t;
      }
    }
    if (!item.title) item.title = '腾讯视频 ' + vid;
    item.cover = 'https://puui.qpic.cn/vpic_cover/' + vid + '/' + vid + '_hz.jpg/496';
    const sorted = fis.slice().sort((a, b) => (b.height || 0) - (a.height || 0));
    for (let i = 0; i < sorted.length && item.variants.length < 6; i++) {
      const name = sorted[i].name || '';
      if (!name) continue;
      let info = null;
      if (name === 'shd' && first.vl) info = first;
      else info = await Parser.tencentInfo(vid, name);
      if (!info || !info.vl || !info.vl.vi || info.vl.vi.length === 0) continue;
      const vi = info.vl.vi[0];
      const fn = vi.fn || '';
      const key = vi.fvkey || '';
      if (!fn || !key || !vi.ul || !vi.ul.ui || vi.ul.ui.length === 0) continue;
      let base = '';
      for (const uu of vi.ul.ui) {
        const u = uu && uu.url ? uu.url : '';
        if (u.length > 10) { base = u; break; }
      }
      if (!base) continue;
      const full = base + fn + '?vkey=' + key;
      const res = sorted[i].resolution || '';
      const h = sorted[i].height || 0;
      const lab = res || (h > 0 ? Parser.hlsLabel(h) : '视频');
      if (item.variants.some((v) => v.label === lab)) continue;
      item.variants.push(mkVariant(lab, full));
      if (!item.videoUrl) item.videoUrl = full;
    }
    if (!item.videoUrl) return null;
    return item;
  }

  /* ---------------- Vimeo ---------------- */
  static async parseVimeo(url) {
    const vid = TextKit.grab(url, 'vimeo\\.com/(?:video/)?(\\d+)');
    if (vid.length < 5) return null;
    const hash = TextKit.grab(url, 'vimeo\\.com/(?:video/)?' + vid + '/([0-9a-zA-Z]{6,})');
    let api = 'https://player.vimeo.com/video/' + vid + '/config';
    if (hash) api += '?h=' + hash;
    const resp = await HTTP.getText(api, UA_PC, 'https://vimeo.com/', '', 20000);
    if (!resp.ok || resp.body.length < 20) return null;
    let cfg = null;
    try { cfg = JSON.parse(resp.body); } catch (e) { cfg = null; }
    if (!cfg || !cfg.request || !cfg.request.files) return null;
    const files = cfg.request.files;
    const video = cfg.video || {};
    const item = newItem('vimeo');
    item.referer = 'https://vimeo.com/';
    item.noWatermark = true;
    item.title = video.title || '';
    item.author = (video.owner && video.owner.name) || '';
    if (video.duration > 0) item.durationSec = Math.round(video.duration);
    item.cover = video.thumbnail_url || '';
    if (!item.title) item.title = 'Vimeo ' + vid;
    const prog = files.progressive || [];
    const sorted = prog.slice().sort((a, b) => (b.height || 0) - (a.height || 0));
    for (let i = 0; i < sorted.length && item.variants.length < 6; i++) {
      const purl = sorted[i].url || '';
      if (purl.length < 12) continue;
      const h = sorted[i].height || 0;
      let lab = (sorted[i].quality || '').toUpperCase();
      if (!lab) lab = h > 0 ? Parser.hlsLabel(h) : '视频';
      if (item.variants.some((v) => v.label === lab)) continue;
      item.variants.push(mkVariant(lab, purl));
      if (!item.videoUrl) item.videoUrl = purl;
    }
    if (item.videoUrl) return item;
    const hls = files.hls;
    let master = '';
    if (hls && hls.cdns) {
      const key = hls.default_cdn || '';
      let cdn = hls.cdns[key];
      if (!cdn) {
        const names = Object.keys(hls.cdns);
        if (names.length) cdn = hls.cdns[names[0]];
      }
      if (cdn) {
        if (cdn.avc_url && cdn.avc_url.length > 12) master = cdn.avc_url;
        else if (cdn.url && cdn.url.length > 12) master = cdn.url;
      }
    }
    if (!master) return null;
    const drm = cfg.request.drm;
    const hasDrm = (drm && Object.keys(drm).length > 0) || master.indexOf('/playlist/drm/') >= 0;
    if (hasDrm) throw new Error('Vimeo DRM protected video');
    item.videoUrl = master;
    const added = await Parser.addHlsVariants(master, 'https://player.vimeo.com/', '', item);
    if (!added || item.variants.length === 0) item.variants.push(mkVariant('HLS 流', master));
    return item;
  }

  /* ---------------- AcFun ---------------- */
  static async parseAcfun(url) {
    const resp = await HTTP.getText(url, UA_PC, 'https://www.acfun.cn/', '', 20000);
    if (!resp.ok || resp.body.length < 500) return null;
    const body = resp.body;
    let vi = body.indexOf('window.videoInfo = ');
    if (vi < 0) vi = body.indexOf('window.pageInfo = ');
    if (vi < 0) return null;
    const start = body.indexOf('{', vi);
    if (start < 0) return null;
    const js = Parser.jsonObjectAt(body, start);
    if (!js) return null;
    let info;
    try { info = JSON.parse(js); } catch (e) { return null; }
    const cur = info.currentVideoInfo;
    if (!cur || !cur.ksPlayJson || cur.ksPlayJson.length < 20) return null;
    let ks;
    try { ks = JSON.parse(cur.ksPlayJson); } catch (e) { return null; }
    const sets = ks && ks.adaptationSet;
    if (!sets || sets.length === 0) return null;
    const reps = sets[0].representation || [];
    if (reps.length === 0) return null;
    const item = newItem('acfun');
    item.referer = 'https://www.acfun.cn/';
    item.noWatermark = true;
    item.title = info.title || '';
    item.author = (info.user && info.user.name) || '';
    item.cover = info.coverUrl || '';
    const dm = cur.durationMillis;
    if (dm > 0) item.durationSec = Math.round(dm / 1000);
    else if (sets[0].duration > 0) item.durationSec = Math.round(sets[0].duration / 1000);
    const sorted = reps.slice().sort((a, b) => (b.height || 0) - (a.height || 0));
    for (let i = 0; i < sorted.length && item.variants.length < 6; i++) {
      const rurl = sorted[i].url || '';
      if (rurl.length < 12) continue;
      const h = sorted[i].height || 0;
      let lab = sorted[i].qualityLabel || '';
      if (!lab) lab = h > 0 ? Parser.hlsLabel(h) : '视频';
      if (item.variants.some((v) => v.label === lab)) continue;
      item.variants.push(mkVariant(lab, rurl));
      if (!item.videoUrl) item.videoUrl = rurl;
    }
    if (!item.videoUrl) return null;
    return item;
  }

  /* ---------------- 好看视频 ---------------- */
  static async parseHaokan(url) {
    const vid = TextKit.grab(url, '[?&]vid=(\\d+)');
    if (vid.length < 8) return null;
    const resp = await HTTP.getText('https://haokan.baidu.com/v?vid=' + vid, UA_IOS,
      'https://haokan.baidu.com/', '');
    if (!resp.ok || resp.body.length < 500) return null;
    const body = resp.body;
    const ki = body.indexOf('__PRELOADED_STATE__');
    if (ki < 0) return null;
    const start = body.indexOf('{', ki);
    if (start < 0) return null;
    const js = Parser.jsonObjectAt(body, start);
    if (!js) return null;
    let st;
    try { st = JSON.parse(js); } catch (e) { return null; }
    const meta = st && st.curVideoMeta;
    if (!meta) return null;
    const item = newItem('haokan');
    item.referer = 'https://haokan.baidu.com/';
    item.title = meta.title || '';
    item.author = meta.source_name || '';
    if (meta.duration !== undefined && meta.duration !== null) {
      const du = Number(meta.duration);
      if (!Number.isNaN(du) && du > 0) item.durationSec = Math.round(du > 100000 ? du / 1000 : du);
    }
    let cover = meta.poster || '';
    if (cover.indexOf('//') === 0) cover = 'https:' + cover;
    item.cover = cover;
    const cl = meta.clarityUrl || [];
    const cands = cl.filter((c) => c && (c.url || '').length > 10);
    cands.sort((a, b) => Parser.haokanH(b) - Parser.haokanH(a));
    for (const c of cands) {
      if (item.variants.length >= 6) break;
      const h = Parser.haokanH(c);
      let lab = h > 0 ? Parser.hlsLabel(h) : '';
      if (!lab) lab = c.title || '视频';
      if (item.variants.some((v) => v.label === lab)) continue;
      item.variants.push(mkVariant(lab, c.url));
      if (!item.videoUrl) item.videoUrl = c.url;
    }
    if (!item.videoUrl) {
      let pu = meta.playurl || '';
      if (!pu && meta.html5_playurl) pu = meta.html5_playurl;
      if (pu.length > 10) {
        item.videoUrl = pu;
        item.variants.push(mkVariant('视频直链', pu));
      }
    }
    if (!item.videoUrl) return null;
    if (!item.title) item.title = '好看视频 ' + vid;
    return item;
  }

  /** 从 start 处的 '{' 开始按花括号配对（忽略字符串内的括号）截取一个完整 JSON 对象 */
  static jsonObjectAt(s, start) {
    let depth = 0, inStr = false, esc = false;
    for (let i = start; i < s.length; i++) {
      const ch = s.charAt(i);
      if (inStr) {
        if (esc) esc = false;
        else if (ch === '\\') esc = true;
        else if (ch === '"') inStr = false;
        continue;
      }
      if (ch === '"') inStr = true;
      else if (ch === '{') depth++;
      else if (ch === '}') {
        depth--;
        if (depth === 0) return s.slice(start, i + 1);
      }
    }
    return '';
  }
  static haokanH(c) {
    const hw = c && c.vodVideoHW ? String(c.vodVideoHW) : '';
    if (!hw) return 0;
    let m = 0;
    for (const part of hw.split('$$')) {
      const n = Number(part);
      if (!Number.isNaN(n) && n > 0 && (m === 0 || n < m)) m = n;
    }
    return m;
  }
  /** 从 start 处的 '[' 开始按方括号配对截取一个完整 JSON 数组 */
  static jsonArrayAt(s, start) {
    let depth = 0, inStr = false, esc = false;
    for (let i = start; i < s.length; i++) {
      const ch = s.charAt(i);
      if (inStr) {
        if (esc) esc = false;
        else if (ch === '\\') esc = true;
        else if (ch === '"') inStr = false;
        continue;
      }
      if (ch === '"') inStr = true;
      else if (ch === '[') depth++;
      else if (ch === ']') {
        depth--;
        if (depth === 0) return s.slice(start, i + 1);
      }
    }
    return '';
  }

  /* ---------------- 抖音 ---------------- */
  static async parseDouyin(url, cookie, preferNoWm) {
    const resp = await HTTP.getText(url, UA_IOS, 'https://www.douyin.com/', cookie);
    const finalUrl = resp.url || url;
    let body = TextKit.unescape(resp.body || '');
    // 短链最终可能是 /video/{id} 或带 modal_id
    if (body.length < 200) {
      // 仅返回了空壳：先记录一个最小 item 让上层 detail 流程接住
      const it0 = newItem('douyin');
      it0.referer = 'https://www.douyin.com/';
      const idm = /video\/([0-9]{15,25})/.exec(finalUrl) || /modal_id=([0-9]{15,25})/.exec(finalUrl);
      if (idm) it0.rawHint = 'id:' + idm[1];
      return it0.rawHint ? null : null;
    }
    const item = newItem('douyin');
    item.referer = 'https://www.douyin.com/';
    item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>');
    if (item.title.endsWith(' - 抖音')) item.title = item.title.replace(' - 抖音', '');
    const desc = TextKit.grab(body, '"desc":"([^"]{1,200})');
    if (desc && (!item.title || desc.length > item.title.length)) item.title = desc;
    item.author = TextKit.grab(body, '"nickname":"([^"]{1,40})');
    item.cover = TextKit.grab(body, '"origin_cover":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    if (!item.cover) item.cover = TextKit.grab(body, '"cover":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    const d = TextKit.grab(body, '"duration":(\\d{3,8})');
    if (d) item.durationSec = Math.floor(Number(d) / 1000);

    // 图文作品：取 images 数组里的图片；去重并最多 12 张
    const imgAt = body.indexOf('"images":[');
    if (imgAt >= 0) {
      const arr = Parser.jsonArrayAt(body, imgAt + 9);
      if (arr.length > 2) {
        const urls = TextKit.grabAll(arr, '"url_list":\\["([^"]+)"');
        const seenImg = new Set();
        for (let i = 0; i < urls.length && item.images.length < 12; i++) {
          if (urls[i].length > 10 && !seenImg.has(urls[i])) {
            seenImg.add(urls[i]);
            item.images.push(urls[i]);
          }
        }
        if (item.images.length > 0 && !item.cover) item.cover = item.images[0];
      }
    }

    const playAddr = TextKit.grab(body, '"play_addr":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    if (playAddr) {
      const clean = preferNoWm ? playAddr.replace('/playwm/', '/play/').replace('playwm', 'play') : playAddr;
      item.videoUrl = clean;
      item.noWatermark = preferNoWm;
      item.variants.push(mkVariant(preferNoWm ? '原画 · 无水印' : '原画 · 平台原链', clean));
      if (preferNoWm) {
        const u2 = clean.replace('ratio=1080p', 'ratio=720p');
        if (u2 !== clean) item.variants.push(mkVariant('720P · 无水印', u2));
      }
    }
    if (!item.videoUrl) {
      const mp4s = TextKit.grabAll(body, '(https?://[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
      for (const cand of mp4s) {
        if (cand.indexOf('playwm') >= 0) continue;
        item.videoUrl = cand;
        item.noWatermark = cand.indexOf('watermark') < 0;
        item.variants.push(mkVariant(item.noWatermark ? '视频 · 无水印' : '视频直链', cand));
        break;
      }
    }
    if (!item.videoUrl) {
      const id = TextKit.grab(body, '"aweme_id":"(\\d{15,25})');
      if (id) {
        const api = 'https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids=' + id;
        const r2 = await HTTP.getText(api, UA_IOS, 'https://www.iesdouyin.com/', cookie);
        if (r2.ok) {
          const b2 = TextKit.unescape(r2.body);
          const pa = TextKit.grab(b2, '"play_addr":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
          if (pa) {
            item.videoUrl = preferNoWm ? pa.replace('playwm', 'play') : pa;
            item.noWatermark = preferNoWm;
            item.variants.push(mkVariant(preferNoWm ? '原画 · 无水印' : '原画 · 平台原链', item.videoUrl));
          }
        }
      }
    }
    if (!item.videoUrl && item.images.length > 0) item.platformName = '图文';
    return item;
  }

  /** 抖音短链 → aweme_id（供隐藏浏览器 detail 通道用） */
  static async resolveDouyinId(link) {
    let id = TextKit.grab(link, 'video/([0-9]{15,25})');
    if (id.length >= 15) return id;
    id = TextKit.grab(link, 'modal_id=([0-9]{15,25})');
    if (id.length >= 15) return id;
    try {
      const r = await HTTP.getText(link, UA_IOS, '', '', 15000);
      const all = (r.url || '') + ' ' + (r.body || '');
      id = TextKit.grab(all, 'aweme_id=?(?:%22|\\\\"|:)([0-9]{15,25})');
      if (id.length < 15) id = TextKit.grab(all, '/video/([0-9]{15,25})');
      if (id.length < 15) id = TextKit.grab(all, 'modal_id=([0-9]{15,25})');
      return id || '';
    } catch (e) {
      return '';
    }
  }

  /** 解析 DIAG_JS 返回的 detail JSON：全档码率表 → 变体列表 */
  static gearsToVariants(gears) {
    const list = [];
    const urls = [];
    for (const g of gears || []) {
      let u = (g && g.u) || '';
      u = u.split('\\u002F').join('/').split('\\/').join('/');
      if (u.length < 20 || urls.indexOf(u) >= 0) continue;
      urls.push(u);
      list.push(Object.assign({}, g, { u }));
    }
    list.sort((a, b) => {
      const ha = a.h || 0, hb = b.h || 0;
      if (hb !== ha) return hb - ha;
      return (b.b || 0) - (a.b || 0);
    });
    const out = [];
    const seen = [];
    for (const g of list) {
      const h = g.h || 0, w = g.w || 0;
      const short = w > 0 && h > 0 ? Math.min(w, h) : h;
      let name = '';
      if (short >= 2000) name = '4K 2160P';
      else if (short >= 1400) name = '2K 1440P';
      else if (short >= 1000) name = '1080P';
      else if (short >= 700) name = '720P';
      else if (short >= 520) name = '540P';
      else if (short >= 400) name = '360P';
      else name = '240P';
      if (g.u && seen.indexOf(name) < 0) {
        seen.push(name);
        out.push(mkVariant(name + (w > 0 && h > 0 ? (' · ' + w + '×' + h) : ''), g.u));
      }
    }
    return out;
  }

  /** 把 detail 通道返回的原始 JSON 组装成 MediaItem */
  static buildFromDetail(raw, url) {
    if (!raw || raw.length < 6) return null;
    let dr;
    try { dr = typeof raw === 'string' ? JSON.parse(raw) : raw; } catch (e) { return null; }
    const gs = Parser.gearsToVariants(dr.gears || []);
    if (gs.length === 0) return null;
    const item = newItem('douyin');
    let t = dr.t || '';
    if (t.length > 60) t = t.slice(0, 60);
    item.title = t;
    item.author = dr.a || '';
    item.cover = dr.cv || '';
    item.videoUrl = gs[0].url;
    item.noWatermark = true;
    item.referer = 'https://www.douyin.com/';
    item.variants = gs;
    item.sourceUrl = url || '';
    return item;
  }

  /** 抖音 play 直链按 ratio 逐档探体积（detail 通道失败时的兜底） */
  static async probeGears(videoId) {
    const ratios = ['720p', '1080p', '2k', '4k'];
    const labels = ['720P', '1080P', '2K', '4K'];
    const out = [];
    const sizes = [];
    for (let i = 0; i < ratios.length; i++) {
      const u = 'https://www.iesdouyin.com/aweme/v1/play/?video_id=' + videoId + '&ratio=' + ratios[i] + '&line=0';
      const sz = await HTTP.probeSize(u, UA_IOS, 'https://www.douyin.com/', '');
      if (sz <= 0 || sizes.indexOf(sz) >= 0) continue;
      sizes.push(sz);
      out.push(mkVariant(labels[i] + ' · ' + Math.round(sz / 1048576) + 'MB', u));
    }
    out.reverse();
    return out;
  }

  static videoIdOf(u) {
    const i = (u || '').indexOf('video_id=');
    if (i < 0) return '';
    const tail = u.slice(i + 9);
    const amp = tail.indexOf('&');
    return amp >= 0 ? tail.slice(0, amp) : tail;
  }

  /* ---------------- 小红书 ---------------- */
  static xhsNote(body) {
    const mark = 'window.__INITIAL_STATE__=';
    const i = body.indexOf(mark);
    if (i < 0) return null;
    const start = i + mark.length;
    let end = body.indexOf('</script>', start);
    if (end < 0) end = body.length;
    let txt = body.slice(start, end).trim();
    if (txt.endsWith(';')) txt = txt.slice(0, -1);
    txt = txt.replace(/undefined/g, 'null');
    let st;
    try { st = JSON.parse(txt); } catch (e) { return null; }
    const root = st.noteData;
    if (root && root.data && root.data.noteData) return root.data.noteData;
    const om = st.note;
    if (om) {
      for (const k of Object.keys(om)) {
        const e = om[k];
        if (e && e.note) return e.note;
      }
    }
    return null;
  }

  static async parseXhs(url, cookie) {
    const ref = 'https://www.xiaohongshu.com/';
    let resp = await HTTP.getText(url, UA_IOS, ref, cookie);
    if (!resp.ok) return null;
    let body = resp.body;
    if (body.length < 3000 && body.indexOf('__INITIAL_STATE__') < 0 && body.indexOf('xiaohongshu.com') >= 0) {
      const loc = TextKit.grab(body, 'href="(https://www\\.xiaohongshu\\.com[^"]+)"');
      if (loc.length > 10) {
        const real = loc.replace(/&amp;/g, '&');
        resp = await HTTP.getText(real, UA_IOS, ref, cookie);
        if (!resp.ok) return null;
        body = resp.body;
      }
    }
    const note = Parser.xhsNote(body);
    if (!note) return null;
    const item = newItem('xhs');
    item.referer = ref;
    let t = note.title || note.desc || '';
    if (t.length > 60) t = t.slice(0, 60);
    item.title = t;
    const u = note.user || {};
    item.author = u.nickname || u.nickName || u.nick_name || '';
    const il = note.imageList || [];
    const imgs = [];
    for (const g of il) {
      let iu = '';
      if (g && Array.isArray(g.infoList)) {
        for (const info of g.infoList) {
          if (info && info.imageScene === 'WB_DFT' && (info.url || '').length > 10) { iu = info.url; break; }
        }
      }
      if (!iu) iu = g.urlDefault || g.url || '';
      if (iu.length > 10) imgs.push(iu);
    }
    if (imgs.length) item.cover = imgs[0];

    let origin = '';
    try {
      const key = note.video && note.video.consumer && note.video.consumer.originVideoKey;
      if (key && key.length > 10) origin = 'https://sns-video-hw.xhscdn.com/' + key;
    } catch (e) { /* ignore */ }
    if (origin) {
      const osize = await HTTP.probeSize(origin, UA_IOS, ref, cookie);
      if (osize > 0) {
        const dims = await HTTP.probeDims(origin, UA_IOS, ref, cookie);
        item.variants.push(mkVariant('原画 · 无水印 · ' + (dims ? dims + ' · ' : '') +
          (Math.round(osize / 1048576 * 10) / 10) + 'MB', origin));
      }
    }
    const media = note.video && note.video.media;
    if (item.variants.length === 0 && media && media.stream) {
      const stream = media.stream;
      const got = [];
      for (const c of ['h264', 'h265', 'av1', 'h266']) {
        for (const x of (stream[c] || [])) {
          if (x && (x.masterUrl || '').length > 10) got.push(x);
        }
      }
      got.sort((a, b) => (b.height || 0) - (a.height || 0) || (b.size || 0) - (a.size || 0));
      const seen = new Set();
      for (const x of got) {
        const w = x.width || 0, h = x.height || 0, sz = x.size || 0;
        const key = w + 'x' + h;
        if (seen.has(key)) continue;
        seen.add(key);
        item.variants.push(mkVariant(gearLabel((w > 0 && h > 0 ? Math.min(w, h) : h), w, h, sz) + ' · 带角标', x.masterUrl));
      }
    }
    if (item.variants.length) {
      item.videoUrl = item.variants[0].url;
      item.noWatermark = true;
      item.platformName = '小红书';
    }
    if (item.variants.length === 0 && imgs.length) {
      item.images = imgs.slice(0, 12);
    }
    return item;
  }

  /** 隐藏浏览器读到的 __INITIAL_STATE__ 结果 → MediaItem */
  static buildFromXhsWeb(raw, url) {
    if (!raw || raw.length < 6) return null;
    let r;
    try { r = JSON.parse(raw); } catch (e) { return null; }
    const v = r.v || '';
    const imgs = r.imgs || [];
    if (v.length < 10 && imgs.length === 0) return null;
    const item = newItem('xhs');
    item.referer = 'https://www.xiaohongshu.com/';
    item.title = (r.t || '').slice(0, 60);
    item.author = r.a || '';
    item.cover = r.c || '';
    if (v.length > 10) {
      item.videoUrl = v;
      item.noWatermark = true;
      item.variants.push(mkVariant('原画 · 无水印', v));
      item.platformName = '小红书';
    }
    item.images = imgs.slice(0, 12);
    item.sourceUrl = url || '';
    return item;
  }

  /* ---------------- 快手 ---------------- */
  static async parseKuaishou(url, cookie) {
    const resp = await HTTP.getText(url, UA_ANDROID, 'https://www.kuaishou.com/', cookie);
    if (!resp.ok) return null;
    const body = TextKit.unescape(resp.body);
    const item = newItem('kuaishou');
    item.referer = 'https://www.kuaishou.com/';
    item.title = TextKit.grab(body, '"caption":"([^"]{1,200})');
    if (!item.title) item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>').replace(' - 快手', '');
    item.author = TextKit.grab(body, '"userName":"([^"]{1,40})') || TextKit.grab(body, '"name":"([^"]{1,40})');
    item.cover = TextKit.grab(body, '"coverUrl":"([^"]+)"');

    // 图集作品：atlas.list 里的图片，去重最多 12 张
    const atlasAt = body.indexOf('"atlas":{');
    if (atlasAt >= 0) {
      const obj = Parser.jsonObjectAt(body, body.indexOf('{', atlasAt));
      if (obj.length > 2) {
        const urls = TextKit.grabAll(obj, '"url":"([^"]+)"');
        const seenA = new Set();
        for (let i = 0; i < urls.length && item.images.length < 12; i++) {
          const u = urls[i];
          if (u.length > 10 && !seenA.has(u) && (u.indexOf('.jpg') >= 0 || u.indexOf('.jpeg') >= 0 ||
            u.indexOf('.png') >= 0 || u.indexOf('.webp') >= 0)) {
            seenA.add(u);
            item.images.push(u);
          }
        }
        if (item.images.length > 0 && !item.cover) item.cover = item.images[0];
      }
    }

    const cands = [];
    const srcNoMark = TextKit.grab(body, '"srcNoMark":"([^"]+)"');
    if (srcNoMark) cands.push(srcNoMark);
    const mainMv = TextKit.grab(body, '"mainMvUrls":\\[\\{"url":"([^"]+)"');
    if (mainMv) cands.push(mainMv);
    const photoUrl = TextKit.grab(body, '"photoUrl":"([^"]+)"');
    if (photoUrl) cands.push(photoUrl);
    for (const m of TextKit.grabAll(body, '(https?://[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)')) cands.push(m);
    if (cands.length) {
      item.videoUrl = cands[0];
      item.noWatermark = cands[0].indexOf('watermark') < 0;
      const seenMv = new Set();
      // mainMvUrls 里同一作品常带多条清晰度/线路，全部列出
      const mainAt = body.indexOf('"mainMvUrls":[');
      if (mainAt >= 0) {
        const brAt = body.indexOf('[', mainAt);
        if (brAt >= 0) {
          const arr = Parser.jsonArrayAt(body, brAt);
          const mvUrls = TextKit.grabAll(arr, '"url":"([^"]+)"');
          for (let i = 0; i < mvUrls.length && item.variants.length < 6; i++) {
            const u = mvUrls[i];
            if (u.length > 10 && !seenMv.has(u)) {
              seenMv.add(u);
              item.variants.push(mkVariant(item.variants.length === 0 ? '原画 · 无水印' : ('线路' + (item.variants.length + 1)), u));
              if (item.variants.length === 1) {
                item.videoUrl = u;
                item.noWatermark = u.indexOf('watermark') < 0;
              }
            }
          }
        }
      }
      if (item.variants.length === 0) {
        item.variants.push(mkVariant('视频 · 无水印', cands[0]));
      }
    }
    if (item.variants.length === 0 && item.images.length > 0) item.platformName = '图文';
    return item;
  }

  /* ---------------- B站 ---------------- */
  static biliQName(q) {
    if (q >= 127) return '8K';
    if (q === 126) return '杜比视界';
    if (q === 125) return 'HDR';
    if (q === 120) return '4K';
    if (q === 116) return '1080P60';
    if (q === 112) return '1080P+';
    if (q === 80) return '1080P';
    if (q === 74) return '720P60';
    if (q === 64) return '720P';
    if (q === 32) return '480P';
    if (q === 16) return '360P';
    return q > 0 ? ('Q' + q) : '未知档';
  }

  static biliStreamUrl(v) {
    return (v && (v.baseUrl || v.base_url || v.url || v.u)) || '';
  }

  /** 收集一条流的主地址与所有备用地址（B 站 mcdn 节点常 403，需要切到 bilivideo 官方节点） */
  static biliStreamUrls(v) {
    const out = [];
    const add = (u) => {
      if (typeof u !== 'string') return;
      const t = u.trim();
      if (t.length < 10 || t.indexOf('http') !== 0) return;
      if (out.indexOf(t) < 0) out.push(t);
    };
    if (!v) return out;
    add(v.baseUrl); add(v.base_url); add(v.url); add(v.u);
    const bk = v.backupUrl || v.backup_url || [];
    if (Array.isArray(bk)) bk.forEach(add);
    else add(bk);
    return out;
  }

  static biliUrlScore(u) {
    const h = TextKit.host(u);
    if (h.indexOf('bilivideo.com') >= 0 && h.indexOf('mcdn') < 0) return 0;
    if (h.indexOf('bilivideo') >= 0) return 1;
    if (h.indexOf('akamai') >= 0) return 2;
    return 3;
  }

  /** 官方直连节点优先、mcdn 节点垫后，并去重 */
  static biliRankUrls(urls) {
    const uniq = [];
    for (const u of (urls || [])) {
      if (typeof u !== 'string' || u.length < 10 || uniq.indexOf(u) >= 0) continue;
      uniq.push(u);
    }
    return uniq.map((u, i) => ({ u, i, s: Parser.biliUrlScore(u) }))
      .sort((a, b) => (a.s - b.s) || (a.i - b.i))
      .map((x) => x.u);
  }

  static biliHeightOfQ(q) {
    if (q >= 127) return 4320;
    if (q === 126 || q === 125 || q === 120) return 2160;
    if (q === 116 || q === 112 || q === 80) return 1080;
    if (q === 74 || q === 64) return 720;
    if (q === 32) return 480;
    if (q === 16) return 360;
    if (q >= 1000) return q;
    return q > 0 ? q : 0;
  }

  /** 从一份 playurl data 收集 DASH / 单流全部清晰度与备用地址 */
  static biliCollectPlayData(d, state) {
    if (!d) return;
    state = state || { variants: [], audio: null };
    const dash = d.dash || {};
    const vs = dash.video || [];
    const as = dash.audio || [];
    let bestAudio = null;
    for (const a of as) {
      const urls = Parser.biliRankUrls(Parser.biliStreamUrls(a));
      if (!urls.length) continue;
      const bw = a.bandwidth || 0;
      if (!bestAudio || bw > bestAudio.bw) bestAudio = { urls, bw };
    }
    if (bestAudio && (!state.audio || bestAudio.bw > state.audio.bw)) state.audio = bestAudio;
    if (vs.length > 0) {
      const got = vs.slice().filter((v) => Parser.biliStreamUrls(v).length > 0);
      got.sort((a, b) => (b.height || 0) - (a.height || 0) || (b.bandwidth || 0) - (a.bandwidth || 0));
      const seen = new Set();
      for (const v of got) {
        const w = v.width || 0, h = v.height || 0, bw = v.bandwidth || 0, qid = v.id || 0;
        const urls = Parser.biliRankUrls(Parser.biliStreamUrls(v));
        if (!urls.length) continue;
        const key = (qid || '') + '@' + w + 'x' + h;
        if (seen.has(key)) continue;
        seen.add(key);
        let lb = Parser.biliQName(qid);
        if (w > 0 && h > 0) lb += ' · ' + w + '×' + h;
        if (bw > 0) lb += ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
        state.variants.push(mkVariant(lb + ' · 音画分离', urls[0], {
          backups: urls.slice(1), height: h || Parser.biliHeightOfQ(qid), bandwidth: bw, isDash: true
        }));
      }
    }
    const durl = d.durl || [];
    const dq = d.mp4Quality || d.quality || 0;
    for (const du of durl) {
      if (!du) continue;
      const raw = [du.url || du.u || ''].concat(du.backup_url || du.backupUrl || []);
      const urls = Parser.biliRankUrls(raw);
      if (!urls.length) continue;
      const q = du._quality || dq || 64;
      const sz = du.size || 0;
      let lb = Parser.biliQName(q);
      if (sz > 0) lb += ' · ' + (Math.round(sz / 1048576 * 10) / 10) + 'MB';
      state.variants.push(mkVariant(lb + ' · 单流含音轨', urls[0], {
        backups: urls.slice(1), height: Parser.biliHeightOfQ(q), bandwidth: 0
      }));
    }
  }

  /** 整理并生成 MediaItem：DASH 档绑定音频及音频备用线路，单流档不带音频 */
  static biliItemFromState(state, meta) {
    if (!state || !state.variants || !state.variants.length) return null;
    if (state.audio) {
      for (const v of state.variants) {
        if (v.isDash) {
          v.audioUrl = state.audio.urls[0];
          if (state.audio.urls.length > 1) v.audioBackups = state.audio.urls.slice(1);
        }
      }
    }
    state.variants.sort((a, b) => ((b.height || 0) - (a.height || 0)) || ((b.bandwidth || 0) - (a.bandwidth || 0)));
    const seenUrl = new Set();
    const variants = [];
    for (const v of state.variants) {
      if (!v || !v.url || seenUrl.has(v.url)) continue;
      seenUrl.add(v.url);
      variants.push(v);
    }
    if (!variants.length) return null;
    const item = newItem('bilibili');
    item.referer = 'https://www.bilibili.com/';
    item.title = (meta && meta.t) || (meta && meta.bvid) || 'B站视频';
    item.durationSec = (meta && meta.dur) || 0;
    item.author = (meta && meta.author) || '';
    item.cover = (meta && meta.cover) || '';
    item.variants = variants;
    item.videoUrl = variants[0].url;
    item.audioUrl = variants[0].audioUrl || '';
    item.noWatermark = true;
    if (meta) {
      if (meta.col && meta.col.length > 1) {
        item.collection = meta.col;
        item.collectionTitle = meta.colTitle || '合集';
      }
    }
    return item;
  }

  static buildBiliFromPlayData(d, meta) {
    const state = { variants: [], audio: null };
    Parser.biliCollectPlayData(d, state);
    return Parser.biliItemFromState(state, meta);
  }

  static async parseBilibili(url, cookie) {
    const epId = TextKit.grab(url, '/bangumi/play/ep(\\d+)');
    const ssId = TextKit.grab(url, '/bangumi/play/ss(\\d+)');
    if (epId || ssId) return await Parser.parseBiliBangumi(url, epId, ssId, cookie);
    let bvid = TextKit.grab(url, '(BV[0-9A-Za-z]{10})');
    let aid = TextKit.grab(url.toLowerCase(), '/video/av(\\d+)');
    if (!bvid && !aid) {
      // b23.tv 短链：先抓页面拿到 BV 号 / 番剧 ep
      const r = await HTTP.getText(url, UA_PC, 'https://www.bilibili.com/', cookie);
      const b = TextKit.unescape(r.body || '');
      const bv = TextKit.grab(b, '(BV[0-9A-Za-z]{10})');
      if (bv) return Parser.parseBilibili('https://www.bilibili.com/video/' + bv, cookie);
      const shopEp = TextKit.grab(b, '/bangumi/play/ep(\\d+)');
      const shopSs = TextKit.grab(b, '/bangumi/play/ss(\\d+)');
      if (shopEp || shopSs) return await Parser.parseBiliBangumi(url, shopEp, shopSs, cookie);
      return null;
    }
    let idq = bvid ? ('bvid=' + bvid) : ('aid=' + aid);
    const ref = 'https://www.bilibili.com/video/' + (bvid || ('av' + aid));
    const view = await HTTP.getText('https://api.bilibili.com/x/web-interface/view?' + idq, UA_PC, ref, cookie);
    if (!view.ok) return null;
    const jb = TextKit.unescape(view.body);
    const jbv = TextKit.grab(jb, '"bvid":"(BV[0-9A-Za-z]{10})"');
    if (jbv) { bvid = jbv; idq = 'bvid=' + bvid; }
    let vj = null;
    try { vj = JSON.parse(jb); } catch (e) { vj = null; }
    const d = (vj && vj.data) || {};
    const item = newItem('bilibili');
    item.referer = 'https://www.bilibili.com/';
    item.title = TextKit.grab(jb, '"title":"([^"]{1,200})');
    item.author = (d.owner && d.owner.name) || TextKit.grab(jb, '"name":"([^"]{1,40})');
    item.cover = d.pic || TextKit.grab(jb, '"pic":"([^"]+)"');
    const dur = TextKit.grab(jb, '"duration":(\\d{1,6})');
    if (dur) item.durationSec = Number(dur);
    let cid = String(d.cid || TextKit.grab(jb, '"cid":(\\d+)') || '');
    // 分P：按链接里的 ?p=N 选中对应分P 的 cid
    const psStr = TextKit.grab(url, '[?&]p=(\\d+)');
    const pIdx = psStr ? Math.max(1, Number(psStr)) : 1;
    const pages = d.pages || [];
    if (pages.length >= pIdx && pages[pIdx - 1] && pages[pIdx - 1].cid) cid = String(pages[pIdx - 1].cid);
    else {
      const pgAt = jb.indexOf('"pages":[');
      if (pgAt >= 0) {
        const pgEnd = jb.indexOf(']', pgAt);
        if (pgEnd > pgAt) {
          const pCids = TextKit.grabAll(jb.slice(pgAt, pgEnd), '"cid":(\\d+)');
          if (pCids.length) cid = pCids.length >= pIdx ? pCids[pIdx - 1] : pCids[0];
        }
      }
    }
    if (pIdx > 1) item.title = item.title + ' P' + pIdx;
    if (!cid) return null;

    // 合集（ugc_season）优先，否则多 P
    let cols = [];
    let colTitle = '';
    const season = d.ugc_season;
    if (season && Array.isArray(season.sections)) {
      for (const sec of season.sections) {
        for (const ep of (sec.episodes || [])) {
          const arc = ep.arc || {};
          const epage = ep.page || {};
          const eb = ep.bvid || arc.bvid || '';
          const ecn = ep.cid || epage.cid || arc.cid || 0;
          const ean = ep.aid || arc.aid || 0;
          const et = ep.title || arc.title || '';
          const edur = arc.duration || ep.duration || epage.duration || 0;
          const ecov = ep.cover || arc.pic || '';
          if (ecn > 0 && (eb || ean)) {
            cols.push({ title: et, bvid: eb, cid: String(ecn), aid: String(ean), page: 0, durationSec: edur, cover: ecov });
          }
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
          title: pg.part || ('第 ' + (pg.page || (pi + 1)) + ' P'),
          bvid, cid: String(pg.cid), aid: d.aid ? String(d.aid) : '',
          page: pg.page || (pi + 1), durationSec: pg.duration || 0, cover: item.cover
        });
      }
    }

    // 同时请求单流（匿名最高 720P）与 DASH（登录后 1080P 及以上），统一按画质排序并保留备用线路
    const state = { variants: [], audio: null };
    const playUrl = 'https://api.bilibili.com/x/player/playurl?' + idq + '&cid=' + cid +
      '&qn=112&fnval=1&fnver=0&fourk=1';
    const play = await HTTP.getText(playUrl, UA_PC, ref, cookie);
    if (play.ok) {
      let pj = null;
      try { pj = JSON.parse(play.body); } catch (e) { pj = null; }
      if (pj && pj.data) {
        Parser.biliCollectPlayData(pj.data, state);
      } else {
        // 兼容非标准 JSON 响应：按文本提取单流信息
        const q112 = Parser.biliQuality(play.body);
        let base = TextKit.grab(play.body, '"baseUrl":"([^"]+)"');
        if (!base) base = TextKit.grab(play.body, '"base_url":"([^"]+)"');
        if (!base) base = TextKit.grab(play.body, '"durl":\\[[^\\]]{0,4000}?"url":"([^"]+)"');
        if (!base) {
          const mp4s = TextKit.grabAll(play.body, '(https?://[^"\\\\s]+?\\.mp4[^"\\\\s]*)');
          if (mp4s.length) base = mp4s[0];
        }
        if (base) {
          base = TextKit.unescape(base);
          const szStr = TextKit.grab(play.body, '"durl":[^\\]]{0,2000}?"size":(\\d{6,})');
          const sz = szStr ? Number(szStr) : 0;
          let lb = Parser.biliQName(q112 || 64);
          if (sz > 0) lb += ' · ' + (Math.round(sz / 1048576 * 10) / 10) + 'MB';
          state.variants.push(mkVariant(lb + ' · 单流含音轨', base, { height: Parser.biliHeightOfQ(q112 || 64) }));
        }
      }
    }
    const dashUrl = 'https://api.bilibili.com/x/player/playurl?' + idq + '&cid=' + cid +
      '&qn=127&fnval=4048&fnver=0&fourk=1';
    const dr = await HTTP.getText(dashUrl, UA_PC, ref, cookie);
    if (dr.ok) {
      let pd = null;
      try { pd = JSON.parse(dr.body); } catch (e) { pd = null; }
      if (pd && pd.data) Parser.biliCollectPlayData(pd.data, state);
    }
    const built = Parser.biliItemFromState(state, {
      bvid, t: item.title, dur: item.durationSec, author: item.author, cover: item.cover
    });
    if (built) {
      item.variants = built.variants;
      item.videoUrl = built.videoUrl;
      item.audioUrl = built.audioUrl || '';
      item.noWatermark = true;
    }
    if (cols.length > 1) {
      item.collection = cols;
      item.collectionTitle = colTitle || '合集';
    }
    return item;
  }

  /** B 站番剧/影视：ep/ss 链接走 PGC 接口取剧集信息与多档播放地址 */
  static async parseBiliBangumi(url, epId, ssId, cookie) {
    const vq = epId ? ('ep_id=' + epId) : ('season_id=' + ssId);
    const vresp = await HTTP.getText('https://api.bilibili.com/pgc/view/web/season?' + vq, UA_PC,
      'https://www.bilibili.com/', cookie);
    if (!vresp.ok) return null;
    const vb = TextKit.unescape(vresp.body);
    if (vb.indexOf('"code":0') < 0 && vb.indexOf('"code": 0') < 0) return null;
    let bvid = '', cid = '', epForPlay = epId;
    if (epId) {
      const em = new RegExp('"cid":(\\d+)[\\s\\S]{0,300}?"ep_id":' + epId).exec(vb);
      if (em) {
        cid = em[1];
        const pos = em.index;
        const pre = vb.slice(Math.max(0, pos - 700), pos);
        bvid = TextKit.grab(pre, '"bvid":"(BV[0-9A-Za-z]{10})"');
      }
    }
    if (!cid) {
      cid = TextKit.grab(vb, '"cid":(\\d+)');
      bvid = TextKit.grab(vb, '"bvid":"(BV[0-9A-Za-z]{10})"');
    }
    if (!epForPlay) epForPlay = TextKit.grab(vb, '"ep_id":(\\d+)');
    if (!cid) return null;
    const seasonTitle = TextKit.grab(vb, '"season_title":"([^"]{1,120})"');
    let epTitle = '';
    if (epId) {
      const em2 = new RegExp('"ep_id":' + epId + '[\\s\\S]{0,500}?"long_title":"([^"]{1,120})"').exec(vb);
      if (em2) epTitle = em2[1];
    }
    if (!epTitle) epTitle = TextKit.grab(vb, '"long_title":"([^"]{1,120})"');
    const item = newItem('bilibili');
    item.referer = 'https://www.bilibili.com/';
    item.title = seasonTitle ? (epTitle ? seasonTitle + ' · ' + epTitle : seasonTitle) : epTitle;
    item.cover = TextKit.grab(vb, '"cover":"([^"]+)"');
    const dur = TextKit.grab(vb, '"duration":(\\d{3,9})');
    if (dur) item.durationSec = Math.floor(Number(dur) / 1000);
    const playUrl = 'https://api.bilibili.com/pgc/player/web/playurl?ep_id=' + epForPlay +
      '&cid=' + cid + '&qn=112&fnval=1&fnver=0&fourk=1';
    const play = await HTTP.getText(playUrl, UA_PC, url, cookie);
    if (!play.ok) return null;
    const q112 = Parser.biliQuality(play.body);
    const label = Parser.biliQName(q112);
    let base = TextKit.grab(play.body, '"baseUrl":"([^"]+)"');
    if (!base) base = TextKit.grab(play.body, '"durl":\\[[^\\]]{0,4000}?"url":"([^"]+)"');
    if (base) {
      item.videoUrl = base;
      item.variants.push(mkVariant(label + ' · 单流含音轨', base));
      item.noWatermark = true;
    }
    return item;
  }

  static biliQuality(body) {
    const q = TextKit.grab(body, '"quality":(\\d{2,3})');
    return q ? Number(q) : 0;
  }

  /** B站合集/分P 单集解析 */
  static async parseBiliEpisode(part, cookie) {
    if (!part.cid || (!part.bvid && !part.aid)) return null;
    const ref = 'https://www.bilibili.com/video/' + (part.bvid || '');
    const key = part.aid && part.aid !== '0' ? ('avid=' + part.aid) : ('bvid=' + part.bvid);
    const base = 'https://api.bilibili.com/x/player/playurl?' + key + '&cid=' + part.cid + '&fnver=0&fourk=1';
    const state = { variants: [], audio: null };
    const rs = [
      await HTTP.getText(base + '&qn=112&fnval=1', UA_PC, ref, cookie || ''),
      await HTTP.getText(base + '&qn=127&fnval=4048', UA_PC, ref, cookie || '')
    ];
    for (const resp of rs) {
      if (!resp.ok) continue;
      let pj = null;
      try { pj = JSON.parse(resp.body); } catch (e) { pj = null; }
      if (pj && pj.data) Parser.biliCollectPlayData(pj.data, state);
    }
    const item = Parser.biliItemFromState(state, {
      bvid: part.bvid, t: part.title || part.bvid, dur: part.durationSec || 0, cover: part.cover || ''
    });
    return item;
  }

  /* ---------------- 今日头条微头条 ---------------- */
  static async parseToutiao(url, cookie) {
    let resp = await HTTP.getText(url, UA_IOS, url, cookie);
    if (!resp.ok || resp.body.length < 200) resp = await HTTP.getText(url, UA_PC, url, cookie);
    if (!resp.ok || resp.body.length < 200) return null;
    let raw = resp.body;
    try {
      raw = decodeURIComponent(raw.replace(/%(?![0-9A-Fa-f]{2})/g, '%25'));
    } catch (e) { /* keep original */ }
    const body = TextKit.unescape(raw);
    const item = newItem('toutiao');
    item.referer = url;
    item.noWatermark = true;
    let title = TextKit.grab(body, '<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']+)["\']');
    if (!title) title = TextKit.grab(body, '<title>([^<]{1,200})</title>');
    item.title = TextKit.cleanTitle(title);
    if (!item.title) item.title = '今日头条图文';
    let author = TextKit.grab(body, '"user"\\s*:\\s*\\{\\s*"info"\\s*:\\s*\\{[^}]{0,600}?"name"\\s*:\\s*"([^"]{1,40})"');
    if (!author) {
      const ogDesc = TextKit.grab(body, '<meta[^>]+property=["\']og:description["\'][^>]+content=["\']([^"\']{1,80})["\']');
      const cut = ogDesc.indexOf('发布了一条');
      if (cut > 0 && cut <= 24) author = ogDesc.slice(0, cut);
    }
    item.author = author;
    for (const key of ['main_url', 'backup_url_1', 'video_url', 'play_url']) {
      if (item.videoUrl) break;
      const vraw = TextKit.grab(body, '"' + key + '"\\s*:\\s*"([^"]{8,})"');
      if (!vraw) continue;
      let vu = vraw;
      if (vu.indexOf('http') !== 0) vu = Parser.decodeB64Text(vraw);
      if (vu.indexOf('http') === 0 && (vu.indexOf('.mp4') >= 0 || vu.indexOf('.m3u8') >= 0 || vu.indexOf('video') >= 0)) {
        item.videoUrl = vu;
        item.variants.push(mkVariant('视频直链', vu));
      }
    }
    if (!item.cover) item.cover = TextKit.grab(body, '"poster_url"\\s*:\\s*"([^"]+)"');
    let arr = Parser.jsonArrayBody(body, 'largeImageList');
    if (!arr) arr = Parser.jsonArrayBody(body, 'imageList');
    if (arr) {
      const urls = TextKit.grabAll(arr, '"url"\\s*:\\s*"([^"]+toutiaoimg\\.com[^"]+)"');
      for (let i = 0; i < urls.length && item.images.length < 12; i++) {
        let u = urls[i];
        if (u.indexOf('//') === 0) u = 'https:' + u;
        if (u.indexOf('http') === 0 && item.images.indexOf(u) < 0) item.images.push(u);
      }
    }
    if (item.images.length === 0) {
      let ogi = TextKit.grab(body, '<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']');
      if (!ogi) ogi = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']');
      if (ogi) {
        if (ogi.indexOf('//') === 0) ogi = 'https:' + ogi;
        if (ogi.indexOf('user-avatar') < 0 && ogi.indexOf('toutiaoimg.com') >= 0) item.images.push(ogi);
      }
    }
    if (item.images.length > 0) item.cover = item.images[0];
    if (item.videoUrl) return item;
    if (item.images.length === 0) return null;
    return item;
  }

  static decodeB64Text(raw) {
    try {
      let t = String(raw || '').replace(/-/g, '+').replace(/_/g, '/');
      while (t.length % 4 !== 0) t += '=';
      return Buffer.from(t, 'base64').toString('utf8');
    } catch (e) { return ''; }
  }

  static jsonArrayBody(body, key) {
    const marker = '"' + key + '":[';
    const st = body.indexOf(marker);
    if (st < 0) return '';
    const begin = st + marker.length;
    let depth = 1, inStr = false, esc = false;
    for (let i = begin; i < body.length; i++) {
      const ch = body.charAt(i);
      if (inStr) {
        if (esc) esc = false;
        else if (ch === '\\') esc = true;
        else if (ch === '"') inStr = false;
      } else if (ch === '"') inStr = true;
      else if (ch === '[' || ch === '{') depth++;
      else if (ch === ']' || ch === '}') {
        depth--;
        if (depth === 0) return body.slice(begin, i);
      }
    }
    return '';
  }

  static addPageImage(out, raw) {
    let u = String(raw || '').trim();
    if (u.length < 8 || out.length >= 12) return;
    if (u.indexOf('//') === 0) u = 'https:' + u;
    if (u.indexOf('http') !== 0) return;
    const low = u.toLowerCase();
    if (low.indexOf('.ico') >= 0 || low.indexOf('avatar') >= 0 || low.indexOf('/logo') >= 0 ||
      low.indexOf('favicon') >= 0) return;
    if (out.indexOf(u) < 0) out.push(u);
  }

  static collectPageImages(body) {
    const out = [];
    const metas = [
      '<meta[^>]+property=["\']og:image(?::secure_url|:url)?["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image(?::secure_url|:url)?["\']',
      '<meta[^>]+name=["\']twitter:image(?::src)?["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+name=["\']twitter:image(?::src)?["\']',
      '<meta[^>]+itemprop=["\']image["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+itemprop=["\']image["\']'
    ];
    for (const pat of metas) Parser.addPageImage(out, TextKit.grab(body, pat));
    Parser.addPageImage(out, TextKit.grab(body, '"image"\\s*:\\s*"([^"]+)"'));
    const jarr = TextKit.grab(body, '"image"\\s*:\\s*\\[([^\\]]{1,3000})\\]');
    if (jarr) {
      for (const u of TextKit.grabAll(jarr, '"([^"]+)"')) {
        if (out.length >= 12) break;
        if (u.indexOf('http') === 0 || u.indexOf('//') === 0) Parser.addPageImage(out, u);
      }
    }
    for (const key of ['images', 'imageList', 'largeImageList', 'pics']) {
      if (out.length >= 12) break;
      const arr = Parser.jsonArrayBody(body, key);
      if (!arr) continue;
      const urls = TextKit.grabAll(arr, '"url"\\s*:\\s*"([^"]+)"');
      if (urls.length) {
        for (const u of urls) {
          if (out.length >= 12) break;
          Parser.addPageImage(out, u);
        }
      } else {
        for (const u of TextKit.grabAll(arr, '"([^"]+)"')) {
          if (out.length >= 12) break;
          if (u.indexOf('http') === 0) Parser.addPageImage(out, u);
        }
      }
    }
    return out;
  }

  static pageLooksPlayable(body) {
    return body.indexOf('.mp4') >= 0 || body.indexOf('.m3u8') >= 0 || body.indexOf('playAddr') >= 0 ||
      body.indexOf('playable_url') >= 0 || body.indexOf('video_url') >= 0 ||
      body.indexOf('contentUrl') >= 0 || body.indexOf('playUrl') >= 0 || body.indexOf('og:video') >= 0;
  }

  static hlsLabel(shortSide) {
    if (shortSide >= 2000) return '4K';
    if (shortSide >= 1400) return '2K';
    if (shortSide >= 1000) return '1080P';
    if (shortSide >= 700) return '720P';
    if (shortSide >= 500) return '540P';
    if (shortSide >= 440) return '480P';
    return shortSide + 'P';
  }
  static qualityScore(u) {
    const s = String(u || '').toLowerCase().split('?')[0].split('#')[0];
    if (s.indexOf('2160') >= 0 || s.indexOf('4k') >= 0) return 60;
    if (s.indexOf('1440') >= 0 || s.indexOf('2k') >= 0) return 50;
    if (s.indexOf('1080') >= 0) return 40;
    if (s.indexOf('720') >= 0) return 30;
    if (s.indexOf('540') >= 0) return 20;
    if (s.indexOf('480') >= 0) return 15;
    if (s.indexOf('360') >= 0) return 10;
    return 0;
  }
  static qualityLabel(u) {
    const s = String(u || '').toLowerCase().split('?')[0].split('#')[0];
    if (s.indexOf('2160') >= 0 || s.indexOf('4k') >= 0) return '4K';
    if (s.indexOf('1440') >= 0 || s.indexOf('2k') >= 0) return '2K';
    if (s.indexOf('1080') >= 0) return '1080P';
    if (s.indexOf('720') >= 0) return '720P';
    if (s.indexOf('540') >= 0) return '540P';
    if (s.indexOf('480') >= 0) return '480P';
    if (s.indexOf('360') >= 0) return '360P';
    return '视频直链';
  }

  /**
   * 解析 HLS 主清单的多档清晰度：按短边去重降序，最多 6 档；
   * 最高档沿用 master URL，其余档追加 #ykh=短边 供下载器选流。
   */
  static async addHlsVariants(masterUrl, referer, cookie, item) {
    try {
      const mr = await HTTP.getText(masterUrl, UA_PC, referer, cookie);
      if (!mr.ok || mr.body.length === 0) return false;
      const hlsHeights = [];
      let pendingLine = '';
      for (const rawLine of mr.body.split('\n')) {
        const ln = rawLine.trim();
        if (ln.indexOf('#EXT-X-STREAM-INF') === 0) pendingLine = ln;
        else if (ln.length > 0 && ln.indexOf('#') !== 0 && pendingLine.length > 0) {
          const tagLine = pendingLine;
          pendingLine = '';
          const resM = /RESOLUTION=(\d+)x(\d+)/.exec(tagLine);
          if (resM) {
            const rw = parseInt(resM[1], 10), rh = parseInt(resM[2], 10);
            const sh = rw < rh ? rw : rh;
            if (sh > 0 && hlsHeights.indexOf(sh) < 0) hlsHeights.push(sh);
          }
        }
      }
      if (hlsHeights.length < 2) return false;
      hlsHeights.sort((a, b) => b - a);
      const maxHls = Math.min(6, hlsHeights.length);
      for (let hv = 0; hv < maxHls; hv++) {
        const vu = hv === 0 ? masterUrl : (masterUrl + '#ykh=' + hlsHeights[hv]);
        item.variants.push(mkVariant(Parser.hlsLabel(hlsHeights[hv]), vu));
      }
      item.videoUrl = masterUrl;
      return item.variants.length > 0;
    } catch (e) {
      return false;
    }
  }

  /* ---------------- 通用网页 / 自定义接口 ---------------- */
  static async parseByPage(url, platform, cookie) {
    let resp = await HTTP.getText(url, UA_PC, url, cookie);
    const pcHasMedia = resp.ok && Parser.pageLooksPlayable(resp.body);
    if (!resp.ok || resp.body.length < 200 || !pcHasMedia) {
      // PC 页面是空壳 SPA 或不含播放字段时，移动端 SSR 页面往往能直接带出直链
      const mr = await HTTP.getText(url, UA_IOS, url, cookie);
      if (mr.ok && (mr.body.length > resp.body.length || (!pcHasMedia && Parser.pageLooksPlayable(mr.body)))) {
        resp = mr;
      }
    }
    if (!resp.ok) return null;
    const body = TextKit.unescape(resp.body);
    const item = newItem(platform);
    item.referer = url;
    item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>');
    if (!item.title) item.title = TextKit.grab(body, '"title":"([^"]{1,120})');
    if (!item.title) item.title = TextKit.grab(body, '<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']{1,120})["\']');
    if (!item.title) item.title = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']{1,120})["\'][^>]+property=["\']og:title["\']');
    if (!item.title) item.title = TextKit.grab(body, '<meta[^>]+name=["\']twitter:title["\'][^>]+content=["\']([^"\']{1,120})["\']');
    if (!item.title) item.title = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']{1,120})["\'][^>]+name=["\']twitter:title["\']');
    if (!item.title) item.title = TextKit.grab(body, '"@type"\\s*:\\s*"VideoObject"[\\s\\S]{0,3000}?"name"\\s*:\\s*"([^"]{1,120})');
    if (platform === 'acfun') {
      const acDesc = TextKit.grab(body, '<meta[^>]+name=["\']description["\'][^>]+content=["\']([^"\']{1,200})["\']');
      if (acDesc) {
        const acComma = acDesc.indexOf(',');
        item.title = acComma > 0 ? acDesc.slice(0, acComma) : acDesc;
      }
    }
    item.author = TextKit.grab(body, '"nickname":"([^"]{1,40})');
    if (!item.author) item.author = TextKit.grab(body, '"author"\\s*:\\s*"([^"]{1,40})"');
    if (!item.author) item.author = TextKit.grab(body, '"author_name"\\s*:\\s*"([^"]{1,40})"');
    if (!item.author) item.author = TextKit.grab(body, '<meta[^>]+name=["\']author["\'][^>]+content=["\']([^"\']{1,40})["\']');
    if (!item.author) item.author = TextKit.grab(body, '"author"\\s*:\\s*\\{[\\s\\S]{0,300}?"name"\\s*:\\s*"([^"]{1,40})"');
    if (!item.author && platform === 'acfun') item.author = TextKit.grab(body, '"user"\\s*:\\s*\\{[\\s\\S]{0,4000}?"name"\\s*:\\s*"([^"]{1,40})"');
    item.cover = TextKit.grab(body, '"cover":"([^"]+)"');
    if (!item.cover) item.cover = TextKit.grab(body, '"thumbnailUrl"\\s*:\\s*"([^"]+)"');
    if (!item.cover) item.cover = TextKit.grab(body, '"thumbnailUrl"\\s*:\\s*\\["([^"]+)"');
    if (!item.cover) item.cover = TextKit.grab(body, '"thumbnail_url"\\s*:\\s*"([^"]+)"');
    if (!item.cover) item.cover = TextKit.grab(body, '<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']');
    if (!item.cover) item.cover = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']');
    if (!item.cover) item.cover = TextKit.grab(body, '<meta[^>]+property=["\']og:image:secure_url["\'][^>]+content=["\']([^"\']+)["\']');
    if (!item.cover) item.cover = TextKit.grab(body, '"poster"\\s*:\\s*"([^"]+)"');
    if (item.cover.indexOf('//') === 0) item.cover = 'https:' + item.cover;

    const mp4s = TextKit.grabAll(body, '((?:https?:)?//[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
    const mp4Cands = [];
    const mp4Scores = [];
    for (const raw of mp4s) {
      let c = raw;
      if (c.indexOf('//') === 0) c = 'https:' + c;
      const clean = c.replace('playwm', 'play');
      if (mp4Cands.indexOf(clean) >= 0) continue;
      mp4Cands.push(clean);
      mp4Scores.push(Parser.qualityScore(clean));
    }
    for (let i = 0; i < mp4Cands.length; i++) {
      for (let j = i + 1; j < mp4Cands.length; j++) {
        if (mp4Scores[j] > mp4Scores[i]) {
          [mp4Cands[i], mp4Cands[j]] = [mp4Cands[j], mp4Cands[i]];
          [mp4Scores[i], mp4Scores[j]] = [mp4Scores[j], mp4Scores[i]];
        }
      }
    }
    // og:video 是页面声明的权威播放地址，优先于页面里可能混入的广告/预览 MP4
    let ogv = TextKit.grab(body, '<meta[^>]+property=["\']og:video(?::url|:secure_url)?["\'][^>]+content=["\']([^"\']+)["\']');
    if (!ogv) ogv = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:video(?::url|:secure_url)?["\']');
    if (!ogv) ogv = TextKit.grab(body, '<meta[^>]+property=["\']twitter:player:stream["\'][^>]+content=["\']([^"\']+)["\']');
    if (!ogv) ogv = TextKit.grab(body, '<meta[^>]+name=["\']twitter:player:stream["\'][^>]+content=["\']([^"\']+)["\']');
    if (!ogv) ogv = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+name=["\']twitter:player:stream["\']');
    if (ogv.indexOf('//') === 0) ogv = 'https:' + ogv;
    const ogvOk = ogv.indexOf('http') === 0 && (ogv.indexOf('.mp4') >= 0 || ogv.indexOf('.m3u8') >= 0 || ogv.indexOf('video') >= 0);
    let best = ogvOk ? ogv : '';
    if (!best && mp4Cands.length > 0) best = mp4Cands[0];
    if (!best) {
      let cu = TextKit.grab(body, '"contentUrl"\\s*:\\s*"([^"]+)"');
      if (!cu) cu = TextKit.grab(body, '"video_url"\\s*:\\s*"([^"]+)"');
      if (cu.indexOf('//') === 0) cu = 'https:' + cu;
      if (cu.length > 8 && cu.indexOf('http') === 0) best = cu;
    }
    if (!best) {
      const playKeys = ['playAddr', 'downloadAddr', 'playable_url_quality_hd', 'playable_url',
        'browser_native_hd_url', 'browser_native_sd_url', 'hd_src', 'sd_src', 'playUrl', 'play_url', 'videoUrl',
        'playbackUrl', 'hlsUrl', 'hls_url', 'masterUrl', 'master_url', 'mp4Url', 'mp4_url',
        'videoUrlHd', 'videoUrlSd', 'video_url_hd', 'video_url_sd', 'playUrlHd', 'playUrlSd', 'video_addr'];
      for (const key of playKeys) {
        if (best) break;
        let pv = TextKit.grab(body, '"' + key + '"\\s*:\\s*"([^"]+)"');
        if (pv.indexOf('//') === 0) pv = 'https:' + pv;
        if (pv.length > 8 && pv.indexOf('http') === 0) best = pv;
      }
    }
    if (!best) {
      let tagv = TextKit.grab(body, '<video[^>]+src=["\'](https?://[^"\']+)["\']');
      if (!tagv) tagv = TextKit.grab(body, '<source[^>]+src=["\'](https?://[^"\']+)["\']');
      if (tagv.indexOf('//') === 0) tagv = 'https:' + tagv;
      if (tagv.indexOf('http') === 0 && tagv.indexOf('blob:') < 0) best = tagv;
    }
    if (best && body.indexOf('.m3u8') >= 0 && (platform === 'acfun' || mp4Cands.length <= 1)) best = '';
    if (best) {
      item.videoUrl = best.replace('playwm', 'play');
      item.noWatermark = best.indexOf('watermark') < 0 && best.indexOf('playwm') < 0;
      if (mp4Cands.length > 0) {
        const dupSeen = [];
        const seenUrls = [];
        // 默认直链（如 og:video）必须排在第一个候选，保证界面默认选中的画质一致
        if (item.videoUrl && mp4Cands[0] !== item.videoUrl) {
          const bq = Parser.qualityScore(item.videoUrl);
          const bl = Parser.qualityLabel(item.videoUrl, bq);
          item.variants.push(mkVariant(bl, item.videoUrl));
          dupSeen.push(bl);
          seenUrls.push(item.videoUrl);
        }
        for (let vi = 0; vi < mp4Cands.length && item.variants.length < 6; vi++) {
          const vu = mp4Cands[vi];
          if (seenUrls.indexOf(vu) >= 0) continue;
          const rawQ = Parser.qualityLabel(vu, mp4Scores[vi]);
          if (mp4Scores[vi] > 0 && dupSeen.indexOf(rawQ) >= 0) continue;
          dupSeen.push(rawQ);
          seenUrls.push(vu);
          item.variants.push(mkVariant(rawQ, vu));
        }
      } else {
        item.variants.push(mkVariant('视频直链', item.videoUrl));
      }
    } else {
      const m3u8s = TextKit.grabAll(body, '((?:https?:)?//[^"\\\\s]+?\\.m3u8[^"\\\\s]*)');
      const m3uCands = [];
      const m3uRanks = [];
      for (const raw of m3u8s) {
        let mu = raw;
        if (mu.indexOf('//') === 0) mu = 'https:' + mu;
        if (mu.length < 12 || mu.indexOf('m3u8') < 0 || m3uCands.indexOf(mu) >= 0) continue;
        const lowMu = mu.toLowerCase();
        const isMaster = lowMu.indexOf('master') >= 0 || lowMu.indexOf('index') >= 0;
        let rank = Parser.qualityScore(mu) * 10 + (isMaster ? 100 : 0);
        rank += lowMu.indexOf('hevc') >= 0 ? -2 : 1;
        m3uCands.push(mu);
        m3uRanks.push(rank);
      }
      for (let i = 0; i < m3uCands.length; i++) {
        for (let j = i + 1; j < m3uCands.length; j++) {
          if (m3uRanks[j] > m3uRanks[i]) {
            [m3uCands[i], m3uCands[j]] = [m3uCands[j], m3uCands[i]];
            [m3uRanks[i], m3uRanks[j]] = [m3uRanks[j], m3uRanks[i]];
          }
        }
      }
      if (m3uCands.length > 0) {
        const bestM3u = m3uCands[0];
        item.videoUrl = bestM3u;
        item.noWatermark = true;
        const added = await Parser.addHlsVariants(bestM3u, url, cookie, item);
        const candVars = [];
        const labelsSeen = [];
        for (const cu of m3uCands) {
          if (candVars.length >= 6) break;
          const cq = Parser.qualityScore(cu);
          if (cq <= 0) continue;
          const cl = Parser.qualityLabel(cu, cq);
          if (labelsSeen.indexOf(cl) >= 0) continue;
          labelsSeen.push(cl);
          candVars.push(mkVariant(cl, cu));
        }
        if (candVars.length > 0 && (!added || candVars.length > item.variants.length)) {
          item.variants = candVars;
          item.videoUrl = item.variants[0].url;
        } else if (!added && candVars.length === 0) {
          const hq = Parser.qualityScore(bestM3u);
          const hlabel = hq > 0 ? ('HLS · ' + Parser.qualityLabel(bestM3u, hq)) : 'HLS 流';
          item.variants.push(mkVariant(hlabel, bestM3u));
        }
      }
    }
    if (!item.videoUrl && item.images.length === 0) {
      const gpics = Parser.collectPageImages(body);
      for (let gi = 0; gi < gpics.length && item.images.length < 12; gi++) item.images.push(gpics[gi]);
      if (item.images.length > 0 && !item.cover) item.cover = item.images[0];
    }
    const ogDur = TextKit.grab(body, '<meta[^>]+property=["\']og:video:duration["\'][^>]+content=["\'](\\d{1,6})["\']');
    if (ogDur) item.durationSec = Number(ogDur);
    else if (!item.durationSec) {
      const jd = TextKit.grab(body, '"duration"\\s*:\\s*(\\d{1,6})');
      if (jd) item.durationSec = Number(jd);
    }
    item.title = TextKit.cleanTitle(item.title);
    return item;
  }

  static async tryCustomApi(url, platform, api, cookie) {
    let endpoint = api;
    if (endpoint.indexOf('{url}') >= 0) endpoint = endpoint.replace('{url}', TextKit.encode(url));
    else endpoint += (endpoint.indexOf('?') >= 0 ? '&' : '?') + 'url=' + TextKit.encode(url);
    const resp = await HTTP.getText(endpoint, UA_PC, '', cookie);
    if (!resp.ok) return null;
    try {
      let obj = JSON.parse(resp.body);
      if (obj && obj.data) obj = obj.data;
      const item = newItem(platform);
      item.referer = 'https://www.douyin.com/';
      item.title = obj.title || obj.desc || '';
      item.author = obj.author || obj.nickname || '';
      item.cover = obj.cover || '';
      item.videoUrl = obj.video_url || obj.videoUrl || obj.play_url || obj.url || '';
      if (Array.isArray(obj.images)) item.images = obj.images;
      if (item.videoUrl) {
        item.noWatermark = true;
        item.variants.push(mkVariant('解析直链', item.videoUrl));
      }
      if (!item.videoUrl && item.images.length === 0) return null;
      return item;
    } catch (e) {
      return null;
    }
  }

  /** 解析页面 HTML 里的 YouTube 初始播放数据（桌面直取，失败由 webparse 兜底） */
  static parseYoutubeHtml(html) {
    const idx = html.indexOf('ytInitialPlayerResponse');
    if (idx < 0) return null;
    const obj = extractJsonAfter(html, idx);
    if (!obj) return null;
    const pr = obj;
    const ps = pr.playabilityStatus || {};
    if (ps.status !== 'OK') return null;
    const vd = pr.videoDetails || {};
    const sd = pr.streamingData || {};
    const v = [], ad = [], mx = [];
    for (const f of (sd.adaptiveFormats || [])) {
      const mu = String(f.mimeType || '');
      const u = String(f.url || '');
      if (u.length < 10) continue;
      const one = { h: f.height || 0, w: f.width || 0, b: f.bitrate || 0, u, m: mu };
      if (mu.indexOf('video/') === 0) v.push(one);
      else if (mu.indexOf('audio/') === 0) ad.push(one);
    }
    for (const g of (sd.formats || [])) {
      if (String(g.url || '').length > 10) mx.push({ h: g.height || 0, w: g.width || 0, b: g.bitrate || 0, u: String(g.url), m: String(g.mimeType || '') });
    }
    return Parser.buildFromYoutube({
      st: ps.status, t: vd.title || '', by: vd.author || '', dur: Number(vd.lengthSeconds || 0),
      th: ((vd.thumbnail && vd.thumbnail.thumbnails) || []).slice(-1)[0]?.url || '',
      v, aud: ad, mx, hls: sd.hlsManifestUrl || ''
    }, '');
  }

  /** 解析 YT_JS / YT_INNER_JS 返回的原始 JSON（略） */
  static buildFromYoutube(raw, pot) {
    if (!raw || raw.length < 8 || raw === 'null' || String(raw).indexOf('ERR:') === 0) return null;
    let r;
    try { r = JSON.parse(raw); } catch (e) { return null; }
    if (r.st !== 'OK') return null;
    const potUse = pot || r.pot || '';
    const withPot = (u) => {
      const s = String(u || '');
      if (s.length < 10 || potUse.length < 20 || s.indexOf('pot=') >= 0) return s;
      return s + (s.indexOf('?') >= 0 ? '&' : '?') + 'pot=' + potUse;
    };
    const hlsU = String(r.hls || '');
    const vs = (r.v || []).filter((x) => String(x.m || '').indexOf('video/mp4') >= 0);
    const mx = (r.mx || []).filter((x) => String(x.m || '').indexOf('video/mp4') >= 0);
    const as = (r.aud || []).filter((x) => String(x.m || '').indexOf('audio/mp4') >= 0);
    let bestAudio = '', bestBw = 0;
    for (const a of as) {
      if ((a.u || '').length > 10 && (a.b || 0) > bestBw) { bestBw = a.b || 0; bestAudio = a.u; }
    }
    const item = newItem('youtube');
    item.referer = 'https://www.youtube.com/';
    item.title = String(r.t || '视频').slice(0, 60);
    item.author = r.by || '';
    item.cover = r.th || '';
    item.durationSec = r.dur || 0;
    item.noWatermark = true;

    // HLS 多档（YtNative 返回 hlsv）：同分辨率优先 h264，再按高度/码率降序
    if (hlsU.length > 20) {
      const hlsv = Array.isArray(r.hlsv) ? r.hlsv : [];
      if (hlsv.length > 0) {
        const sorted = hlsv.slice().sort((a, b) => {
          const xa = String(a.c || '').indexOf('avc1') >= 0;
          const xb = String(b.c || '').indexOf('avc1') >= 0;
          if (xa !== xb) return xa ? -1 : 1;
          const ha = Number(a.h) || 0, hb = Number(b.h) || 0;
          if (hb !== ha) return hb - ha;
          return (Number(b.bw) || 0) - (Number(a.bw) || 0);
        });
        const seenH = new Set();
        let vp9Drop = 0;
        for (const g of sorted) {
          const h = Number(g.h) || 0, w = Number(g.w) || 0;
          if (h <= 0 || seenH.has(h)) continue;
          seenH.add(h);
          const u = String(g.u || '');
          const a = String(g.a || '');
          const ck = String(g.c || '');
          if (u.length < 20) continue;
          if (ck && ck.indexOf('avc1') < 0) vp9Drop++;
          const url = a.length > 20 ? (u + '#' + a) : u;
          let lb = gearName(w > 0 && h > 0 ? Math.min(w, h) : h);
          if (w > 0 && h > 0) lb += ' · ' + w + '×' + h;
          if ((Number(g.bw) || 0) > 0) lb += ' · ' + (Math.round(Number(g.bw) / 1048576 * 10) / 10) + 'Mbps';
          if (ck && ck.indexOf('avc1') < 0) lb += ' · VP9';
          item.variants.push(mkVariant(lb, url, { height: h, bandwidth: Number(g.bw) || 0 }));
        }
        if (item.variants.length > 0) {
          item.videoUrl = item.variants[0].url;
          if (vp9Drop > 0) item.rawHint = '2K/4K 档为 VP9 编码，输出为 VP9-MP4（部分旧播放器不认）';
          return item;
        }
      }
      item.videoUrl = hlsU;
      item.variants.push(mkVariant('HLS · 音画合一 · 自动 1080P', hlsU));
      return item;
    }

    if (vs.length > 0 && bestAudio) {
      const sorted = vs.slice().sort((a, b) => (b.h || 0) - (a.h || 0) ||
        ((a.m || '').indexOf('avc1') >= 0 ? -1 : 0) - ((b.m || '').indexOf('avc1') >= 0 ? -1 : 0) || (b.b || 0) - (a.b || 0));
      const seen = new Set();
      for (const v of sorted) {
        const h = v.h || 0, w = v.w || 0;
        if (!v.u || seen.has(h)) continue;
        seen.add(h);
        let lb = gearName(w > 0 && h > 0 ? Math.min(w, h) : h);
        if (w > 0 && h > 0) lb += ' · ' + w + '×' + h;
        if (v.b > 0) lb += ' · ' + (Math.round(v.b / 1048576 * 10) / 10) + 'Mbps';
        if ((v.m || '').indexOf('av01') >= 0) lb += ' · AV1';
        item.variants.push(mkVariant(lb + ' · 音画分离', withPot(v.u), { height: h, bandwidth: v.b || 0 }));
      }
      item.audioUrl = withPot(bestAudio);
      if (item.variants.length) item.videoUrl = item.variants[0].url;
    } else if (mx.length > 0) {
      mx.sort((a, b) => (b.h || 0) - (a.h || 0) || (b.b || 0) - (a.b || 0));
      item.videoUrl = withPot(mx[0].u);
      item.variants.push(mkVariant(gearName(mx[0].h || 0) + ' · 单流含音轨', item.videoUrl, { height: mx[0].h || 0 }));
    }
    return item.variants.length ? item : null;
  }

  /** 微博 WEIBO_JS 回传结果 → MediaItem */
  static buildFromWeibo(raw) {
    if (!raw || raw.length < 6) return null;
    let r;
    try { r = JSON.parse(raw); } catch (e) { return null; }
    const vs = r.v || [];
    const imgs = r.imgs || [];
    if (vs.length === 0 && imgs.length === 0) return null;
    const item = newItem('weibo');
    item.referer = 'https://m.weibo.cn/';
    item.title = (r.t || '').slice(0, 60);
    item.author = r.a || '';
    item.cover = r.c || '';
    const rank = (q) => (q === 'hd' ? 800 : (Number(q) || 0));
    vs.sort((a, b) => rank(b.q) - rank(a.q));
    const seen = new Set();
    for (const v of vs) {
      const u = v.u || '';
      if (u.length < 10 || seen.has(u)) continue;
      seen.add(u);
      const q = v.q || '';
      const lb = q === '1080' ? '高清 1080P' : (q === '720' ? '标清 720P' : (q === 'hd' ? '高清' : '视频直链'));
      item.variants.push(mkVariant(lb, u));
      if (!item.videoUrl) { item.videoUrl = u; item.noWatermark = true; }
    }
    item.images = imgs.slice(0, 12);
    if (!item.cover && item.images.length) item.cover = item.images[0];
    return item;
  }

  /** 西瓜 XG_JS 回传结果 → MediaItem */
  static buildFromXigua(raw) {
    if (!raw || raw.length < 6) return null;
    let r;
    try { r = JSON.parse(raw); } catch (e) { return null; }
    const vs = r.v || [];
    if (vs.length === 0) return null;
    const item = newItem('xigua');
    item.referer = 'https://www.ixigua.com/';
    item.title = (r.t || '').slice(0, 60);
    item.author = r.a || '';
    item.cover = r.c || '';
    const seen = new Set();
    for (const v of vs) {
      const u = v.u || '';
      if (u.length < 10 || seen.has(u)) continue;
      seen.add(u);
      item.variants.push(mkVariant(v.q ? (v.q + ' · 西瓜视频') : '视频直链', u));
      if (!item.videoUrl) { item.videoUrl = u; item.noWatermark = true; }
    }
    return item;
  }

  /** 浏览器 EXTRACT_JS 回传结果 → MediaItem */
  static async buildFromWeb(raw, url) {
    if (!raw || raw.length < 6) return null;
    let res;
    try { res = JSON.parse(raw); } catch (e) { return null; }
    const uniq = [];
    for (let u of (res.u || [])) {
      const c1 = u.indexOf('.mp4');
      const c2 = u.indexOf('.m3u8');
      if (c1 > 0) u = u.slice(0, c1 + 4);
      else if (c2 > 0) u = u.slice(0, c2 + 5);
      if (u.indexOf('/playwm/') >= 0) u = u.split('/playwm/').join('/play/');
      if (u.length < 30 || uniq.indexOf(u) >= 0) continue;
      uniq.push(u);
    }
    const IMG_HOSTS = ['xhscdn', 'xiaohongshu', 'toutiaoimg', 'byteimg', 'pstatp', 'sinaimg', 'twimg', 'tumblr', 'hdslb', 'bilibili', 'ytimg', 'cdninstagram', 'fbcdn'];
    const imgOk = (u) => {
      if (!u || u.length < 20) return false;
      const low = u.toLowerCase();
      for (const h of IMG_HOSTS) if (low.indexOf(h) >= 0) return true;
      return !!(res.c && u === res.c);
    };
    const imgs = [];
    for (let u of (res.imgs || [])) {
      if (typeof u !== 'string') continue;
      u = u.trim();
      if (u.indexOf('//') === 0) u = 'https:' + u;
      if (!/^https?:\/\//i.test(u)) continue;
      if (!imgOk(u)) continue;
      if (imgs.indexOf(u) >= 0) continue;
      imgs.push(u);
      if (imgs.length >= 12) break;
    }
    if (uniq.length === 0 && imgs.length === 0) return null;
    const platform = Parser.detect(url);
    const item = newItem(platform);
    let title = res.t || '';
    title = title.replace(/\s*-\s*(抖音|快手|小红书|哔哩哔哩|bilibili|微博|西瓜视频|YouTube).*$/i, '');
    item.title = title.slice(0, 60);
    if ((res.c || '').length > 10) item.cover = res.c;
    item.noWatermark = true;
    item.referer = url;
    item.sourceUrl = url;
    if (uniq.length === 0) {
      item.images = imgs.slice(0, 12);
      if (!item.cover && item.images.length) item.cover = item.images[0];
      if (platform === 'xhs' || platform === 'kuaishou' || platform === 'weibo' || platform === 'toutiao') item.platformName = Parser.platformZh(platform);
      return item;
    }
    if (res.gears && res.gears.length > 0) {
      const gs = Parser.gearsToVariants(res.gears);
      if (gs.length > 0) {
        item.variants = gs;
        item.videoUrl = gs[0].url;
        return item;
      }
    }
    if (uniq[0].indexOf('aweme/v1/play') >= 0) {
      const vid = Parser.videoIdOf(uniq[0]);
      if (vid.length > 10) {
        const gears = await Parser.probeGears(vid);
        if (gears.length > 0) {
          item.variants = gears;
          item.videoUrl = gears[0].url;
          return item;
        }
      }
    }
    item.videoUrl = uniq[0];
    const max = Math.min(uniq.length, 5);
    for (let i = 0; i < max; i++) {
      item.variants.push(mkVariant(max === 1 ? '原始画质' : ('线路 ' + (i + 1)), uniq[i]));
    }
    return item;
  }
}

/** 从 HTML 里某个位置后按括号匹配抠出 JSON 对象 */
function extractJsonAfter(text, fromIdx) {
  const s = text.indexOf('{', fromIdx);
  if (s < 0) return null;
  let depth = 0, inStr = false, esc = false;
  for (let i = s; i < text.length; i++) {
    const c = text[i];
    if (inStr) {
      if (esc) esc = false;
      else if (c === '\\') esc = true;
      else if (c === '"') inStr = false;
      continue;
    }
    if (c === '"') inStr = true;
    else if (c === '{') depth++;
    else if (c === '}') {
      depth--;
      if (depth === 0) {
        try { return JSON.parse(text.slice(s, i + 1)); } catch (e) { return null; }
      }
    }
  }
  return null;
}

/* ---------------- 西瓜视频（m 站 SSR + AES-256-CBC 解密） ---------------- */
class XiguaParser {
  static async parse(url, cookie) {
    const m = /[0-9]{15,}/.exec(url);
    const gid = m ? m[0] : '';
    if (!gid) return null;
    const target = 'https://m.ixigua.com/video/' + gid + '/';
    const resp = await HTTP.getText(target, UA_IOS, 'https://m.ixigua.com/', cookie || '', 20000, {
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9'
    });
    if (!resp.ok) return null;
    const result = XiguaParser.ssrResult(resp.body);
    if (!result) return null;
    const blob = result.url || '';
    if (blob.length < 50) return null;
    const direct = XiguaParser.decryptXgUrl(blob);
    if (direct.length < 10 || direct.indexOf('http') !== 0) return null;
    const item = newItem('xigua');
    item.referer = 'https://m.ixigua.com/';
    item.title = String(result.title || '').slice(0, 40);
    item.author = (result.media_user && result.media_user.screen_name) || '';
    item.cover = result.cover_image_url || '';
    if (result.duration > 0) item.durationSec = Math.round(result.duration);
    const defs = result.definition || [];
    item.variants.push(mkVariant(defs.length && defs[0] ? (defs[0] + ' · 西瓜视频') : '视频直链', direct));
    item.videoUrl = direct;
    item.noWatermark = true;
    return item;
  }

  static ssrResult(body) {
    const mi = body.indexOf('_SSR_DATA');
    if (mi < 0) return null;
    const s = body.indexOf('{', mi);
    if (s < 0) return null;
    let e = body.indexOf('</script>', s);
    if (e < 0) e = body.length;
    let txt = body.slice(s, e).trim();
    if (txt.endsWith(';')) txt = txt.slice(0, -1);
    try {
      const ssr = JSON.parse(txt);
      const r = ssr && ssr.data && ssr.data.storeState && ssr.data.storeState.detail &&
        ssr.data.storeState.detail.videoData && ssr.data.storeState.detail.videoData.result;
      return r || null;
    } catch (err) {
      return null;
    }
  }

  /** OpenSSL EVP_BytesToKey（MD5）派生 key/iv，AES-256-CBC 解密 */
  static decryptXgUrl(blob) {
    try {
      const rev = blob.split('').reverse().join('');
      const raw = Buffer.from(rev, 'base64');
      if (raw.length < 32 || raw.length % 16 !== 0) return '';
      if (raw.slice(0, 8).toString('latin1') !== 'Salted__') return '';
      const salt = raw.slice(8, 16);
      const ct = raw.slice(16);
      const pass = Buffer.from('xigua.fe.web_mobile', 'utf8');
      let d = Buffer.alloc(0);
      let prev = Buffer.alloc(0);
      while (d.length < 48) {
        prev = crypto.createHash('md5').update(Buffer.concat([prev, pass, salt])).digest();
        d = Buffer.concat([d, prev]);
      }
      const key = d.slice(0, 32);
      const iv = d.slice(32, 48);
      const decipher = crypto.createDecipheriv('aes-256-cbc', key, iv);
      const out = Buffer.concat([decipher.update(ct), decipher.final()]);
      return out.toString('utf8').trim();
    } catch (e) {
      return '';
    }
  }
}

/* ---------------- CSDN 学院 ---------------- */
class CsdnParser {
  static grab(text, pattern) {
    const m = new RegExp(pattern).exec(text);
    return m && m.length > 1 ? m[1] : '';
  }
  static parseDur(t) {
    let sec = 0;
    for (const p of String(t || '').split(':')) {
      const n = parseInt(p, 10);
      if (!Number.isNaN(n)) sec = sec * 60 + n;
    }
    return sec;
  }
  static async parse(url, cookie) {
    let courseId = CsdnParser.grab(url, 'learn/([0-9]+)');
    let lessonId = CsdnParser.grab(url, 'learn/[0-9]+/([0-9]+)');
    if (!courseId) courseId = CsdnParser.grab(url, 'course/(?:detail/)?([0-9]+)');
    if (!courseId) return null;
    let courseName = '', author = '';
    const lessons = [];
    const piUrl = 'https://edu-core-api.csdn.net/web/lesson/playInfo?courseId=' + courseId;
    const pr = await HTTP.getText(piUrl, UA_PC, 'https://edu.csdn.net/', cookie);
    if (pr.ok) {
      try {
        const pj = JSON.parse(pr.body);
        if (pj.data) {
          const ci = pj.data.course_info;
          if (ci) { author = ci.author || ''; courseName = ci.course_name || ''; }
          const dl = pj.data.directory;
          if (dl && dl.lesson_list) {
            for (const k of Object.keys(dl.lesson_list).sort()) {
              for (const li of (dl.lesson_list[k] || [])) lessons.push(li);
            }
          }
        }
      } catch (e) { /* ignore */ }
    }
    if (!lessonId && lessons.length) lessonId = String(lessons[0].lesson_id || '');
    if (!lessonId) return null;
    let lessonTitle = '', durationSec = 0;
    for (const li of lessons) {
      if (String(li.lesson_id) === String(lessonId)) {
        lessonTitle = li.lesson_title || '';
        durationSec = CsdnParser.parseDur(li.video_time_text || '');
        break;
      }
    }
    const playUrl = await CsdnParser.playUrl(courseId, lessonId, cookie);
    if (!playUrl) throw new Error('该课程需要登录或购买后才能下载，可在「我的」里配置 CSDN Cookie');
    const item = newItem('csdn');
    item.referer = 'https://edu.csdn.net/';
    item.title = lessonTitle || ('CSDN 课程 ' + courseId);
    item.author = author;
    item.durationSec = durationSec;
    item.noWatermark = true;
    item.videoUrl = playUrl;
    item.variants.push(mkVariant('原画 · HLS', playUrl));
    if (lessons.length > 1) {
      const parts = [];
      for (const li of lessons) {
        if (!li.lesson_id) continue;
        parts.push({
          title: li.lesson_title || '', bvid: courseId, cid: String(li.lesson_id), aid: '', page: 0,
          durationSec: CsdnParser.parseDur(li.video_time_text || ''), cover: ''
        });
      }
      if (parts.length > 1) {
        item.collection = parts;
        item.collectionTitle = courseName || '课程目录';
      }
    }
    return item;
  }

  static async parseLesson(part, cookie) {
    if (!part.bvid || !part.cid) return null;
    const playUrl = await CsdnParser.playUrl(part.bvid, part.cid, cookie || '');
    if (!playUrl) return null;
    const item = newItem('csdn');
    item.referer = 'https://edu.csdn.net/';
    item.title = part.title || ('课时 ' + part.cid);
    item.durationSec = part.durationSec || 0;
    item.noWatermark = true;
    item.videoUrl = playUrl;
    item.variants.push(mkVariant('原画 · HLS', playUrl));
    return item;
  }

  static async playUrl(courseId, lessonId, cookie) {
    try {
      const q = 'cId=' + courseId + '&courseId=' + courseId + '&isFree=2&isMember=2&materialId=' +
        lessonId + '&playerVersion=2';
      const uri = '/edu-academy-web/v1/material/info?' + q;
      const nonce = crypto.randomBytes(16).toString('hex');
      const msg = 'GET\napplication/json, text/plain, */*\n\n\n\n' +
        'x-ca-key:203866374\nx-ca-nonce:' + nonce + '\n' + uri;
      const sig = crypto.createHmac('sha256', 'Et9j9OntJ0zNRQvFxZoL4N9Y2uPDsoe4').update(msg).digest('base64');
      const headers = {
        'Accept': 'application/json, text/plain, */*',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36',
        'Referer': 'https://edu.csdn.net/',
        'x-ca-key': '203866374',
        'x-ca-nonce': nonce,
        'x-ca-signature': sig,
        'x-ca-signature-headers': 'x-ca-key,x-ca-nonce'
      };
      if (cookie) headers['Cookie'] = cookie;
      const r = await HTTP.getTextH('https://bizapi.csdn.net' + uri, headers);
      if (!r.ok) return '';
      const mj = JSON.parse(r.body);
      return (mj && mj.data && mj.data.info && mj.data.info.playUrl) || '';
    } catch (e) {
      return '';
    }
  }
}

module.exports = { TextKit, Parser, XiguaParser, CsdnParser, gearName, newItem };