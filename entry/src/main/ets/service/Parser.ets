import { CollectionPart, MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp, UA_IOS, UA_ANDROID, UA_PC } from './HttpClient';
import { XiguaParser } from './XiguaParser';
import { CsdnParser } from './CsdnParser';
import { TwitterParser } from './TwitterParser';
import { TumblrParser } from './TumblrParser';
import { WenkuParser } from './WenkuParser';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { StrategyStore } from './StrategyStore';
import { AppStore } from '../store/AppStore';
import { util } from '@kit.ArkTS';


/* ---------------- 小红书页面数据结构（只声明用得到的字段） ---------------- */
interface XhsImgInfo {
  imageScene?: string;
  url?: string;
}

interface XhsImg {
  urlDefault?: string;
  url?: string;
  infoList?: XhsImgInfo[];
}

interface XhsUser {
  nickname?: string;
  // 笔记详情里作者字段是驼峰 nickName，评论区才是 nickname（2026-12 实测）
  nickName?: string;
  nick_name?: string;
}

interface XhsStreamItem {
  width?: number;
  height?: number;
  size?: number;
  avgBitrate?: number;
  masterUrl?: string;
  streamDesc?: string;
}

interface XhsMedia {
  stream?: Record<string, XhsStreamItem[]>;
}

interface XhsConsumerKey {
  originVideoKey?: string;
}

interface XhsVideo {
  media?: XhsMedia;
  consumer?: XhsConsumerKey;
}

interface XhsNoteData {
  title?: string;
  desc?: string;
  type?: string;
  noteId?: string;
  user?: XhsUser;
  imageList?: XhsImg[];
  video?: XhsVideo;
}

interface XhsInner {
  noteData?: XhsNoteData;
}

interface XhsRoot {
  data?: XhsInner;
}

interface XhsOldItem {
  note?: XhsNoteData;
}

interface XhsState {
  noteData?: XhsRoot;
  note?: Record<string, XhsOldItem>;
}


/* ---------------- B站 playurl 数据结构 ---------------- */
interface BiliDashItem {
  id?: number;
  baseUrl?: string;
  base_url?: string;
  bandwidth?: number;
  width?: number;
  height?: number;
  codecid?: number;
  mimeType?: string;
}

interface BiliDash {
  video?: BiliDashItem[];
  audio?: BiliDashItem[];
}

interface BiliDurlItem {
  url?: string;
  u?: string;
  size?: number;
}

interface BiliPlayData {
  quality?: number;
  dash?: BiliDash;
  durl?: BiliDurlItem[];
}

interface BiliPlayResp {
  code?: number;
  data?: BiliPlayData;
}

/** 文本工具 */
export class TextKit {
  static unescape(text: string): string {
    return text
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

  static grab(text: string, pattern: string): string {
    const re = new RegExp(pattern);
    const m = re.exec(text);
    if (m !== null && m.length > 1) {
      return m[1];
    }
    return '';
  }

  static grabAll(text: string, pattern: string): string[] {
    const out: string[] = [];
    const re = new RegExp(pattern, 'g');
    let m = re.exec(text);
    while (m !== null) {
      if (m.length > 1 && m[1].length > 0 && out.indexOf(m[1]) < 0) {
        out.push(m[1]);
      }
      m = re.exec(text);
    }
    return out;
  }

  /** 清洗标题：合并空白、去首尾空格 */
  static cleanTitle(t: string): string {
    return TextKit.unescape(t).replace(/\s+/g, ' ').trim();
  }

  /** 清理链接末尾的标点（分享文案里常见「链接。」「(链接)」） */
  static cleanUrl(u: string): string {
    let s: string = u.replace(/[\u200b\u200c\u200d\ufeff\s]+/g, '');
    while (s.length > 0) {
      const c: string = s.charAt(s.length - 1);
      if (c === ')' || c === ']' || c === '.' || c === ',' || c === ';' || c === '!' || c === '?' ||
        c === '\'' || c === '"' || c === '，' || c === '。' || c === '；' || c === '：' ||
        c === '！' || c === '？' || c === '、' || c === '）' || c === '》' || c === '」' || c === '』' || c === '】') {
        s = s.substring(0, s.length - 1);
      } else {
        break;
      }
    }
    return s;
  }

  /** 是否为常见的视频/图文平台域名（用于在一段分享文本里优先挑真正的作品链接） */
  static isPlatformHost(url: string): boolean {
    const h: string = TextKit.host(url);
    if (h.length === 0) {
      return false;
    }
    const keys: string[] = ['douyin', 'iesdouyin', 'xhslink', 'xiaohongshu', 'kuaishou', 'chenzhongtech',
      'gifshow', 'b23.tv', 'bilibili', 'youtube', 'youtu.be', 'weibo', 't.cn', 'ixigua', 'xigua', 'acfun',
      'tiktok', 'instagram', 'instagr.am', 'facebook', 'fb.watch', 'vimeo', 'zhihu', 'haokan.baidu', 'wenku.baidu', 'wk.baidu',
      'toutiao', 'csdn', 'pipix', 'qq.com', 'wetv', 'v.qq.com'];
    for (const k of keys) {
      if (h.indexOf(k) >= 0) {
        return true;
      }
    }
    return false;
  }

  static firstUrl(text: string): string {
    const re = new RegExp('https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&\'()*+,;=%]+', 'g');
    let m = re.exec(text);
    let first = '';
    while (m !== null) {
      const u = TextKit.cleanUrl(m[0]);
      if (first.length === 0) {
        first = u;
      }
      if (TextKit.isPlatformHost(u)) {
        return u;
      }
      m = re.exec(text);
    }
    if (first.length > 0) {
      return first;
    }
    // 分享口令里偶尔没有 http:// 前缀（如「复制 v.douyin.com/xxxx/」），按常见平台域名补齐
    const bare = new RegExp('(?:v\\.douyin\\.com|www\\.douyin\\.com|xhslink\\.com|www\\.xiaohongshu\\.com|v\\.kuaishou\\.com|www\\.kuaishou\\.com|b23\\.tv|www\\.bilibili\\.com|m\\.weibo\\.cn|weibo\\.com|t\\.cn|www\\.ixigua\\.com|m\\.ixigua\\.com|youtu\\.be|www\\.youtube\\.com|m\\.toutiao\\.com|www\\.toutiao\\.com|haokan\\.baidu\\.com|www\\.acfun\\.cn|www\\.vimeo\\.com|www\\.tiktok\\.com|www\\.instagram\\.com)[A-Za-z0-9\\-._~:/?#\\[\\]@!$&\'()*+,;=%]*').exec(text);
    return bare !== null ? TextKit.cleanUrl('https://' + bare[0]) : '';
  }

  /** 提取文本里的全部链接（去重，不截断；批量仅先处理前 20 条，其余保留） */
  static allUrls(text: string): string[] {
    const out: string[] = [];
    const re = new RegExp('https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&\'()*+,;=%]+', 'g');
    let m = re.exec(text);
    while (m !== null) {
      const u: string = TextKit.cleanUrl(m[0]);
      if (u.length > 10 && out.indexOf(u) < 0) {
        out.push(u);
      }
      m = re.exec(text);
    }
    if (out.length === 0) {
      const one: string = TextKit.firstUrl(text);
      if (one.length > 10) {
        out.push(one);
      }
    }
    return out;
  }

  static host(url: string): string {
    const m = new RegExp('https?://([^/?#]+)').exec(url);
    return m !== null ? m[1].toLowerCase() : '';
  }

  static encode(str: string): string {
    return encodeURIComponent(str);
  }
}

/** 自定义解析接口返回体 */
interface CustomResp {
  code?: number;
  title?: string;
  desc?: string;
  author?: string;
  nickname?: string;
  cover?: string;
  video_url?: string;
  videoUrl?: string;
  play_url?: string;
  url?: string;
  images?: string[];
  data?: CustomResp;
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

interface WbQ {
  q: string;
  u: string;
  w: number;
  h: number;
}

interface TxFi {
  name?: string;
  resolution?: string;
  width?: number;
  height?: number;
}

interface TxFl {
  fi?: TxFi[];
}

interface TxUi {
  url?: string;
}

interface TxUl {
  ui?: TxUi[];
}

interface TxVi {
  fn?: string;
  fvkey?: string;
  fs?: number;
  ti?: string;
  td?: string | number;
  vw?: number;
  vh?: number;
  ul?: TxUl;
}

interface TxVl {
  vi?: TxVi[];
}

interface TxInfo {
  fl?: TxFl;
  vl?: TxVl;
  em?: number;
  exem?: number;
}

interface HkClarity {
  key?: string;
  title?: string;
  url?: string;
  videoSize?: number;
  vodVideoHW?: string;
}

interface HkMeta {
  title?: string;
  source_name?: string;
  duration?: number | string;
  poster?: string;
  clarityUrl?: HkClarity[];
  playurl?: string;
  html5_playurl?: string;
}

interface HkState {
  curVideoMeta?: HkMeta;
}

interface VmProgressive {
  quality?: string;
  width?: number;
  height?: number;
  url?: string;
}

interface VmStream {
  id?: string;
  quality?: string;
}

interface VmCdn {
  url?: string;
  avc_url?: string;
}

interface VmHls {
  default_cdn?: string;
  cdns?: Record<string, VmCdn>;
  streams?: VmStream[];
}

interface VmFiles {
  progressive?: VmProgressive[];
  hls?: VmHls;
}

interface VmRequest {
  files?: VmFiles;
  drm?: Record<string, string>;
}

interface VmOwner {
  name?: string;
}

interface VmVideo {
  title?: string;
  duration?: number;
  thumbnail_url?: string;
  owner?: VmOwner;
}

interface VmConfig {
  request?: VmRequest;
  video?: VmVideo;
}

interface AcRep {
  url?: string;
  width?: number;
  height?: number;
  qualityType?: string;
  qualityLabel?: string;
  avgBitrate?: number;
}

interface AcSet {
  duration?: number;
  representation?: AcRep[];
}

interface AcKs {
  adaptationSet?: AcSet[];
}

interface AcUser {
  name?: string;
}

interface AcCur {
  ksPlayJson?: string;
  durationMillis?: number;
}

interface AcInfo {
  title?: string;
  coverUrl?: string;
  user?: AcUser;
  currentVideoInfo?: AcCur;
}

interface ParseCacheEntry {
  key: string;
  item: MediaItem;
  ts: number;
  ttl: number;
}

export class Parser {
  /** 短时解析缓存：同一链接 2 分钟内重复解析直接复用，避免重复网络请求与风控 */
  private static parseCache: Map<string, ParseCacheEntry> = new Map<string, ParseCacheEntry>();
  private static readonly PARSE_CACHE_TTL: number = 120000;

  private static cloneMedia(src: MediaItem): MediaItem {
    return JSON.parse(JSON.stringify(src)) as MediaItem;
  }

  private static cacheKey(url: string, platform: string, preferNoWm: boolean,
                          customApi: string, cookie: string): string {
    const ckTail: string = cookie.length > 0 ? cookie.substring(Math.max(0, cookie.length - 32)) : '';
    return platform + '|' + url + '|' + (preferNoWm ? '1' : '0') + '|' + customApi + '|' +
      cookie.length + ':' + ckTail;
  }

  /** 直链失效刷新：清空解析缓存，强制重新请求获取新签名地址 */
  static clearCache(): void {
    Parser.parseCache.clear();
  }

  private static cacheGet(key: string): MediaItem | null {
    const e: ParseCacheEntry | undefined = Parser.parseCache.get(key);
    if (e === undefined) {
      return null;
    }
    if (Date.now() - e.ts > (e.ttl > 0 ? e.ttl : Parser.PARSE_CACHE_TTL)) {
      Parser.parseCache.delete(key);
      return null;
    }
    return Parser.cloneMedia(e.item);
  }

  private static cachePut(key: string, item: MediaItem): void {
    if (item.videoUrl.length === 0 && item.images.length === 0 && item.textContent.length === 0) {
      return;
    }
    if (Parser.parseCache.size >= 40) {
      const oldKey: string | undefined = Parser.parseCache.keys().next().value;
      if (oldKey !== undefined) {
        Parser.parseCache.delete(oldKey);
      }
    }
    const pfKey: string = key.indexOf('|') > 0 ? key.substring(0, key.indexOf('|')) : '';
    let ttl: number = Parser.PARSE_CACHE_TTL;
    if (pfKey === 'direct') {
      ttl = 0;
    } else if (pfKey === 'douyin' || pfKey === 'xhs' || pfKey === 'kuaishou' || pfKey === 'bilibili') {
      ttl = 60000;
    }
    if (ttl <= 0) {
      Parser.parseCache.delete(key);
      return;
    }
    Parser.parseCache.set(key, { key: key, item: Parser.cloneMedia(item), ts: Date.now(), ttl: ttl } as ParseCacheEntry);
  }
  /** 识别平台 */
  static detect(url: string): string {
    const bare: string = url.toLowerCase().split('#')[0].split('?')[0];
    if (new RegExp('\\.(mp4|m3u8|m4v|mov|webm|flv)$').exec(bare) !== null) {
      return 'direct';
    }
    const h: string = TextKit.host(url);
    if (h.indexOf('douyin') >= 0) {
      return 'douyin';
    }
    if (h.indexOf('xhslink') >= 0 || h.indexOf('xiaohongshu') >= 0) {
      return 'xhs';
    }
    if (h.indexOf('kuaishou') >= 0 || h.indexOf('chenzhongtech') >= 0 || h.indexOf('gifshow') >= 0) {
      return 'kuaishou';
    }
    if (h.indexOf('bilibili') >= 0 || h.indexOf('b23.tv') >= 0) {
      return 'bilibili';
    }
    if (h.indexOf('youtube.com') >= 0 || h.indexOf('youtu.be') >= 0
      || h.indexOf('youtube-nocookie') >= 0) {
      return 'youtube';
    }
    if (h.indexOf('weibo') >= 0 || h.indexOf('t.cn') >= 0) {
      return 'weibo';
    }
    if (h.indexOf('ixigua') >= 0 || h.indexOf('xigua') >= 0) {
      return 'xigua';
    }
    if (h.indexOf('pipix') >= 0) {
      return 'pipix';
    }
    if (h.indexOf('acfun.cn') >= 0) {
      return 'acfun';
    }
    if (h.indexOf('tiktok.com') >= 0) {
      return 'tiktok';
    }
    if (h.indexOf('instagram.com') >= 0 || h.indexOf('instagr.am') >= 0) {
      return 'instagram';
    }
    if (h.indexOf('facebook.com') >= 0 || h.indexOf('fb.watch') >= 0 || h.indexOf('fb.com') >= 0) {
      return 'facebook';
    }
    if (h.indexOf('vimeo.com') >= 0) {
      return 'vimeo';
    }
    if (h.indexOf('zhihu.com') >= 0) {
      return 'zhihu';
    }
    if (h.indexOf('wenku.baidu.com') >= 0 || h.indexOf('wk.baidu.com') >= 0) {
      return 'wenku';
    }
    if (h.indexOf('haokan.baidu.com') >= 0) {
      return 'haokan';
    }
    if (h.indexOf('v.qq.com') >= 0) {
      return 'tencent';
    }
    if (h === 'edu.csdn.net' || h.indexOf('edu.csdn.net') >= 0) {
      return 'csdn';
    }
    if (h.indexOf('51cto.com') >= 0) {
      return '51cto';
    }
    const h0: string = h.split(':')[0];
    if (h0 === 'x.com' || h0 === 'www.x.com' || h0 === 'mobile.x.com'
      || h0 === 'twitter.com' || h0 === 'www.twitter.com' || h0 === 'mobile.twitter.com'
      || h0 === 'm.twitter.com' || h0 === 't.co'
      || h0 === 'fxtwitter.com' || h0 === 'www.fxtwitter.com'
      || h0 === 'vxtwitter.com' || h0 === 'www.vxtwitter.com'
      || h0 === 'fixupx.com' || h0 === 'www.fixupx.com') {
      return 'twitter';
    }
    const lowHost: string = h0.length > 11 ? h0.substring(h0.length - 11) : h0;
    if (h0 === 'tumblr.com' || h0 === 'www.tumblr.com' || h0 === 'tmblr.co'
      || lowHost === '.tumblr.com') {
      return 'tumblr';
    }
    if (h.indexOf('mp.weixin.qq.com') >= 0) {
      return 'wechat';
    }
    if (h.indexOf('mgtv.com') >= 0) {
      return 'mgtv';
    }
    if (h.indexOf('youku.com') >= 0) {
      return 'youku';
    }
    if (h.indexOf('iqiyi.com') >= 0) {
      return 'iqiyi';
    }
    if (h.indexOf('sohu.com') >= 0) {
      return 'sohu';
    }
    if (h.indexOf('ifeng.com') >= 0) {
      return 'ifeng';
    }
    if (h.indexOf('v.163.com') >= 0) {
      return 'netease';
    }
    if (h.indexOf('thepaper.cn') >= 0) {
      return 'thepaper';
    }
    if (h.indexOf('pearvideo.com') >= 0) {
      return 'pear';
    }
    if (h.indexOf('toutiao.com') >= 0) {
      return 'toutiao';
    }
    return 'generic';
  }

  static platformName(key: string): string {
    if (key === 'direct') {
      return '直链';
    }
    if (key === 'douyin' || key === 'kuaishou') {
      return '短视频';
    }
    if (key === 'xhs') {
      return '图文';
    }
    if (key === 'bilibili') {
      return '中长视频';
    }
    if (key === 'youtube') {
      return '长视频';
    }
    if (key === 'weibo') {
      return '社交';
    }
    if (key === 'xigua') {
      return '中视频';
    }
    if (key === 'pipix') {
      return '短视频';
    }
    if (key === 'acfun' || key === 'vimeo') {
      return '中长视频';
    }
    if (key === 'tiktok' || key === 'instagram' || key === 'facebook') {
      return '社交';
    }
    if (key === 'zhihu' || key === 'haokan' || key === 'tencent') {
      return '视频';
    }
    if (key === 'mgtv' || key === 'youku' || key === 'iqiyi' || key === 'sohu') {
      return '中长视频';
    }
    if (key === 'ifeng' || key === 'netease' || key === 'thepaper' || key === 'pear'
      || key === 'wechat' || key === 'toutiao') {
      return '视频';
    }
    if (key === 'wenku') {
      return '百度文库';
    }
    if (key === 'csdn') {
      return '课程';
    }
    if (key === '51cto') {
      return '课程';
    }
    if (key === 'twitter' || key === 'tumblr') {
      return '社交';
    }
    return '通用';
  }

  /** 平台中文品牌名，用于错误提示 */
  static platformZh(key: string): string {
    if (key === 'direct') {
      return '视频直链';
    }
    if (key === 'douyin') {
      return '抖音';
    }
    if (key === 'xhs') {
      return '小红书';
    }
    if (key === 'kuaishou') {
      return '快手';
    }
    if (key === 'bilibili') {
      return 'B 站';
    }
    if (key === 'youtube') {
      return 'YouTube';
    }
    if (key === 'weibo') {
      return '微博';
    }
    if (key === 'xigua') {
      return '西瓜视频';
    }
    if (key === 'pipix') {
      return '皮皮虾';
    }
    if (key === 'acfun') {
      return 'AcFun';
    }
    if (key === 'tiktok') {
      return 'TikTok';
    }
    if (key === 'instagram') {
      return 'Instagram';
    }
    if (key === 'facebook') {
      return 'Facebook';
    }
    if (key === 'vimeo') {
      return 'Vimeo';
    }
    if (key === 'zhihu') {
      return '知乎';
    }
    if (key === 'haokan') {
      return '好看视频';
    }
    if (key === 'wenku') {
      return '百度文库';
    }
    if (key === 'tencent') {
      return '腾讯视频';
    }
    if (key === 'csdn') {
      return 'CSDN';
    }
    if (key === '51cto') {
      return '51CTO';
    }
    if (key === 'twitter') {
      return '推特';
    }
    if (key === 'tumblr') {
      return 'Tumblr';
    }
    if (key === 'wechat') {
      return '微信公众号';
    }
    if (key === 'mgtv') {
      return '芒果TV';
    }
    if (key === 'youku') {
      return '优酷';
    }
    if (key === 'iqiyi') {
      return '爱奇艺';
    }
    if (key === 'sohu') {
      return '搜狐视频';
    }
    if (key === 'ifeng') {
      return '凤凰视频';
    }
    if (key === 'netease') {
      return '网易视频';
    }
    if (key === 'thepaper') {
      return '澎湃视频';
    }
    if (key === 'pear') {
      return '梨视频';
    }
    if (key === 'toutiao') {
      return '今日头条';
    }
    return '该链接';
  }

  /** 是否属于可自动重试一次的临时性错误（超时/断网等） */
  static isTransient(raw: string): boolean {
    const m: string = (raw !== undefined && raw !== null ? raw : '').toLowerCase();
    return m.indexOf('timeout') >= 0 || m.indexOf('timed out') >= 0 || m.indexOf('超时') >= 0
      || m.indexOf('econnreset') >= 0 || m.indexOf('enotfound') >= 0 || m.indexOf('econnrefused') >= 0
      || m.indexOf('network') >= 0 || m.indexOf('socket') >= 0 || m.indexOf('failed to connect') >= 0
      || m.indexOf('连接失败') >= 0;
  }

  /** 把原始错误归类成用户能直接照做的提示 */
  /** 失败原因归类：便于界面给出准确提示与对应动作 */
  static classifyError(platform: string, msg: string): string {
    const low: string = (msg === undefined || msg === null ? '' : msg).toLowerCase();
    if (low.indexOf('时间') >= 0 || low.indexOf('timeout') >= 0 || low.indexOf('超时') >= 0 ||
      low.indexOf('network') >= 0 || low.indexOf('网络') >= 0 || low.indexOf('econn') >= 0 ||
      low.indexOf('abort') >= 0 || low.indexOf('dns') >= 0) {
      return '网络异常';
    }
    if (low.indexOf('login') >= 0 || low.indexOf('cookie') >= 0 || low.indexOf('登录') >= 0 ||
      low.indexOf('sessdata') >= 0 || low.indexOf('session') >= 0 || low.indexOf('会员') >= 0) {
      return '需要登录';
    }
    if (low.indexOf('验证') >= 0 || low.indexOf('风控') >= 0 || low.indexOf('captcha') >= 0 ||
      low.indexOf('verify') >= 0 || low.indexOf('412') >= 0 || low.indexOf('429') >= 0 ||
      low.indexOf('403') >= 0 || low.indexOf('封禁') >= 0) {
      return '风控验证';
    }
    if (low.indexOf('不存在') >= 0 || low.indexOf('已删除') >= 0 || low.indexOf('下架') >= 0 ||
      low.indexOf('not found') >= 0 || low.indexOf('404') >= 0) {
      return '内容不可见';
    }
    if (low.indexOf('暂不支持') >= 0 || low.indexOf('没有识别') >= 0) {
      return '不支持';
    }
    if (low.indexOf('解析失败') >= 0 || low.indexOf('格式') >= 0 || low.indexOf('改版') >= 0 ||
      low.indexOf('parse') >= 0) {
      return '接口变更';
    }
    return platform.length > 0 ? '未知原因' : '未知原因';
  }

  static errHint(platform: string, raw: string, hasCookie: boolean): string {
    const m: string = (raw !== undefined && raw !== null ? raw : '').toLowerCase();
    const zh: string = Parser.platformZh(platform);
    if (platform === 'wenku') {
      return raw.length > 0 ? raw : '百度文库解析失败，可能文档需要登录或会员';
    }
    if (platform === '51cto') {
      return '51CTO 学堂课程有动态加密与登录校验，暂不支持直接下载；可在浏览器打开课程使用录制';
    }
    if (platform === 'twitter') {
      if (m.indexOf('受保护') >= 0 || m.indexOf('登录') >= 0 || m.indexOf('401') >= 0
        || m.indexOf('403') >= 0) {
        return 'X 推文受保护或需要登录，暂无法直接解析；可在浏览器中打开，或配置自建解析接口';
      }
      if (m.indexOf('不存在') >= 0 || m.indexOf('删除') >= 0 || m.indexOf('404') >= 0) {
        return '推文不存在或已删除';
      }
      if (m.indexOf('频繁') >= 0 || m.indexOf('429') >= 0) {
        return '请求过于频繁，请稍后重试';
      }
      if (m.indexOf('没有可下载') >= 0 || (m.indexOf('没有') >= 0 && m.indexOf('视频') >= 0)) {
        return '该推文没有可下载的视频或图片';
      }
      if (m.indexOf('接口') >= 0 || m.indexOf('http 5') >= 0) {
        return '推特解析接口暂时不可用，请稍后重试，或在「我的」里配置自建解析接口';
      }
      return raw.length > 0 ? raw : '推特解析失败：请确认推文公开且包含视频或图片，可稍后重试';
    }
    if (platform === 'vimeo' && m.indexOf('drm') >= 0) {
      return '该 Vimeo 视频受 DRM 版权保护，暂不支持直接下载；可在浏览器中在线观看';
    }
    if ((platform === 'vimeo' || platform === 'instagram' || platform === 'tiktok')
      && (m.indexOf('timeout') >= 0 || m.indexOf('连接失败') >= 0 || m.indexOf('network') >= 0
        || m.indexOf('解析失败') >= 0 || m.length === 0)) {
      return zh + ' 无法访问或未返回播放地址，请确认当前网络可访问该平台（必要时开启代理）后重试';
    }
    if (platform === 'tencent' && (m.indexOf('vip') >= 0 || m.indexOf('会员') >= 0
      || m.indexOf('付费') >= 0)) {
      return '该腾讯视频需要会员或付费观看，当前无法直接解析';
    }
    if (platform === 'youku' || platform === 'iqiyi' || platform === 'mgtv' || platform === 'sohu') {
      return zh + '页面多为动态加载或会员内容，当前仅支持公开页面直链解析；可在浏览器打开或开启 Cookie 后重试';
    }
    if (platform === 'tumblr') {
      if (m.indexOf('受保护') >= 0 || m.indexOf('登录') >= 0 || m.indexOf('401') >= 0
        || m.indexOf('403') >= 0) {
        return 'Tumblr 帖子受保护或需要登录，暂无法直接解析；可在浏览器中打开查看';
      }
      if (m.indexOf('不存在') >= 0 || m.indexOf('删除') >= 0 || m.indexOf('404') >= 0) {
        return 'Tumblr 帖子不存在或已删除';
      }
      if (m.indexOf('频繁') >= 0 || m.indexOf('429') >= 0) {
        return '请求过于频繁，请稍后重试';
      }
      if (m.indexOf('连接失败') >= 0 || m.indexOf('代理') >= 0) {
        return 'Tumblr 连接失败，当前网络可能无法访问，请开启代理后重试';
      }
      if (m.indexOf('没有') >= 0 && (m.indexOf('视频') >= 0 || m.indexOf('图片') >= 0)) {
        return '未在该 Tumblr 帖子中找到可下载的视频或图片';
      }
      return raw.length > 0 ? raw : 'Tumblr 解析失败：请确认是公开帖子链接，私密或敏感内容无法直接解析';
    }
    if (Parser.isTransient(m)) {
      return '网络连接超时，请检查网络后重试';
    }
    if (platform === 'youtube' && (m.indexOf('geoblock') >= 0 || m.indexOf('country') >= 0
      || m.indexOf('region') >= 0 || m.indexOf('地区') >= 0)) {
      return '该视频有地区限制，当前网络无法访问';
    }
    if (m.indexOf('login') >= 0 || m.indexOf('cookie') >= 0 || m.indexOf('登录') >= 0
      || m.indexOf('unauthorized') >= 0 || m.indexOf('forbidden') >= 0 || m.indexOf('403') >= 0
      || m.indexOf('401') >= 0 || m.indexOf('captcha') >= 0 || m.indexOf('验证码') >= 0) {
      if (hasCookie) {
        return zh + '登录态已失效，请在「我的」页更新 Cookie 后重试';
      }
      if (platform === 'weibo' || platform === 'xigua' || platform === 'pipix' || platform === 'generic'
        || platform === 'youtube') {
        return zh + '页面需要登录或验证，请稍后重试；也可在「我的」里配置自建解析接口';
      }
      return '该内容需要登录后观看，请在「我的」页填写' + zh + ' Cookie 后重试';
    }
    if (m.indexOf('404') >= 0 || m.indexOf('not found') >= 0 || m.indexOf('删除') >= 0
      || m.indexOf('不存在') >= 0 || m.indexOf('下架') >= 0 || m.indexOf('已失效') >= 0) {
      return '作品可能已删除或链接已失效，请确认链接是否有效';
    }
    return zh + '解析失败：平台可能已改版或该链接暂不支持，可稍后重试，或在「我的」里配置自建解析接口';
  }

  /** 从微博链接里取正文 id：m.weibo.cn/status/{id}、/detail/{id}、weibo.com/{uid}/{bid} */
  static weiboBid(url: string): string {
    let id: string = TextKit.grab(url, '/(?:status|detail)/([0-9A-Za-z]+)');
    if (id.length === 0) {
      id = TextKit.grab(url, 'weibo\\.(?:com|cn)/(?:u)?[0-9]+/([0-9A-Za-z]+)');
    }
    return id;
  }

  /** 微博视频 oid（形如 1034:5376843830984743），来自 H5/TV 详情链接或 oid 参数 */
  static weiboOid(url: string): string {
    let id: string = TextKit.grab(url, '/(?:show|video)/([0-9]{3,}:[0-9]{5,})');
    if (id.length === 0) {
      id = TextKit.grab(url, '[?&](?:oid|fid)=([0-9]{3,}:[0-9]{5,})');
    }
    return id;
  }

  /**
   * 主入口：从分享文本/链接解析出媒体信息
   * @param input 分享口令或直链
   * @param customApi 自定义解析服务地址（可为空）
   * @param cookie 平台 Cookie（可为空）
   */
  static async parse(input: string, customApi: string, ckDouyin: string, ckXhs: string,
                     ckKuaishou: string, ckBilibili: string, preferNoWm: boolean,
                     ckCsdn: string = '', ckWeibo: string = '', ckXigua: string = ''): Promise<MediaItem> {
    const url: string = TextKit.firstUrl(input);
    if (url.length === 0) {
      throw new Error('没有识别到链接，请粘贴完整分享内容');
    }

    let custom: string = customApi !== undefined && customApi !== null ? customApi : '';
    const platform: string = Parser.detect(url);
    if (platform === 'direct') {
      const di = new MediaItem();
      di.platform = 'direct';
      di.platformName = '直链';
      const dp: string = url.split('#')[0].split('?')[0];
      const ds: number = dp.lastIndexOf('/');
      di.title = ds >= 0 ? dp.substring(ds + 1) : dp;
      di.videoUrl = url;
      di.referer = url;
      di.noWatermark = true;
      if (url.toLowerCase().indexOf('.m3u8') >= 0) {
        const hlsAdded: boolean = await Parser.addHlsVariants(url, url, '', di);
        if (!hlsAdded) {
          di.variants.push(Parser.mkVariant('HLS 流', url));
        }
      } else {
        di.variants.push(Parser.mkVariant('视频直链', url));
      }
      return di;
    }
    if (platform === '51cto') {
      throw new Error('51CTO 学堂课程有动态加密与登录校验，暂不支持直接下载；可在浏览器打开课程使用录制');
    }
    let item: MediaItem | null = null;

    let cookie: string = '';
    if (platform === 'douyin') {
      cookie = ckDouyin;
    } else if (platform === 'xhs') {
      cookie = ckXhs;
    } else if (platform === 'kuaishou') {
      cookie = ckKuaishou;
    } else if (platform === 'bilibili') {
      cookie = ckBilibili;
    } else if (platform === 'csdn') {
      cookie = ckCsdn;
    } else if (platform === 'weibo') {
      cookie = ckWeibo;
    } else if (platform === 'xigua') {
      cookie = ckXigua;
    }

    const ckKey: string = Parser.cacheKey(url, platform, preferNoWm, custom.trim(), cookie);
    const cached: MediaItem | null = Parser.cacheGet(ckKey);
    if (cached !== null && (cached.videoUrl.length > 0 || cached.images.length > 0
      || cached.textContent.length > 0)) {
      cached.shareText = input;
      cached.sourceUrl = url;
      cached.createdAt = Date.now();
      hilog.info(0x0000, 'shiyi', 'CACHE hit platform=%{public}s', platform);
      return cached;
    }

    // 本地策略评分：自建接口 / 内置接口按历史成功率自动排序，失败后仍会回退另一种
    let order: string[] = ['native'];
    if (custom.trim().length > 0) {
      order = StrategyStore.rank(platform, ['custom', 'native']);
    }
    hilog.info(0x0000, 'shiyi', 'STRAT %{public}s parse=%{public}s', platform, order.join(','));
    let nativeErr: Error | null = null;
    for (let oi = 0; oi < order.length && item === null; oi++) {
      const strat: string = order[oi];
      const stratT0: number = Date.now();
      if (strat === 'custom') {
        let ci: MediaItem | null = null;
        try {
          ci = await Parser.tryCustomApi(url, platform, custom, cookie);
        } catch (e) {
          ci = null;
        }
        const cok: boolean = ci !== null && (ci.videoUrl.length > 0 || ci.images.length > 0);
        StrategyStore.record(platform, 'custom', cok, Date.now() - stratT0);
        AppStore.save();
        if (cok && ci !== null) {
          item = ci;
        }
      } else {
        let ni: MediaItem | null = null;
        try {
          if (platform === 'douyin') {
            ni = await Parser.parseDouyin(url, cookie, preferNoWm);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'xhs') {
            ni = await Parser.parseXhs(url, cookie);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'kuaishou') {
            ni = await Parser.parseKuaishou(url, cookie);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'bilibili') {
            ni = await Parser.parseBilibili(url, cookie);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'xigua') {
            // m 站 SSR 匿名可读，url blob 原生 AES 解密，不依赖页面执行
            ni = await XiguaParser.parse(url, cookie);
          } else if (platform === 'csdn') {
            // 学院课程：目录匿名可读，课时 m3u8 走签名接口（AES-128 HLS 由 Downloader 解密）
            ni = await CsdnParser.parse(url, cookie);
          } else if (platform === 'twitter') {
            // 推特：公开接口直取视频/图片直链，不依赖自建接口
            ni = await TwitterParser.parse(url);
          } else if (platform === 'tumblr') {
            // Tumblr：公开帖子页直取视频/图片，不依赖自建接口
            ni = await TumblrParser.parse(url);
          } else if (platform === 'weibo') {
            // 微博 H5/视频详情链接：直接走 H5 详情接口拿完整多档画质（批量解析同样可用）
            ni = await Parser.parseWeiboH5(url, cookie);
            if (ni === null) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'instagram') {
            // Instagram：公开 embed 页通常直接内嵌视频/图片直链，失败再走通用页
            ni = await Parser.parseInstagram(url, cookie);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'tiktok') {
            // TikTok：embed v2 页内嵌 playAddr，失败再走通用页
            ni = await Parser.parseTiktok(url, cookie);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'toutiao') {
            // 今日头条：微头条图文解析 largeImageList；视频页不降级成图文，交给浏览器通道抓直链
            ni = await Parser.parseToutiao(url, cookie);
            const ttVideoPage: boolean = url.indexOf('/video/') >= 0;
            if (!ttVideoPage && (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0))) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
            if (ttVideoPage && (ni === null || ni.videoUrl.length === 0)) {
              ni = null;
            }
          } else if (platform === 'haokan') {
            // 好看视频：移动端 SSR 页面内嵌 __PRELOADED_STATE__，含 clarityUrl 多档直链
            ni = await Parser.parseHaokan(url);
            if (ni === null) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'tencent') {
            // 腾讯视频：getinfo 接口按清晰度拿多档 MP4 直链（页面为 SPA，通用抓页拿不到地址）
            ni = await Parser.parseTencent(url);
            if (ni === null || (ni.videoUrl.length === 0 && ni.images.length === 0)) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'vimeo') {
            // Vimeo：播放器 config 接口直取多档 MP4 / HLS 清单
            ni = await Parser.parseVimeo(url);
          } else if (platform === 'acfun') {
            // AcFun：页面 window.videoInfo 的 ksPlayJson 内含 4K/1080P+ 等多档 HLS 地址
            ni = await Parser.parseAcfun(url);
            if (ni === null) {
              ni = await Parser.parseByPage(url, platform, cookie);
            }
          } else if (platform === 'wenku') {
            // 百度文库：页面有安全验证，改走 getdocinfo + retype/text 取正文
            ni = await WenkuParser.parse(url);
          } else {
            ni = await Parser.parseByPage(url, platform, cookie);
          }
        } catch (e) {
          nativeErr = e as Error;
          ni = null;
        }
        const nok: boolean = ni !== null && (ni.videoUrl.length > 0 || ni.images.length > 0
          || ni.textContent.length > 0);
        StrategyStore.record(platform, 'native', nok, Date.now() - stratT0);
        AppStore.save();
        if (nok && ni !== null) {
          item = ni;
        }
      }
    }

    if (item === null || (item.videoUrl.length === 0 && item.images.length === 0
      && item.textContent.length === 0)) {
      if (nativeErr !== null) {
        throw nativeErr;
      }
      throw new Error('解析失败：平台可能已改版或需要登录 Cookie，可在「我的」里配置自建解析接口');
    }

    item.shareText = input;
    item.sourceUrl = url;
    item.createdAt = Date.now();
    Parser.cachePut(ckKey, item);
    return item;
  }

  /** 微博 H5/视频详情链接（含 oid/fid）直取完整多档画质，供单条/批量解析共用 */
  static async parseWeiboH5(url: string, cookie: string): Promise<MediaItem | null> {
    const oid: string = Parser.weiboOid(url);
    if (oid.length < 5) {
      // 普通微博正文链接：走 m.weibo.cn 状态接口，视频和图文都能取
      const bid: string = Parser.weiboBid(url);
      if (bid.length < 3) {
        return null;
      }
      try {
        const sapi: string = 'https://m.weibo.cn/api/statuses/show?id=' + bid + '&locale=zh-CN';
        const sr: HttpResp = await Http.getText(sapi, UA_IOS, 'https://m.weibo.cn/', cookie);
        if (!sr.ok || sr.body.length < 20) {
          return null;
        }
        const sb: string = TextKit.unescape(sr.body);
        if (sb.indexOf('"ok":0') >= 0 || sb.indexOf('"ok": 0') >= 0) {
          return null;
        }
        const si = new MediaItem();
        si.platform = 'weibo';
        si.platformName = '社交';
        si.referer = 'https://m.weibo.cn/';
        let st: string = TextKit.grab(sb, '"text_raw":"([^"]{1,200})');
        st = st.replace(/<[^>]+>/g, '');
        si.title = st.length > 40 ? st.substring(0, 40) : st;
        si.author = TextKit.grab(sb, '"screen_name":"([^"]{1,40})');
        si.cover = TextKit.grab(sb, '"page_pic":"([^"]+)"');
        const vkeys: string[] = ['stream_url_hd', 'mp4_720p_mp4', 'stream_url', 'mp4_hd_url', 'mp4_sd_url'];
        const vlabels: string[] = ['高清', '720P', '原画', '高清', '标清'];
        const seenV: Set<string> = new Set<string>();
        for (let vi = 0; vi < vkeys.length && si.variants.length < 4; vi++) {
          const vu: string = TextKit.grab(sb, '"' + vkeys[vi] + '":"([^"]+)"');
          if (vu.length > 8 && !seenV.has(vu)) {
            seenV.add(vu);
            if (si.videoUrl.length === 0) {
              si.videoUrl = vu;
            }
            const mv = new MediaVariant();
            mv.label = vlabels[vi] + (si.variants.length === 0 ? '' : (' · 线路' + (si.variants.length + 1)));
            mv.url = vu;
            si.variants.push(mv);
          }
        }
        if (si.videoUrl.length > 0) {
          si.noWatermark = true;
        }
        const pics: string[] = TextKit.grabAll(sb, '"large":\\{"url":"([^"]+)"');
        const seenP: Set<string> = new Set<string>();
        for (let i = 0; i < pics.length && si.images.length < 12; i++) {
          if (pics[i].length > 10 && !seenP.has(pics[i])) {
            seenP.add(pics[i]);
            si.images.push(pics[i]);
          }
        }
        if (si.cover.length === 0 && si.images.length > 0) {
          si.cover = si.images[0];
        }
        if (si.videoUrl.length === 0 && si.images.length > 0) {
          si.platformName = '图文';
        }
        if (si.videoUrl.length > 0 || si.images.length > 0) {
          return si;
        }
        return null;
      } catch (e) {
        return null;
      }
    }
    try {
      const api: string = 'https://h5.video.weibo.com/api/component?page=/show/' + oid;
      const body: string = 'data={"Component_Play_Playinfo":{"oid":"' + oid + '"}}';
      const headers: Record<string, string> = {
        'User-Agent': UA_IOS,
        'Referer': 'https://h5.video.weibo.com/show/' + oid,
        'Accept': 'application/json',
        'X-Requested-With': 'XMLHttpRequest'
      };
      let resp: HttpResp = await Http.postFormH(api, body, headers);
      if (!resp.ok || resp.body.length < 20) {
        await new Promise<void>((resolve: () => void) => {
          setTimeout(() => {
            resolve();
          }, 500);
        });
        resp = await Http.postFormH(api, body, headers);
      }
      if (!resp.ok) {
        return null;
      }
      let res: WbH5Res = {};
      try {
        res = JSON.parse(resp.body) as WbH5Res;
      } catch (e) {
        return null;
      }
      const data: WbH5Data | undefined = res.data;
      if (data === undefined || data === null) {
        return null;
      }
      const pi: WbH5Info | undefined = data.Component_Play_Playinfo;
      if (pi === undefined || pi === null) {
        return null;
      }
      const urls: Record<string, string> | undefined = pi.urls;
      const vs: WbQ[] = [];
      if (urls !== undefined && urls !== null) {
        const keys: string[] = Object.keys(urls);
        for (let i = 0; i < keys.length; i++) {
          const key: string = keys[i];
          let u: string = urls[key];
          if (u === undefined || u === null || u.length < 8) {
            continue;
          }
          if (u.indexOf('//') === 0) {
            u = 'https:' + u;
          }
          let w: number = 0;
          let h: number = 0;
          const tm: RegExpMatchArray | null = u.match(/[?&]template=([0-9]+)x([0-9]+)/);
          if (tm !== null && tm.length > 2) {
            w = Number(tm[1]);
            h = Number(tm[2]);
          }
          vs.push({ q: key, u: u, w: w, h: h });
        }
      }
      if (vs.length === 0 && pi.stream_url !== undefined && pi.stream_url !== null && pi.stream_url.length > 8) {
        let su: string = pi.stream_url;
        if (su.indexOf('//') === 0) {
          su = 'https:' + su;
        }
        let sw: number = 0;
        let sh: number = 0;
        const stm: RegExpMatchArray | null = su.match(/[?&]template=([0-9]+)x([0-9]+)/);
        if (stm !== null && stm.length > 2) {
          sw = Number(stm[1]);
          sh = Number(stm[2]);
        }
        vs.push({ q: '默认', u: su, w: sw, h: sh });
      }
      if (vs.length === 0) {
        return null;
      }
      vs.sort((a: WbQ, b: WbQ): number => b.w * b.h - a.w * a.h);
      const item: MediaItem = new MediaItem();
      item.platform = 'weibo';
      item.platformName = '社交';
      item.referer = 'https://h5.video.weibo.com/';
      item.noWatermark = false;
      if (pi.title !== undefined && pi.title !== null && pi.title.length > 0) {
        item.title = pi.title.length > 40 ? pi.title.substring(0, 40) : pi.title;
      }
      if (pi.nickname !== undefined && pi.nickname !== null && pi.nickname.length > 0) {
        item.author = pi.nickname;
      }
      if (pi.cover_image !== undefined && pi.cover_image !== null && pi.cover_image.length > 0) {
        item.cover = pi.cover_image.indexOf('//') === 0 ? 'https:' + pi.cover_image : pi.cover_image;
      }
      if (pi.duration !== undefined && pi.duration !== null) {
        if (typeof pi.duration === 'number' && pi.duration > 0) {
          item.durationSec = Math.round(pi.duration);
        } else if (typeof pi.duration === 'string') {
          const parts: string[] = pi.duration.split(':');
          let ds: number = 0;
          for (let di = 0; di < parts.length; di++) {
            const dn: number = Number(parts[di]);
            if (!isNaN(dn) && dn >= 0) {
              ds = ds * 60 + dn;
            }
          }
          if (ds > 0) {
            item.durationSec = ds;
          }
        }
      }
      const seen: Set<string> = new Set<string>();
      for (let i = 0; i < vs.length; i++) {
        if (vs[i].u.length < 10 || seen.has(vs[i].u)) {
          continue;
        }
        seen.add(vs[i].u);
        let lab: string = vs[i].q.length > 0 ? vs[i].q : '视频';
        if (vs[i].w > 0 && vs[i].h > 0) {
          lab = lab + ' · ' + vs[i].w + '×' + vs[i].h;
        }
        const mv: MediaVariant = new MediaVariant();
        mv.label = lab;
        mv.url = vs[i].u;
        item.variants.push(mv);
        if (item.videoUrl.length === 0) {
          item.videoUrl = vs[i].u;
        }
      }
      if (item.videoUrl.length === 0) {
        return null;
      }
      return item;
    } catch (e) {
      return null;
    }
  }

  /* ---------------- Instagram / TikTok（embed 页直取） ---------------- */

  private static async parseInstagram(url: string, cookie: string): Promise<MediaItem | null> {
    const code: string = TextKit.grab(url, 'instagram\\.com/(?:p|reel|reels|tv)/([A-Za-z0-9_-]{5,})');
    if (code.length < 5) {
      return null;
    }
    const api: string = 'https://www.instagram.com/p/' + code + '/embed/captioned/';
    const resp: HttpResp = await Http.getText(api, UA_PC, 'https://www.instagram.com/', cookie, 15000);
    if (!resp.ok || resp.body.length < 200) {
      return null;
    }
    const body: string = TextKit.unescape(resp.body);
    const item = new MediaItem();
    item.platform = 'instagram';
    item.platformName = Parser.platformName('instagram');
    item.referer = 'https://www.instagram.com/';
    item.noWatermark = true;
    item.title = TextKit.cleanTitle(TextKit.grab(body, '"caption"\\s*:\\s*"([^"]{1,120})'));
    if (item.title.length === 0) {
      item.title = TextKit.cleanTitle(TextKit.grab(body, '"accessibility_caption"\\s*:\\s*"([^"]{1,120})'));
    }
    if (item.title.length === 0) {
      item.title = 'Instagram ' + code;
    }
    item.author = TextKit.grab(body, '"username"\\s*:\\s*"([^"]{1,40})');
    const vids: string[] = TextKit.grabAll(body, '"video_url"\\s*:\\s*"([^"]+)"');
    for (let i = 0; i < vids.length && item.variants.length < 4; i++) {
      let vu: string = vids[i];
      if (vu.indexOf('//') === 0) {
        vu = 'https:' + vu;
      }
      if (vu.indexOf('http') === 0 && item.variants.length === 0) {
        item.videoUrl = vu;
        item.variants.push(Parser.mkVariant('视频直链', vu));
      }
    }
    const imgs: string[] = TextKit.grabAll(body, '"display_url"\\s*:\\s*"([^"]+)"');
    for (let i = 0; i < imgs.length && item.images.length < 12; i++) {
      let iu: string = imgs[i];
      if (iu.indexOf('//') === 0) {
        iu = 'https:' + iu;
      }
      if (iu.indexOf('http') === 0 && item.images.indexOf(iu) < 0) {
        item.images.push(iu);
      }
    }
    item.cover = item.images.length > 0 ? item.images[0] : TextKit.grab(body, '"thumbnail_src"\\s*:\\s*"([^"]+)"');
    if (item.videoUrl.length === 0 && item.images.length === 0) {
      return null;
    }
    return item;
  }

  private static async parseTiktok(url: string, cookie: string): Promise<MediaItem | null> {
    let vid: string = TextKit.grab(url, '/video/(\\d{12,})');
    if (vid.length === 0) {
      vid = TextKit.grab(url, 'embed(?:/v2)?/(\\d{12,})');
    }
    if (vid.length === 0) {
      return null;
    }
    const api: string = 'https://www.tiktok.com/embed/v2/' + vid;
    const resp: HttpResp = await Http.getText(api, UA_IOS, 'https://www.tiktok.com/', cookie, 15000);
    if (!resp.ok || resp.body.length < 200) {
      return null;
    }
    const body: string = TextKit.unescape(resp.body);
    const item = new MediaItem();
    item.platform = 'tiktok';
    item.platformName = Parser.platformName('tiktok');
    item.referer = 'https://www.tiktok.com/';
    item.noWatermark = true;
    item.title = TextKit.cleanTitle(TextKit.grab(body, '"desc"\\s*:\\s*"([^"]{1,120})'));
    if (item.title.length === 0) {
      item.title = 'TikTok ' + vid;
    }
    item.author = TextKit.grab(body, '"unique_id"\\s*:\\s*"([^"]{1,40})');
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '"nickname"\\s*:\\s*"([^"]{1,40})');
    }
    item.cover = TextKit.grab(body, '"originCover"\\s*:\\s*"([^"]+)"');
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"cover"\\s*:\\s*"([^"]+)"');
    }
    let best: string = '';
    const keys: string[] = ['playAddr', 'downloadAddr', 'play_api', 'playUrl', 'play_url'];
    for (let i = 0; i < keys.length && best.length === 0; i++) {
      let pv: string = TextKit.grab(body, '"' + keys[i] + '"\\s*:\\s*"([^"]+)"');
      if (pv.indexOf('//') === 0) {
        pv = 'https:' + pv;
      }
      if (pv.indexOf('http') === 0) {
        best = pv;
      }
    }
    if (best.length === 0) {
      return null;
    }
    item.videoUrl = best;
    item.variants.push(Parser.mkVariant('视频直链', best));
    return item;
  }

  /* ---------------- 腾讯视频 ---------------- */

  private static tencentVid(url: string): string {
    const m1: RegExpMatchArray | null = url.match(/\/x\/page\/([A-Za-z0-9]+)\.html/);
    if (m1 !== null && m1.length > 1) {
      return m1[1];
    }
    const m2: RegExpMatchArray | null = url.match(/\/x\/cover[^/]*\/(?:[^/]+\/)?([A-Za-z0-9]+)\.html/);
    if (m2 !== null && m2.length > 1) {
      return m2[1];
    }
    const m3: RegExpMatchArray | null = url.match(/[?&]vid=([A-Za-z0-9]+)/);
    if (m3 !== null && m3.length > 1) {
      return m3[1];
    }
    const m4: RegExpMatchArray | null = url.match(/\/([A-Za-z0-9]{10,12})\.html/);
    if (m4 !== null && m4.length > 1) {
      return m4[1];
    }
    return '';
  }

  private static tencentParseJson(raw: string): TxInfo | null {
    let s: string = raw;
    const i: number = s.indexOf('{');
    if (i < 0) {
      return null;
    }
    s = s.substring(i);
    const end: number = s.lastIndexOf('}');
    if (end > 0) {
      s = s.substring(0, end + 1);
    }
    try {
      return JSON.parse(s) as TxInfo;
    } catch (e) {
      return null;
    }
  }

  private static async tencentInfo(vid: string, defn: string): Promise<TxInfo | null> {
    const api: string = 'https://vv.video.qq.com/getinfo?vids=' + vid
      + '&platform=101001&charge=0&otype=json&defn=' + defn;
    const resp: HttpResp = await Http.getText(api, UA_PC, 'https://v.qq.com/', '');
    if (!resp.ok) {
      return null;
    }
    return Parser.tencentParseJson(resp.body);
  }

  private static async parseTencent(url: string): Promise<MediaItem | null> {
    const vid: string = Parser.tencentVid(url);
    if (vid.length < 5) {
      return null;
    }
    const first: TxInfo | null = await Parser.tencentInfo(vid, 'shd');
    if (first === null) {
      return null;
    }
    const fis: TxFi[] = (first.fl !== undefined && first.fl !== null && first.fl.fi !== undefined
      && first.fl.fi !== null) ? first.fl.fi : [];
    if (fis.length === 0) {
      return null;
    }
    const item = new MediaItem();
    item.platform = 'tencent';
    item.platformName = Parser.platformName('tencent');
    item.referer = 'https://v.qq.com/';
    item.noWatermark = true;

    let firstVi: TxVi | null = null;
    if (first.vl !== undefined && first.vl !== null && first.vl.vi !== undefined
      && first.vl.vi !== null && first.vl.vi.length > 0) {
      firstVi = first.vl.vi[0];
    }
    if (firstVi !== null) {
      const ti: string = firstVi.ti !== undefined && firstVi.ti !== null ? firstVi.ti : '';
      if (ti.length > 0 && ti.indexOf('http') !== 0) {
        item.title = ti;
      }
      if (firstVi.td !== undefined && firstVi.td !== null) {
        const td: number = Number(firstVi.td);
        if (!isNaN(td) && td > 0) {
          item.durationSec = Math.round(td);
        }
      }
    }
    if (item.title.length === 0) {
      const pg: HttpResp = await Http.getText(url, UA_PC, 'https://v.qq.com/', '');
      if (pg.ok) {
        const t: string = TextKit.grab(pg.body, '<title>([^<]{1,120})</title>');
        if (t.length > 0 && t !== '腾讯视频') {
          item.title = t;
        }
      }
    }
    if (item.title.length === 0) {
      item.title = '腾讯视频 ' + vid;
    }
    item.cover = 'https://puui.qpic.cn/vpic_cover/' + vid + '/' + vid + '_hz.jpg/496';

    // 按高度从高到低排，逐个清晰度请求直链；前 6 个不同标签
    const sorted: TxFi[] = [];
    for (let i = 0; i < fis.length; i++) {
      sorted.push(fis[i]);
    }
    for (let i = 0; i < sorted.length; i++) {
      for (let j = i + 1; j < sorted.length; j++) {
        const hi: number = sorted[i].height !== undefined && sorted[i].height !== null
          ? sorted[i].height as number : 0;
        const hj: number = sorted[j].height !== undefined && sorted[j].height !== null
          ? sorted[j].height as number : 0;
        if (hj > hi) {
          const tf: TxFi = sorted[i];
          sorted[i] = sorted[j];
          sorted[j] = tf;
        }
      }
    }
    for (let i = 0; i < sorted.length; i++) {
      const name: string = sorted[i].name !== undefined && sorted[i].name !== null
        ? sorted[i].name as string : '';
      if (name.length === 0) {
        continue;
      }
      let info: TxInfo | null = null;
      if (name === 'shd' && first.vl !== undefined) {
        info = first;
      } else {
        info = await Parser.tencentInfo(vid, name);
      }
      if (info === null || info.vl === undefined || info.vl === null || info.vl.vi === undefined
        || info.vl.vi === null || info.vl.vi.length === 0) {
        continue;
      }
      const vi: TxVi = info.vl.vi[0];
      const fn: string = vi.fn !== undefined && vi.fn !== null ? vi.fn : '';
      const key: string = vi.fvkey !== undefined && vi.fvkey !== null ? vi.fvkey : '';
      if (fn.length === 0 || key.length === 0 || vi.ul === undefined || vi.ul === null
        || vi.ul.ui === undefined || vi.ul.ui === null || vi.ul.ui.length === 0) {
        continue;
      }
      let base: string = '';
      for (let u = 0; u < vi.ul.ui.length; u++) {
        const uu: string = vi.ul.ui[u].url !== undefined && vi.ul.ui[u].url !== null
          ? vi.ul.ui[u].url as string : '';
        if (uu.length > 10) {
          base = uu;
          break;
        }
      }
      if (base.length === 0) {
        continue;
      }
      // 腾讯 CDN（ugchsy.gtimg.com）证书链在鸿蒙系统下载器里校验不通过，保持接口返回的 http 协议
      const full: string = base + fn + '?vkey=' + key;
      const res: string = sorted[i].resolution !== undefined && sorted[i].resolution !== null
        ? sorted[i].resolution as string : '';
      const h: number = sorted[i].height !== undefined && sorted[i].height !== null
        ? sorted[i].height as number : 0;
      let lab: string = res.length > 0 ? res : (h > 0 ? Parser.hlsLabel(h) : '视频');
      let dup: boolean = false;
      for (let k = 0; k < item.variants.length; k++) {
        if (item.variants[k].label === lab) {
          dup = true;
          break;
        }
      }
      if (dup) {
        continue;
      }
      item.variants.push(Parser.mkVariant(lab, full));
      if (item.videoUrl.length === 0) {
        item.videoUrl = full;
      }
    }
    if (item.videoUrl.length === 0) {
      return null;
    }
    return item;
  }

  /* ---------------- Vimeo ---------------- */

  private static async parseVimeo(url: string): Promise<MediaItem | null> {
    const vid: string = TextKit.grab(url, 'vimeo\\.com/(?:video/)?(\\d+)');
    if (vid.length < 5) {
      return null;
    }
    const hash: string = TextKit.grab(url, 'vimeo\\.com/(?:video/)?' + vid + '/([0-9a-zA-Z]{6,})');
    let api: string = 'https://player.vimeo.com/video/' + vid + '/config';
    if (hash.length > 0) {
      api += '?h=' + hash;
    }
    const resp: HttpResp = await Http.getText(api, UA_PC, 'https://vimeo.com/', '', 20000);
    if (!resp.ok || resp.body.length < 20) {
      return null;
    }
    let cfg: VmConfig | null = null;
    try {
      cfg = JSON.parse(resp.body) as VmConfig;
    } catch (e) {
      cfg = null;
    }
    if (cfg === null || cfg.request === undefined || cfg.request === null
      || cfg.request.files === undefined || cfg.request.files === null) {
      return null;
    }
    const files: VmFiles = cfg.request.files;
    const video: VmVideo = (cfg.video !== undefined && cfg.video !== null) ? cfg.video : {};
    const item = new MediaItem();
    item.platform = 'vimeo';
    item.platformName = Parser.platformName('vimeo');
    item.referer = 'https://vimeo.com/';
    item.noWatermark = true;
    item.title = (video.title !== undefined && video.title !== null) ? video.title : '';
    const owner: VmOwner | undefined = video.owner;
    item.author = (owner !== undefined && owner !== null && owner.name !== undefined && owner.name !== null)
      ? owner.name : '';
    if (video.duration !== undefined && video.duration !== null && video.duration > 0) {
      item.durationSec = Math.round(video.duration);
    }
    item.cover = (video.thumbnail_url !== undefined && video.thumbnail_url !== null) ? video.thumbnail_url : '';
    if (item.title.length === 0) {
      item.title = 'Vimeo ' + vid;
    }

    // 1) 渐进式 MP4：按高度从高到低去重
    const prog: VmProgressive[] = (files.progressive !== undefined && files.progressive !== null)
      ? files.progressive : [];
    const sorted: VmProgressive[] = [];
    for (let i = 0; i < prog.length; i++) {
      sorted.push(prog[i]);
    }
    for (let i = 0; i < sorted.length; i++) {
      for (let j = i + 1; j < sorted.length; j++) {
        const shi: number | undefined = sorted[i].height;
        const shj: number | undefined = sorted[j].height;
        const hi: number = (shi !== undefined && shi !== null) ? shi : 0;
        const hj: number = (shj !== undefined && shj !== null) ? shj : 0;
        if (hj > hi) {
          const tp: VmProgressive = sorted[i];
          sorted[i] = sorted[j];
          sorted[j] = tp;
        }
      }
    }
    for (let i = 0; i < sorted.length; i++) {
      const su: string | undefined = sorted[i].url;
      const purl: string = (su !== undefined && su !== null) ? su : '';
      if (purl.length < 12) {
        continue;
      }
      const sh: number | undefined = sorted[i].height;
      const h: number = (sh !== undefined && sh !== null) ? sh : 0;
      const sq: string | undefined = sorted[i].quality;
      let lab: string = (sq !== undefined && sq !== null) ? sq.toUpperCase() : '';
      if (lab.length === 0) {
        lab = h > 0 ? Parser.hlsLabel(h) : '视频';
      }
      let dup: boolean = false;
      for (let k = 0; k < item.variants.length; k++) {
        if (item.variants[k].label === lab) {
          dup = true;
          break;
        }
      }
      if (dup) {
        continue;
      }
      item.variants.push(Parser.mkVariant(lab, purl));
      if (item.videoUrl.length === 0) {
        item.videoUrl = purl;
      }
    }
    if (item.videoUrl.length > 0) {
      return item;
    }

    // 2) 无渐进式时取 HLS 主清单，展开多档分辨率
    const hls: VmHls | undefined = files.hls;
    let master: string = '';
    if (hls !== undefined && hls !== null && hls.cdns !== undefined && hls.cdns !== null) {
      const key: string = (hls.default_cdn !== undefined && hls.default_cdn !== null) ? hls.default_cdn : '';
      let cdn: VmCdn | undefined = hls.cdns[key];
      if (cdn === undefined || cdn === null) {
        const names: string[] = Object.keys(hls.cdns);
        if (names.length > 0) {
          cdn = hls.cdns[names[0]];
        }
      }
      if (cdn !== undefined && cdn !== null) {
        if (cdn.avc_url !== undefined && cdn.avc_url !== null && cdn.avc_url.length > 12) {
          master = cdn.avc_url;
        } else if (cdn.url !== undefined && cdn.url !== null && cdn.url.length > 12) {
          master = cdn.url;
        }
      }
    }
    if (master.length === 0) {
      return null;
    }
    // DRM（FairPlay/Widevine/PlayReady）加密流无法本地解密，提前明确报错，避免下载合流阶段才失败
    const drm: Record<string, string> | undefined = cfg.request.drm;
    const hasDrm: boolean = (drm !== undefined && drm !== null && Object.keys(drm).length > 0)
      || master.indexOf('/playlist/drm/') >= 0;
    if (hasDrm) {
      throw new Error('Vimeo DRM protected video');
    }
    item.videoUrl = master;
    const added: boolean = await Parser.addHlsVariants(master, 'https://player.vimeo.com/', '', item);
    if (!added || item.variants.length === 0) {
      item.variants.push(Parser.mkVariant('HLS 流', master));
    }
    return item;
  }

  /* ---------------- AcFun ---------------- */

  private static async parseAcfun(url: string): Promise<MediaItem | null> {
    const resp: HttpResp = await Http.getText(url, UA_PC, 'https://www.acfun.cn/', '', 20000);
    if (!resp.ok || resp.body.length < 500) {
      return null;
    }
    const body: string = resp.body;
    let vi: number = body.indexOf('window.videoInfo = ');
    if (vi < 0) {
      vi = body.indexOf('window.pageInfo = ');
    }
    if (vi < 0) {
      return null;
    }
    const start: number = body.indexOf('{', vi);
    if (start < 0) {
      return null;
    }
    const js: string = Parser.jsonObjectAt(body, start);
    if (js.length === 0) {
      return null;
    }
    let info: AcInfo = {};
    try {
      info = JSON.parse(js) as AcInfo;
    } catch (e) {
      return null;
    }
    const cur: AcCur | undefined = info.currentVideoInfo;
    if (cur === undefined || cur === null || cur.ksPlayJson === undefined || cur.ksPlayJson === null
      || cur.ksPlayJson.length < 20) {
      return null;
    }
    let ks: AcKs = {};
    try {
      ks = JSON.parse(cur.ksPlayJson) as AcKs;
    } catch (e) {
      return null;
    }
    const sets: AcSet[] | undefined = ks.adaptationSet;
    if (sets === undefined || sets === null || sets.length === 0) {
      return null;
    }
    const reps: AcRep[] = (sets[0].representation !== undefined && sets[0].representation !== null)
      ? sets[0].representation : [];
    if (reps.length === 0) {
      return null;
    }
    const item = new MediaItem();
    item.platform = 'acfun';
    item.platformName = Parser.platformName('acfun');
    item.referer = 'https://www.acfun.cn/';
    item.noWatermark = true;
    item.title = (info.title !== undefined && info.title !== null) ? info.title : '';
    const au: AcUser | undefined = info.user;
    item.author = (au !== undefined && au !== null && au.name !== undefined && au.name !== null) ? au.name : '';
    item.cover = (info.coverUrl !== undefined && info.coverUrl !== null) ? info.coverUrl : '';
    const dm: number | undefined = cur.durationMillis;
    if (dm !== undefined && dm !== null && dm > 0) {
      item.durationSec = Math.round(dm / 1000);
    } else if (sets[0].duration !== undefined && sets[0].duration !== null && sets[0].duration > 0) {
      item.durationSec = Math.round(sets[0].duration / 1000);
    }

    // 按高度降序排，4K/1080P+/1080P/720P... 去重取前 6 档
    const sorted: AcRep[] = [];
    for (let i = 0; i < reps.length; i++) {
      sorted.push(reps[i]);
    }
    for (let i = 0; i < sorted.length; i++) {
      for (let j = i + 1; j < sorted.length; j++) {
        const shi: number | undefined = sorted[i].height;
        const shj: number | undefined = sorted[j].height;
        const hi: number = (shi !== undefined && shi !== null) ? shi : 0;
        const hj: number = (shj !== undefined && shj !== null) ? shj : 0;
        if (hj > hi) {
          const tr: AcRep = sorted[i];
          sorted[i] = sorted[j];
          sorted[j] = tr;
        }
      }
    }
    for (let i = 0; i < sorted.length; i++) {
      const ru: string | undefined = sorted[i].url;
      const rurl: string = (ru !== undefined && ru !== null) ? ru : '';
      if (rurl.length < 12) {
        continue;
      }
      const sh: number | undefined = sorted[i].height;
      const h: number = (sh !== undefined && sh !== null) ? sh : 0;
      const ql: string | undefined = sorted[i].qualityLabel;
      let lab: string = (ql !== undefined && ql !== null && ql.length > 0) ? ql : '';
      if (lab.length === 0) {
        lab = h > 0 ? Parser.hlsLabel(h) : '视频';
      }
      let dup: boolean = false;
      for (let k = 0; k < item.variants.length; k++) {
        if (item.variants[k].label === lab) {
          dup = true;
          break;
        }
      }
      if (dup) {
        continue;
      }
      item.variants.push(Parser.mkVariant(lab, rurl));
      if (item.videoUrl.length === 0) {
        item.videoUrl = rurl;
      }
    }
    if (item.videoUrl.length === 0) {
      return null;
    }
    return item;
  }

  /* ---------------- 好看视频 ---------------- */
  private static async parseHaokan(url: string): Promise<MediaItem | null> {
    const vid: string = TextKit.grab(url, '[?&]vid=(\\d+)');
    if (vid.length < 8) {
      return null;
    }
    // PC 端页面是 SPA 不含播放数据；移动端 UA 的 SSR 页面内嵌 window.__PRELOADED_STATE__
    const resp: HttpResp = await Http.getText('https://haokan.baidu.com/v?vid=' + vid, UA_IOS,
      'https://haokan.baidu.com/', '');
    if (!resp.ok || resp.body.length < 500) {
      return null;
    }
    const body: string = resp.body;
    const ki: number = body.indexOf('__PRELOADED_STATE__');
    if (ki < 0) {
      return null;
    }
    const start: number = body.indexOf('{', ki);
    if (start < 0) {
      return null;
    }
    // 状态对象后面还有 `; document.querySelector...` 脚本，需按花括号配对截取
    const js: string = Parser.jsonObjectAt(body, start);
    if (js.length === 0) {
      return null;
    }
    let st: HkState = {};
    try {
      st = JSON.parse(js) as HkState;
    } catch (e) {
      return null;
    }
    const meta: HkMeta | undefined = st.curVideoMeta;
    if (meta === undefined || meta === null) {
      return null;
    }
    const item = new MediaItem();
    item.platform = 'haokan';
    item.platformName = Parser.platformName('haokan');
    item.referer = 'https://haokan.baidu.com/';
    item.title = meta.title !== undefined && meta.title !== null ? meta.title : '';
    item.author = meta.source_name !== undefined && meta.source_name !== null ? meta.source_name : '';
    if (meta.duration !== undefined && meta.duration !== null) {
      const du: number = Number(meta.duration);
      if (!isNaN(du) && du > 0) {
        item.durationSec = Math.round(du > 100000 ? du / 1000 : du);
      }
    }
    let cover: string = meta.poster !== undefined && meta.poster !== null ? meta.poster : '';
    if (cover.indexOf('//') === 0) {
      cover = 'https:' + cover;
    }
    item.cover = cover;

    const cl: HkClarity[] = (meta.clarityUrl !== undefined && meta.clarityUrl !== null) ? meta.clarityUrl : [];
    const cands: HkClarity[] = [];
    for (let i = 0; i < cl.length; i++) {
      const cu: string = cl[i].url !== undefined && cl[i].url !== null ? cl[i].url as string : '';
      if (cu.length > 10) {
        cands.push(cl[i]);
      }
    }
    for (let i = 0; i < cands.length; i++) {
      for (let j = i + 1; j < cands.length; j++) {
        if (Parser.haokanH(cands[j]) > Parser.haokanH(cands[i])) {
          const tf: HkClarity = cands[i];
          cands[i] = cands[j];
          cands[j] = tf;
        }
      }
    }
    for (let i = 0; i < cands.length; i++) {
      const u: string = cands[i].url as string;
      const h: number = Parser.haokanH(cands[i]);
      let lab: string = h > 0 ? Parser.hlsLabel(h) : '';
      if (lab.length === 0) {
        lab = cands[i].title !== undefined && cands[i].title !== null ? cands[i].title as string : '视频';
      }
      let dup: boolean = false;
      for (let k = 0; k < item.variants.length; k++) {
        if (item.variants[k].label === lab) {
          dup = true;
          break;
        }
      }
      if (dup) {
        continue;
      }
      item.variants.push(Parser.mkVariant(lab, u));
      if (item.videoUrl.length === 0) {
        item.videoUrl = u;
      }
    }
    if (item.videoUrl.length === 0) {
      let pu: string = meta.playurl !== undefined && meta.playurl !== null ? meta.playurl : '';
      if (pu.length === 0 && meta.html5_playurl !== undefined && meta.html5_playurl !== null) {
        pu = meta.html5_playurl;
      }
      if (pu.length > 10) {
        item.videoUrl = pu;
        item.variants.push(Parser.mkVariant('视频直链', pu));
      }
    }
    if (item.videoUrl.length === 0) {
      return null;
    }
    if (item.title.length === 0) {
      item.title = '好看视频 ' + vid;
    }
    return item;
  }

  /** 从 start 处的 '{' 开始按花括号配对（忽略字符串内的括号）截取一个完整 JSON 对象 */
  private static jsonObjectAt(s: string, start: number): string {
    let depth: number = 0;
    let inStr: boolean = false;
    let esc: boolean = false;
    for (let i = start; i < s.length; i++) {
      const ch: string = s.charAt(i);
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch === '\\') {
          esc = true;
        } else if (ch === '"') {
          inStr = false;
        }
        continue;
      }
      if (ch === '"') {
        inStr = true;
      } else if (ch === '{') {
        depth++;
      } else if (ch === '}') {
        depth--;
        if (depth === 0) {
          return s.substring(start, i + 1);
        }
      }
    }
    return '';
  }

  /** 好看视频 vodVideoHW 形如 "1080$$1920"，取短边作为画质依据 */
  private static haokanH(c: HkClarity): number {
    const hw: string = c.vodVideoHW !== undefined && c.vodVideoHW !== null ? c.vodVideoHW as string : '';
    if (hw.length === 0) {
      return 0;
    }
    const parts: string[] = hw.split('$$');
    let m: number = 0;
    for (let i = 0; i < parts.length; i++) {
      const n: number = Number(parts[i]);
      if (!isNaN(n) && n > 0 && (m === 0 || n < m)) {
        m = n;
      }
    }
    return m;
  }

  /** 从 start 处的 '[' 开始按方括号配对截取一个完整 JSON 数组 */
  private static jsonArrayAt(s: string, start: number): string {
    let depth: number = 0;
    let inStr: boolean = false;
    let esc: boolean = false;
    for (let i = start; i < s.length; i++) {
      const ch: string = s.charAt(i);
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch === '\\') {
          esc = true;
        } else if (ch === '"') {
          inStr = false;
        }
        continue;
      }
      if (ch === '"') {
        inStr = true;
      } else if (ch === '[') {
        depth++;
      } else if (ch === ']') {
        depth--;
        if (depth === 0) {
          return s.substring(start, i + 1);
        }
      }
    }
    return '';
  }

  /* ---------------- 抖音 ---------------- */

  private static async parseDouyin(url: string, cookie: string,
                                   preferNoWm: boolean): Promise<MediaItem | null> {
    const resp: HttpResp = await Http.getText(url, UA_IOS, 'https://www.douyin.com/', cookie);
    if (!resp.ok) {
      return null;
    }
    const body: string = TextKit.unescape(resp.body);
    if (body.length < 200) {
      return null;
    }

    const item = new MediaItem();
    item.platform = 'douyin';
    item.platformName = '短视频';
    item.referer = 'https://www.douyin.com/';

    item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>');
    if (item.title.endsWith(' - 抖音')) {
      item.title = item.title.replace(' - 抖音', '');
    }
    const desc: string = TextKit.grab(body, '"desc":"([^"]{1,200})');
    if (desc.length > 0 && (item.title.length === 0 || desc.length > item.title.length)) {
      item.title = desc;
    }
    item.author = TextKit.grab(body, '"nickname":"([^"]{1,40})');
    item.cover = TextKit.grab(body, '"origin_cover":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"cover":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    }
    const dur: string = TextKit.grab(body, '"duration":(\\d{3,8})');
    if (dur.length > 0) {
      item.durationSec = Math.floor(Number(dur) / 1000);
    }

    // 图文作品：取 images 数组里的图片；去重并最多 12 张
    const imgAt: number = body.indexOf('"images":[');
    if (imgAt >= 0) {
      const arr: string = Parser.jsonArrayAt(body, imgAt + 9);
      if (arr.length > 2) {
        const urls: string[] = TextKit.grabAll(arr, '"url_list":\\["([^"]+)"');
        const seenImg: Set<string> = new Set<string>();
        for (let i = 0; i < urls.length && item.images.length < 12; i++) {
          if (urls[i].length > 10 && !seenImg.has(urls[i])) {
            seenImg.add(urls[i]);
            item.images.push(urls[i]);
          }
        }
        if (item.images.length > 0 && item.cover.length === 0) {
          item.cover = item.images[0];
        }
      }
    }

    // 策略一：play_addr 直链，playwm -> play 即无水印
    const playAddr: string = TextKit.grab(body, '"play_addr":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
    if (playAddr.length > 0) {
      const clean: string = preferNoWm ? playAddr.replace('/playwm/', '/play/').replace('playwm', 'play') : playAddr;
      item.videoUrl = clean;
      item.noWatermark = preferNoWm;
      const v1 = new MediaVariant();
      v1.label = preferNoWm ? '原画 · 无水印' : '原画 · 平台原链';
      v1.url = clean;
      item.variants.push(v1);
      if (preferNoWm) {
        const v2 = new MediaVariant();
        v2.label = '720P · 无水印';
        v2.url = clean.replace('ratio=1080p', 'ratio=720p');
        if (v2.url !== clean) {
          item.variants.push(v2);
        }
      }
    }

    // 策略二：页面里任意 mp4 直链兜底
    if (item.videoUrl.length === 0) {
      const mp4s: string[] = TextKit.grabAll(body, '(https?://[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
      for (let i = 0; i < mp4s.length; i++) {
        const cand: string = mp4s[i];
        if (cand.indexOf('playwm') >= 0) {
          continue;
        }
        item.videoUrl = cand;
        item.noWatermark = cand.indexOf('watermark') < 0;
        break;
      }
    }

    if (item.videoUrl.length === 0 && item.images.length > 0) {
      item.platformName = '图文';
    }

    if (item.videoUrl.length === 0) {
      // 策略三：旧版 iteminfo 接口
      const id: string = TextKit.grab(body, '"aweme_id":"(\\d{15,25})');
      if (id.length > 0) {
        const api: string = 'https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids=' + id;
        const r2: HttpResp = await Http.getText(api, UA_IOS, 'https://www.iesdouyin.com/', cookie);
        if (r2.ok) {
          const b2: string = TextKit.unescape(r2.body);
          const pa: string = TextKit.grab(b2, '"play_addr":\\{"uri":"[^"]*","url_list":\\["([^"]+)');
          if (pa.length > 0) {
            item.videoUrl = preferNoWm ? pa.replace('playwm', 'play') : pa;
            item.noWatermark = preferNoWm;
          }
        }
      }
    }

    return item;
  }

  /* ---------------- 小红书 ---------------- */

  private static async parseXhs(url: string, cookie: string): Promise<MediaItem | null> {
    const ref: string = 'https://www.xiaohongshu.com/';
    let resp: HttpResp = await Http.getText(url, UA_IOS, ref, cookie);
    if (!resp.ok) {
      return null;
    }
    let body: string = resp.body;
    // 短链中转页（系统未跟随 302 时）→ 取出 location 再抓一次
    if (body.length < 3000 && body.indexOf('__INITIAL_STATE__') < 0 &&
      body.indexOf('xiaohongshu.com') >= 0) {
      const loc: string = TextKit.grab(body, 'href="(https://www\\.xiaohongshu\\.com[^"]+)"');
      if (loc.length > 10) {
        const real: string = loc.replace(/&amp;/g, '&');
        resp = await Http.getText(real, UA_IOS, ref, cookie);
        if (!resp.ok) {
          return null;
        }
        body = resp.body;
      }
    }
    const note: XhsNoteData | null = Parser.xhsNote(body);
    if (note === null) {
      return null;
    }

    const item = new MediaItem();
    item.platform = 'xhs';
    item.platformName = '图文';
    item.referer = ref;

    let t: string = note.title !== undefined && note.title !== null ? note.title : '';
    if (t.length === 0) {
      t = note.desc !== undefined && note.desc !== null ? note.desc : '';
    }
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    // 作者字段三种写法都要兜住，否则笔记详情会取成空
    let author: string = '';
    if (note.user !== undefined && note.user !== null) {
      const u: XhsUser = note.user;
      if (u.nickname !== undefined && u.nickname !== null && u.nickname.length > 0) {
        author = u.nickname;
      } else if (u.nickName !== undefined && u.nickName !== null && u.nickName.length > 0) {
        author = u.nickName;
      } else if (u.nick_name !== undefined && u.nick_name !== null) {
        author = u.nick_name;
      }
    }
    item.author = author;

    const il: XhsImg[] = note.imageList !== undefined && note.imageList !== null ? note.imageList : [];
    const imgs: string[] = [];
    for (const g of il) {
      let u: string = '';
      // 优先 infoList 里的高清原图（WB_DFT），没有再退回默认地址
      if (g.infoList !== undefined && g.infoList !== null) {
        for (const inf of g.infoList) {
          if (inf.url !== undefined && inf.url !== null && inf.url.length > 10 &&
            (inf.imageScene === undefined || inf.imageScene === null || inf.imageScene === 'WB_DFT')) {
            u = inf.url;
            if (inf.imageScene === 'WB_DFT') {
              break;
            }
          }
        }
      }
      if (u.length <= 10) {
        u = g.urlDefault !== undefined && g.urlDefault !== null ? g.urlDefault :
          (g.url !== undefined && g.url !== null ? g.url : '');
      }
      if (u.length > 10) {
        imgs.push(u);
      }
    }
    if (imgs.length > 0) {
      item.cover = imgs[0];
    }

    // 优先取 originVideoKey 原始流：这是作者上传的原片，全无平台角标，且分辨率高于网页流
    let origin: string = '';
    let originDims: string = '';
    if (note.video !== undefined && note.video !== null && note.video.consumer !== undefined &&
      note.video.consumer !== null && note.video.consumer.originVideoKey !== undefined &&
      note.video.consumer.originVideoKey !== null) {
      const key: string = note.video.consumer.originVideoKey;
      if (key.length > 10) {
        origin = 'https://sns-video-hw.xhscdn.com/' + key;
      }
    }
    if (origin.length > 10) {
      const osize: number = await Http.probeSize(origin, UA_IOS, ref, cookie);
      if (osize > 0) {
        const mv = new MediaVariant();
        mv.url = origin;
        const dims: string = await Http.probeDims(origin, UA_IOS, ref, cookie);
        originDims = dims;
        mv.label = '原画 · 无水印 · ' +
          (dims.length > 0 ? dims + ' · ' : '') + (Math.round(osize / 1048576 * 10) / 10) + 'MB';
        item.variants.push(mv);
      }
    }

    // 网页流：media.stream 按编解码器分组，带平台角标；原片拿到后仍补列其它分辨率档位
    const media: XhsMedia | undefined = (note.video !== undefined && note.video !== null) ? note.video.media : undefined;
    if (media !== undefined && media !== null &&
      media.stream !== undefined && media.stream !== null) {
      const stream: Record<string, XhsStreamItem[]> = media.stream;
      const got: XhsStreamItem[] = [];
      const order: string[] = ['h264', 'h265', 'av1', 'h266'];
      for (const c of order) {
        const arr: XhsStreamItem[] = stream[c];
        if (arr !== undefined && arr !== null) {
          for (const x of arr) {
            const u: string = x.masterUrl !== undefined && x.masterUrl !== null ? x.masterUrl : '';
            if (u.length > 10) {
              got.push(x);
            }
          }
        }
      }
      got.sort((a: XhsStreamItem, b: XhsStreamItem): number => {
        const ha: number = a.height !== undefined && a.height !== null ? a.height : 0;
        const hb: number = b.height !== undefined && b.height !== null ? b.height : 0;
        if (hb !== ha) {
          return hb - ha;
        }
        const sa: number = a.size !== undefined && a.size !== null ? a.size : 0;
        const sb: number = b.size !== undefined && b.size !== null ? b.size : 0;
        return sb - sa;
      });
      const seen: Set<string> = new Set<string>();
      for (const x of got) {
        const w: number = x.width !== undefined && x.width !== null ? x.width : 0;
        const h: number = x.height !== undefined && x.height !== null ? x.height : 0;
        const sz: number = x.size !== undefined && x.size !== null ? x.size : 0;
        const key: string = w + 'x' + h;
        if (seen.has(key) || item.variants.length >= 6) {
          continue;
        }
        if (originDims.length > 0 && key === originDims) {
          continue;
        }
        if (x.masterUrl === origin || x.masterUrl === item.videoUrl) {
          continue;
        }
        seen.add(key);
        const mv = new MediaVariant();
        mv.url = x.masterUrl as string;
        mv.label = Parser.gearLabel(w > 0 && h > 0 ? Math.min(w, h) : h, w, h, sz) + ' · 带角标';
        item.variants.push(mv);
      }
    }
    if (item.variants.length > 0) {
      item.videoUrl = item.variants[0].url;
      item.noWatermark = true;
      // 视频笔记别再标成“图文”
      item.platformName = '小红书';
    }
    if (item.variants.length === 0 && imgs.length > 0) {
      item.images = imgs.length > 12 ? imgs.slice(0, 12) : imgs;
    }
    return item;
  }

  /** 按高度给档位起名，附像素尺寸与体积 */
  private static gearLabel(short: number, w: number, h: number, size: number): string {
    let name: string = '';
    if (short >= 2160) {
      name = '4K 2160P';
    } else if (short >= 1440) {
      name = '2K 1440P';
    } else if (short >= 1080) {
      name = '1080P';
    } else if (short >= 720) {
      name = '720P';
    } else if (short >= 540) {
      name = '540P';
    } else if (short >= 360) {
      name = '360P';
    } else {
      name = short > 0 ? (short + 'P') : '原画';
    }
    let out: string = name;
    if (w > 0 && h > 0) {
      out = out + ' · ' + w + '×' + h;
    }
    if (size > 0) {
      out = out + ' · ' + (Math.round(size / 1048576 * 10) / 10) + 'MB';
    }
    return out;
  }

  /** 从笔记页 HTML 里读 __INITIAL_STATE__，兼容新旧两种挂载位置 */
  private static xhsNote(body: string): XhsNoteData | null {
    const mark: string = 'window.__INITIAL_STATE__=';
    const i: number = body.indexOf(mark);
    if (i < 0) {
      return null;
    }
    const start: number = i + mark.length;
    let end: number = body.indexOf('</script>', start);
    if (end < 0) {
      end = body.length;
    }
    let txt: string = body.substring(start, end).trim();
    if (txt.endsWith(';')) {
      txt = txt.substring(0, txt.length - 1);
    }
    // SSR 里 JS 侧会把不存在的值写成 undefined，标准 JSON 解析器不认
    txt = txt.replace(/undefined/g, 'null');
    let st: XhsState = {};
    try {
      st = JSON.parse(txt) as XhsState;
    } catch (e) {
      return null;
    }
    const root: XhsRoot | undefined = st.noteData;
    if (root !== undefined && root !== null && root.data !== undefined && root.data !== null &&
      root.data.noteData !== undefined && root.data.noteData !== null) {
      return root.data.noteData;
    }
    const om: Record<string, XhsOldItem> | undefined = st.note;
    if (om !== undefined && om !== null) {
      const keys: string[] = Object.keys(om);
      for (const k of keys) {
        const e: XhsOldItem = om[k];
        if (e !== undefined && e !== null && e.note !== undefined && e.note !== null) {
          return e.note;
        }
      }
    }
    return null;
  }

  /* ---------------- 快手 ---------------- */

  private static async parseKuaishou(url: string, cookie: string): Promise<MediaItem | null> {
    const resp: HttpResp = await Http.getText(url, UA_ANDROID, 'https://www.kuaishou.com/', cookie);
    if (!resp.ok) {
      return null;
    }
    const body: string = TextKit.unescape(resp.body);

    const item = new MediaItem();
    item.platform = 'kuaishou';
    item.platformName = '短视频';
    item.referer = 'https://www.kuaishou.com/';

    item.title = TextKit.grab(body, '"caption":"([^"]{1,200})');
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>').replace(' - 快手', '');
    }
    item.author = TextKit.grab(body, '"userName":"([^"]{1,40})');
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '"name":"([^"]{1,40})');
    }
    item.cover = TextKit.grab(body, '"coverUrl":"([^"]+)"');

    // 图集作品：atlas.list 里的图片，去重最多 12 张
    const atlasAt: number = body.indexOf('"atlas":{');
    if (atlasAt >= 0) {
      const obj: string = Parser.jsonObjectAt(body, body.indexOf('{', atlasAt));
      if (obj.length > 2) {
        const urls: string[] = TextKit.grabAll(obj, '"url":"([^"]+)"');
        const seenA: Set<string> = new Set<string>();
        for (let i = 0; i < urls.length && item.images.length < 12; i++) {
          const u: string = urls[i];
          if (u.length > 10 && !seenA.has(u) && (u.indexOf('.jpg') >= 0 || u.indexOf('.jpeg') >= 0
            || u.indexOf('.png') >= 0 || u.indexOf('.webp') >= 0)) {
            seenA.add(u);
            item.images.push(u);
          }
        }
        if (item.images.length > 0 && item.cover.length === 0) {
          item.cover = item.images[0];
        }
      }
    }

    const cands: string[] = [];
    const srcNoMark: string = TextKit.grab(body, '"srcNoMark":"([^"]+)"');
    if (srcNoMark.length > 0) {
      cands.push(srcNoMark);
    }
    const mainMv: string = TextKit.grab(body, '"mainMvUrls":\\[\\{"url":"([^"]+)"');
    if (mainMv.length > 0) {
      cands.push(mainMv);
    }
    const photoUrl: string = TextKit.grab(body, '"photoUrl":"([^"]+)"');
    if (photoUrl.length > 0) {
      cands.push(photoUrl);
    }
    const mp4s: string[] = TextKit.grabAll(body, '(https?://[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
    for (let i = 0; i < mp4s.length; i++) {
      cands.push(mp4s[i]);
    }

    if (cands.length > 0) {
      item.videoUrl = cands[0];
      item.noWatermark = cands[0].indexOf('watermark') < 0;
      const seenMv: Set<string> = new Set<string>();
      // mainMvUrls 里带清晰度/码率元数据，逐条解析并全部列出；再补 srcNoMark/photoUrl 等其它直链
      const mainAt: number = body.indexOf('"mainMvUrls":[');
      if (mainAt >= 0) {
        const brAt: number = body.indexOf('[', mainAt);
        if (brAt >= 0) {
          const arr: string = Parser.jsonArrayAt(body, brAt);
          let oj: number = 0;
          while (true) {
            const ob: number = arr.indexOf('{', oj);
            if (ob < 0) {
              break;
            }
            const obj: string = Parser.jsonObjectAt(arr, ob);
            if (obj.length < 3) {
              break;
            }
            oj = ob + obj.length;
            const u: string = TextKit.grab(obj, '"url":\s*"([^"]+)"');
            if (u.length <= 10 || seenMv.has(u)) {
              continue;
            }
            seenMv.add(u);
            const wv: number = Number.parseInt(TextKit.grab(obj, '"width":\s*(\d+)'));
            const hv: number = Number.parseInt(TextKit.grab(obj, '"height":\s*(\d+)'));
            const br: number = Number.parseInt(TextKit.grab(obj, '"bitrate":\s*(\d+)'));
            const w: number = Number.isNaN(wv) ? 0 : wv;
            const h: number = Number.isNaN(hv) ? 0 : hv;
            const short: number = w > 0 && h > 0 ? (w < h ? w : h) : h;
            const v = new MediaVariant();
            if (short > 0) {
              v.label = Parser.gearLabel(short, w, h, 0) + (br > 0 ? (' · ' + (Math.round(br / 1024 / 10) / 100) + 'Mbps') : '');
            } else {
              v.label = item.variants.length === 0 ? '原画 · 无水印' : ('线路' + (item.variants.length + 1));
            }
            v.url = u;
            item.variants.push(v);
            if (item.variants.length === 1) {
              item.videoUrl = u;
              item.noWatermark = u.indexOf('watermark') < 0;
            }
          }
        }
      }
      const extraCands: string[] = [srcNoMark, mainMv, photoUrl];
      for (let ci = 0; ci < extraCands.length; ci++) {
        const eu: string = extraCands[ci];
        if (eu.length <= 10 || seenMv.has(eu)) {
          continue;
        }
        seenMv.add(eu);
        const ev = new MediaVariant();
        ev.label = '备用 · 无水印';
        ev.url = eu;
        item.variants.push(ev);
      }
      if (item.variants.length === 0) {
        const v = new MediaVariant();
        v.label = '视频 · 无水印';
        v.url = cands[0];
        item.variants.push(v);
      }
    }
    if (item.variants.length === 0 && item.images.length > 0) {
      item.platformName = '图文';
    }
    return item;
  }

  /* ---------------- B站 ---------------- */

  private static async parseBilibili(url: string, cookie: string): Promise<MediaItem | null> {
    const epId: string = TextKit.grab(url, '/bangumi/play/ep(\\d+)');
    const ssId: string = TextKit.grab(url, '/bangumi/play/ss(\\d+)');
    if (epId.length > 0 || ssId.length > 0) {
      return await Parser.parseBiliBangumi(url, epId, ssId, cookie);
    }
    let bvid: string = TextKit.grab(url, '(BV[0-9A-Za-z]{10})');
    let aid: string = TextKit.grab(url.toLowerCase(), '/video/av(\\d+)');
    if (bvid.length === 0 && aid.length === 0) {
      // b23.tv 短链：先抓页面拿到 BV 号
      const r: HttpResp = await Http.getText(url, UA_PC, 'https://www.bilibili.com/', cookie);
      const b: string = TextKit.unescape(r.body);
      const bv: string = TextKit.grab(b, '(BV[0-9A-Za-z]{10})');
      if (bv.length > 0) {
        return Parser.parseBilibili('https://www.bilibili.com/video/' + bv, cookie);
      }
      const shopEp: string = TextKit.grab(b, '/bangumi/play/ep(\\d+)');
      const shopSs: string = TextKit.grab(b, '/bangumi/play/ss(\\d+)');
      if (shopEp.length > 0 || shopSs.length > 0) {
        return await Parser.parseBiliBangumi(url, shopEp, shopSs, cookie);
      }
      return null;
    }

    let idq: string = bvid.length > 0 ? ('bvid=' + bvid) : ('aid=' + aid);
    const viewUrl: string = 'https://api.bilibili.com/x/web-interface/view?' + idq;
    const view: HttpResp = await Http.getText(viewUrl, UA_PC, 'https://www.bilibili.com/', cookie);
    if (!view.ok) {
      return null;
    }
    const jb: string = TextKit.unescape(view.body);
    const jbv: string = TextKit.grab(jb, '"bvid":"(BV[0-9A-Za-z]{10})"');
    if (jbv.length > 0) {
      bvid = jbv;
      idq = 'bvid=' + bvid;
    }

    const item = new MediaItem();
    item.platform = 'bilibili';
    item.platformName = '中长视频';
    item.referer = 'https://www.bilibili.com/';
    item.title = TextKit.grab(jb, '"title":"([^"]{1,200})');
    item.author = TextKit.grab(jb, '"name":"([^"]{1,40})');
    item.cover = TextKit.grab(jb, '"pic":"([^"]+)"');
    const dur: string = TextKit.grab(jb, '"duration":(\\d{1,6})');
    if (dur.length > 0) {
      item.durationSec = Number(dur);
    }
    let cid: string = TextKit.grab(jb, '"cid":(\\d+)');
    // 分P：按链接里的 ?p=N 选中对应分P 的 cid
    const psStr: string = TextKit.grab(url, '[?&]p=(\\d+)');
    const pIdx: number = psStr.length > 0 ? Math.max(1, Number(psStr)) : 1;
    const pgAt: number = jb.indexOf('"pages":[');
    if (pgAt >= 0) {
      const pgEnd: number = jb.indexOf(']', pgAt);
      if (pgEnd > pgAt) {
        const pgSeg: string = jb.substring(pgAt, pgEnd);
        const pCids: string[] = TextKit.grabAll(pgSeg, '"cid":(\\d+)');
        if (pCids.length > 0) {
          cid = pCids.length >= pIdx ? pCids[pIdx - 1] : pCids[0];
        }
      }
    }
    if (pIdx > 1) {
      item.title = item.title + ' P' + pIdx;
    }

    if (cid.length > 0) {
      const playUrl: string =
        'https://api.bilibili.com/x/player/playurl?' + idq + '&cid=' + cid +
        '&qn=112&fnval=1&fnver=0&fourk=1';
      const play: HttpResp = await Http.getText(playUrl, UA_PC, 'https://www.bilibili.com/video/' + bvid, cookie);
      if (play.ok) {
        const q112: number = Parser.biliQuality(play.body);
        const label: string = Parser.biliQName(q112);
        const szStr: string = TextKit.grab(play.body, '"durl":[^\\]]{0,2000}?"size":(\\d{6,})');
        const sz: number = szStr.length > 0 ? Number(szStr) : 0;
        let dlLabel: string = label;
        if (sz > 0) {
          dlLabel = dlLabel + ' · ' + (Math.round(sz / 1048576 * 10) / 10) + 'MB';
        }
        const base: string = TextKit.grab(play.body, '"baseUrl":"([^"]+)"');
        if (base.length > 0) {
          item.videoUrl = base;
          item.variants.push(Parser.mkVariant(dlLabel + ' · 单流含音轨', base));
        } else {
          const durl: string = TextKit.grab(play.body, '"durl":\\[[^\\]]{0,4000}?"url":"([^"]+)"');
          if (durl.length > 0) {
            item.videoUrl = durl;
            item.variants.push(Parser.mkVariant(dlLabel + ' · 单流含音轨', durl));
          } else {
            const mp4s: string[] = TextKit.grabAll(play.body, '(https?://[^"\\\\s]+?\\.mp4[^"\\\\s]*)');
            if (mp4s.length > 0) {
              item.videoUrl = mp4s[0];
              item.variants.push(Parser.mkVariant(dlLabel + ' · 单流含音轨', mp4s[0]));
            }
          }
        }
      }

      // 有 Cookie 时再探一次 DASH：只用来列出更高档（4K/HDR/60帧），这些是音画分离流
      if (cookie.length > 0) {
        const dashUrl: string =
          'https://api.bilibili.com/x/player/playurl?' + idq + '&cid=' + cid +
          '&qn=127&fnval=4048&fnver=0&fourk=1';
        const dr: HttpResp = await Http.getText(dashUrl, UA_PC, 'https://www.bilibili.com/video/' + bvid, cookie);
        if (dr.ok) {
          let pd: BiliPlayResp = {};
          try {
            pd = JSON.parse(dr.body) as BiliPlayResp;
          } catch (e) {
          }
          const vs: BiliDashItem[] = (pd.data !== undefined && pd.data !== null &&
            pd.data.dash !== undefined && pd.data.dash !== null &&
            pd.data.dash.video !== undefined && pd.data.dash.video !== null) ? pd.data.dash.video : [];
          const got: BiliDashItem[] = [];
          for (const v of vs) {
            const u: string = v.baseUrl !== undefined && v.baseUrl !== null ? v.baseUrl :
              (v.base_url !== undefined && v.base_url !== null ? v.base_url : '');
            if (u.length > 10) {
              got.push(v);
            }
          }
          got.sort((a: BiliDashItem, b: BiliDashItem): number => {
            const ha: number = a.height !== undefined && a.height !== null ? a.height : 0;
            const hb: number = b.height !== undefined && b.height !== null ? b.height : 0;
            if (hb !== ha) {
              return hb - ha;
            }
            const ba: number = a.bandwidth !== undefined && a.bandwidth !== null ? a.bandwidth : 0;
            const bb: number = b.bandwidth !== undefined && b.bandwidth !== null ? b.bandwidth : 0;
            return bb - ba;
          });
          const seen: Set<string> = new Set<string>();
          const curQ: number = Parser.biliQuality(play.body);
          for (const v of got) {
            const h: number = v.height !== undefined && v.height !== null ? v.height : 0;
            const w: number = v.width !== undefined && v.width !== null ? v.width : 0;
            const qid: number = v.id !== undefined && v.id !== null ? v.id : 0;
            const key: string = qid + '@' + w + 'x' + h;
            if (seen.has(key)) {
              continue;
            }
            seen.add(key);
            if (qid > 0 && qid <= curQ) {
              continue; // 已经能用单流覆盖的档位不重复列
            }
            const u: string = v.baseUrl !== undefined && v.baseUrl !== null ? v.baseUrl : (v.base_url as string);
            const mv = new MediaVariant();
            mv.url = u;
            const bw: number = v.bandwidth !== undefined && v.bandwidth !== null ? v.bandwidth : 0;
            let lb: string = Parser.biliQName(qid);
            if (w > 0 && h > 0) {
              lb = lb + ' · ' + w + '×' + h;
            }
            if (bw > 0) {
              lb = lb + ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
            }
            mv.label = lb + ' · DASH 音画分离';
            item.variants.push(mv);
          }
        }
      }
      if (item.videoUrl.length > 0) {
        item.noWatermark = true;
      }
    }
    return item;
  }

  /** B 站番剧/影视：ep/ss 链接走 PGC 接口取剧集信息与多档播放地址 */
  private static async parseBiliBangumi(url: string, epId: string, ssId: string,
                                        cookie: string): Promise<MediaItem | null> {
    const vq: string = epId.length > 0 ? ('ep_id=' + epId) : ('season_id=' + ssId);
    const vresp: HttpResp = await Http.getText('https://api.bilibili.com/pgc/view/web/season?' + vq,
      UA_PC, 'https://www.bilibili.com/', cookie);
    if (!vresp.ok) {
      return null;
    }
    const vb: string = TextKit.unescape(vresp.body);
    if (vb.indexOf('"code":0') < 0 && vb.indexOf('"code": 0') < 0) {
      return null;
    }
    let seg: string = vb;
    let bvid: string = '';
    let cid: string = '';
    let epForPlay: string = epId;
    if (epId.length > 0) {
      const em: RegExpExecArray | null = new RegExp('"cid":(\\d+)[\\s\\S]{0,300}?"ep_id":' + epId).exec(vb);
      if (em !== null && em.length > 1) {
        cid = em[1];
        const pos: number = em.index;
        const pre: string = vb.substring(Math.max(0, pos - 700), pos);
        bvid = TextKit.grab(pre, '"bvid":"(BV[0-9A-Za-z]{10})"');
      }
    }
    if (cid.length === 0) {
      cid = TextKit.grab(vb, '"cid":(\\d+)');
      bvid = TextKit.grab(vb, '"bvid":"(BV[0-9A-Za-z]{10})"');
    }
    if (epForPlay.length === 0) {
      epForPlay = TextKit.grab(vb, '"ep_id":(\\d+)');
    }
    if (cid.length === 0) {
      return null;
    }
    const seasonTitle: string = TextKit.grab(vb, '"season_title":"([^"]{1,120})"');
    let epTitle: string = '';
    if (epId.length > 0) {
      const em2: RegExpExecArray | null = new RegExp('"ep_id":' + epId + '[\\s\\S]{0,500}?"long_title":"([^"]{1,120})"').exec(vb);
      if (em2 !== null && em2.length > 1) {
        epTitle = em2[1];
      }
    }
    if (epTitle.length === 0) {
      epTitle = TextKit.grab(vb, '"long_title":"([^"]{1,120})"');
    }
    const item = new MediaItem();
    item.platform = 'bilibili';
    item.platformName = '中长视频';
    item.referer = 'https://www.bilibili.com/';
    item.title = seasonTitle.length > 0 ? (epTitle.length > 0 ? seasonTitle + ' · ' + epTitle : seasonTitle) : epTitle;
    item.cover = TextKit.grab(vb, '"cover":"([^"]+)"');
    const dur: string = TextKit.grab(vb, '"duration":(\\d{3,9})');
    if (dur.length > 0) {
      item.durationSec = Math.floor(Number(dur) / 1000);
    }
    const playUrl: string = 'https://api.bilibili.com/pgc/player/web/playurl?ep_id=' + epForPlay +
      '&cid=' + cid + '&qn=112&fnval=1&fnver=0&fourk=1';
    const play: HttpResp = await Http.getText(playUrl, UA_PC, url, cookie);
    if (!play.ok) {
      return null;
    }
    const q112: number = Parser.biliQuality(play.body);
    const label: string = Parser.biliQName(q112);
    const base: string = TextKit.grab(play.body, '"baseUrl":"([^"]+)"');
    if (base.length > 0) {
      item.videoUrl = base;
      item.variants.push(Parser.mkVariant(label + ' · 单流含音轨', base));
    } else {
      const durl: string = TextKit.grab(play.body, '"durl":\\[[^\\]]{0,4000}?"url":"([^"]+)"');
      if (durl.length > 0) {
        item.videoUrl = durl;
        item.variants.push(Parser.mkVariant(label + ' · 单流含音轨', durl));
      }
    }
    if (item.videoUrl.length > 0) {
      item.noWatermark = true;
    }
    return item;
  }

  /**
   * B 站合集/分P 单集解析：按 bvid+cid 调 playurl，优先 DASH 音画分离（取最高画质），兜底单流 durl。
   * WebView 解析时已把登录 Cookie 落到设置里，这里直接带上以拿到更高档位。
   */
  static async parseBiliEpisode(part: CollectionPart, cookie: string): Promise<MediaItem | null> {
    if (part.cid.length === 0 || (part.bvid.length === 0 && part.aid.length === 0)) {
      return null;
    }
    const ref: string = 'https://www.bilibili.com/video/' + part.bvid;
    const key: string = part.aid.length > 2 && part.aid !== '0' ? ('avid=' + part.aid) : ('bvid=' + part.bvid);
    const playUrl: string = 'https://api.bilibili.com/x/player/playurl?' + key + '&cid=' + part.cid +
      '&qn=112&fnval=4048&fnver=0&fourk=1';
    const resp: HttpResp = await Http.getText(playUrl, UA_PC, ref, cookie);
    if (!resp.ok) {
      return null;
    }
    let pj: BiliPlayResp = {};
    try {
      pj = JSON.parse(resp.body) as BiliPlayResp;
    } catch (e) {
      return null;
    }
    const code: number = pj.code !== undefined && pj.code !== null ? pj.code : -1;
    if (code !== 0) {
      return null;
    }
    const d: BiliPlayData = pj.data !== undefined && pj.data !== null ? pj.data : {};
    const dash: BiliDash = d.dash !== undefined && d.dash !== null ? d.dash : {};
    const vs: BiliDashItem[] = dash.video !== undefined && dash.video !== null ? dash.video : [];
    const as: BiliDashItem[] = dash.audio !== undefined && dash.audio !== null ? dash.audio : [];
    const durl: BiliDurlItem[] = d.durl !== undefined && d.durl !== null ? d.durl : [];

    const item = new MediaItem();
    item.platform = 'bilibili';
    item.platformName = '中长视频';
    item.referer = 'https://www.bilibili.com/';
    item.title = part.title.length > 0 ? part.title : part.bvid;
    item.cover = part.cover;
    item.durationSec = part.durationSec;
    item.noWatermark = true;

    const got: BiliDashItem[] = [];
    for (const v of vs) {
      const u: string = v.baseUrl !== undefined && v.baseUrl !== null ? v.baseUrl :
        (v.base_url !== undefined && v.base_url !== null ? v.base_url : '');
      if (u.length > 10) {
        got.push(v);
      }
    }
    got.sort((a: BiliDashItem, b: BiliDashItem): number => {
      const ha: number = a.height !== undefined && a.height !== null ? a.height : 0;
      const hb: number = b.height !== undefined && b.height !== null ? b.height : 0;
      if (hb !== ha) {
        return hb - ha;
      }
      const ba: number = a.bandwidth !== undefined && a.bandwidth !== null ? a.bandwidth : 0;
      const bb: number = b.bandwidth !== undefined && b.bandwidth !== null ? b.bandwidth : 0;
      return bb - ba;
    });
    const seen: Set<string> = new Set<string>();
    for (const v of got) {
      const w: number = v.width !== undefined && v.width !== null ? v.width : 0;
      const h: number = v.height !== undefined && v.height !== null ? v.height : 0;
      const bw: number = v.bandwidth !== undefined && v.bandwidth !== null ? v.bandwidth : 0;
      const qid: number = v.id !== undefined && v.id !== null ? v.id : 0;
      const u: string = v.baseUrl !== undefined && v.baseUrl !== null ? v.baseUrl : (v.base_url as string);
      const k: string = qid + '@' + w + 'x' + h;
      if (seen.has(k)) {
        continue;
      }
      seen.add(k);
      const mv = new MediaVariant();
      mv.url = u;
      let lb: string = Parser.biliQName(qid);
      if (w > 0 && h > 0) {
        lb = lb + ' · ' + w + '×' + h;
      }
      if (bw > 0) {
        lb = lb + ' · ' + (Math.round(bw / 1048576 * 10) / 10) + 'Mbps';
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
      const u: string = a.baseUrl !== undefined && a.baseUrl !== null ? a.baseUrl :
        (a.base_url !== undefined && a.base_url !== null ? a.base_url : '');
      const bw: number = a.bandwidth !== undefined && a.bandwidth !== null ? a.bandwidth : 0;
      if (u.length > 10 && bw > bestBw) {
        bestBw = bw;
        bestAudio = u;
      }
    }
    if (bestAudio.length > 10) {
      item.audioUrl = bestAudio;
    }
    if (item.variants.length === 0 && durl.length > 0) {
      const du: string = durl[0].url !== undefined && durl[0].url !== null ? durl[0].url :
        (durl[0].u !== undefined && durl[0].u !== null ? durl[0].u : '');
      if (du.length > 10) {
        const mv2 = new MediaVariant();
        mv2.url = du;
        const sz: number = durl[0].size !== undefined && durl[0].size !== null ? durl[0].size : 0;
        mv2.label = '单流含音轨' + (sz > 0 ? (' · ' + (Math.round(sz / 1048576 * 10) / 10) + 'MB') : '');
        item.variants.push(mv2);
        item.videoUrl = du;
      }
    }
    if (item.variants.length === 0) {
      return null;
    }
    return item;
  }

  /** CSDN 学院合集单集解析 */
  static async parseCsdnEpisode(part: CollectionPart, cookie: string): Promise<MediaItem | null> {
    return CsdnParser.parseLesson(part, cookie);
  }

  /* ---------------- 通用网页解析（微博 / 西瓜 / 其它） ---------------- */


  private static biliQuality(body: string): number {
    const q: string = TextKit.grab(body, '"quality":(\\d{2,3})');
    return q.length > 0 ? Number(q) : 0;
  }

  private static biliQName(q: number): string {
    if (q >= 127) {
      return '8K';
    }
    if (q === 126) {
      return '杜比视界';
    }
    if (q === 125) {
      return 'HDR';
    }
    if (q === 120) {
      return '4K';
    }
    if (q === 116) {
      return '1080P60';
    }
    if (q === 112) {
      return '1080P+';
    }
    if (q === 80) {
      return '1080P';
    }
    if (q === 74) {
      return '720P60';
    }
    if (q === 64) {
      return '720P';
    }
    if (q === 32) {
      return '480P';
    }
    if (q === 16) {
      return '360P';
    }
    return q > 0 ? ('Q' + q) : '未知档';
  }

  /**
   * 解析 HLS 主清单的多档清晰度：按短边去重降序，最多 6 档；
   * 最高档沿用 master URL，其余档追加 #ykh=短边 供下载器选流。
   */
  private static async addHlsVariants(masterUrl: string, referer: string, cookie: string,
                                      item: MediaItem): Promise<boolean> {
    try {
      const mr: HttpResp = await Http.getText(masterUrl, UA_PC, referer, cookie);
      if (!mr.ok || mr.body.length === 0) {
        return false;
      }
      const hlsHeights: number[] = [];
      const mlines: string[] = mr.body.split('\n');
      let pendingLine: string = '';
      for (let li = 0; li < mlines.length; li++) {
        const ln: string = mlines[li].trim();
        if (ln.indexOf('#EXT-X-STREAM-INF') === 0) {
          pendingLine = ln;
        } else if (ln.length > 0 && ln.indexOf('#') !== 0 && pendingLine.length > 0) {
          const tagLine: string = pendingLine;
          pendingLine = '';
          const resM = new RegExp('RESOLUTION=(\\d+)x(\\d+)').exec(tagLine);
          if (resM !== null) {
            const rw: number = Number.parseInt(resM[1]);
            const rh: number = Number.parseInt(resM[2]);
            const sh: number = rw < rh ? rw : rh;
            if (sh > 0 && hlsHeights.indexOf(sh) < 0) {
              hlsHeights.push(sh);
            }
          }
        }
      }
      if (hlsHeights.length < 2) {
        return false;
      }
      for (let hi = 0; hi < hlsHeights.length; hi++) {
        for (let hj = hi + 1; hj < hlsHeights.length; hj++) {
          if (hlsHeights[hj] > hlsHeights[hi]) {
            const th: number = hlsHeights[hi];
            hlsHeights[hi] = hlsHeights[hj];
            hlsHeights[hj] = th;
          }
        }
      }
      const maxHls: number = hlsHeights.length;
      for (let hv = 0; hv < maxHls; hv++) {
        const vu: string = hv === 0 ? masterUrl : (masterUrl + '#ykh=' + hlsHeights[hv]);
        item.variants.push(Parser.mkVariant(Parser.hlsLabel(hlsHeights[hv]), vu));
      }
      item.videoUrl = masterUrl;
      return item.variants.length > 0;
    } catch (e) {
      return false;
    }
  }

  private static pageLooksPlayable(body: string): boolean {
    return body.indexOf('.mp4') >= 0 || body.indexOf('.m3u8') >= 0 || body.indexOf('playAddr') >= 0
      || body.indexOf('playable_url') >= 0 || body.indexOf('video_url') >= 0
      || body.indexOf('contentUrl') >= 0 || body.indexOf('playUrl') >= 0 || body.indexOf('og:video') >= 0;
  }

  /** 过滤并追加通用页面图片候选 */
  private static addPageImage(out: string[], raw: string): void {
    let u: string = raw.trim();
    if (u.length < 8 || out.length >= 12) {
      return;
    }
    if (u.indexOf('//') === 0) {
      u = 'https:' + u;
    }
    if (u.indexOf('http') !== 0) {
      return;
    }
    const low: string = u.toLowerCase();
    if (low.indexOf('.ico') >= 0 || low.indexOf('avatar') >= 0 || low.indexOf('/logo') >= 0
      || low.indexOf('favicon') >= 0) {
      return;
    }
    if (out.indexOf(u) < 0) {
      out.push(u);
    }
  }

  /** 通用图文回退：从 og:image / JSON-LD / 页面 images 数组手机正文配图 */
  private static collectPageImages(body: string): string[] {
    const out: string[] = [];
    const metas: string[] = [
      '<meta[^>]+property=["\']og:image(?::secure_url|:url)?["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image(?::secure_url|:url)?["\']',
      '<meta[^>]+name=["\']twitter:image(?::src)?["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+name=["\']twitter:image(?::src)?["\']',
      '<meta[^>]+itemprop=["\']image["\'][^>]+content=["\']([^"\']+)["\']',
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+itemprop=["\']image["\']'
    ];
    for (let i = 0; i < metas.length; i++) {
      const u: string = TextKit.grab(body, metas[i]);
      Parser.addPageImage(out, u);
    }
    // JSON-LD VideoObject / Article image（字符串或数组）
    let jimg: string = TextKit.grab(body, '"image"\\s*:\\s*"([^"]+)"');
    Parser.addPageImage(out, jimg);
    const jarr: string = TextKit.grab(body, '"image"\\s*:\\s*\\[([^\\]]{1,3000})\\]');
    if (jarr.length > 0) {
      const urls: string[] = TextKit.grabAll(jarr, '"([^"]+)"');
      for (let i = 0; i < urls.length && out.length < 12; i++) {
        let u: string = urls[i];
        if (u.indexOf('http') === 0 || u.indexOf('//') === 0) {
          Parser.addPageImage(out, u);
        }
      }
    }
    const arrKeys: string[] = ['images', 'imageList', 'largeImageList', 'pics'];
    for (let ki = 0; ki < arrKeys.length && out.length < 12; ki++) {
      const arr: string = Parser.jsonArrayBody(body, arrKeys[ki]);
      if (arr.length === 0) {
        continue;
      }
      const urls: string[] = TextKit.grabAll(arr, '"url"\\s*:\\s*"([^"]+)"');
      for (let i = 0; i < urls.length && out.length < 12; i++) {
        Parser.addPageImage(out, urls[i]);
      }
      if (urls.length === 0) {
        const plain: string[] = TextKit.grabAll(arr, '"([^"]+)"');
        for (let i = 0; i < plain.length && out.length < 12; i++) {
          if (plain[i].indexOf('http') === 0) {
            Parser.addPageImage(out, plain[i]);
          }
        }
      }
    }
    return out;
  }

  /** Base64（含 URL-safe）解码为文本，失败返回空串 */
  private static decodeB64Text(raw: string): string {
    try {
      let t: string = raw.replace(/-/g, '+').replace(/_/g, '/');
      while (t.length % 4 !== 0) {
        t = t + '=';
      }
      const helper: util.Base64Helper = new util.Base64Helper();
      const bytes: Uint8Array = helper.decodeSync(t);
      const dec: util.TextDecoder = util.TextDecoder.create('utf-8');
      return dec.decodeToString(bytes);
    } catch (e) {
      return '';
    }
  }

  /** 截取 JSON 数组中 key 对应的顶层数组内容（按括号配对，避免截断嵌套 urlList） */
  private static jsonArrayBody(body: string, key: string): string {
    const marker: string = '"' + key + '":[';
    const st: number = body.indexOf(marker);
    if (st < 0) {
      return '';
    }
    const begin: number = st + marker.length;
    let depth: number = 1;
    let inStr: boolean = false;
    let esc: boolean = false;
    for (let i = begin; i < body.length; i++) {
      const ch: string = body.charAt(i);
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (ch === '\\') {
          esc = true;
        } else if (ch === '"') {
          inStr = false;
        }
      } else if (ch === '"') {
        inStr = true;
      } else if (ch === '[' || ch === '{') {
        depth++;
      } else if (ch === ']' || ch === '}') {
        depth--;
        if (depth === 0) {
          return body.substring(begin, i);
        }
      }
    }
    return '';
  }

  /** 今日头条微头条：/w/ 帖子多为图文，页面内嵌 largeImageList（含签名原图 URL） */
  private static async parseToutiao(url: string, cookie: string): Promise<MediaItem | null> {
    let resp: HttpResp = await Http.getText(url, UA_IOS, url, cookie);
    if (!resp.ok || resp.body.length < 200) {
      resp = await Http.getText(url, UA_PC, url, cookie);
    }
    if (!resp.ok || resp.body.length < 200) {
      return null;
    }
    let raw: string = resp.body;
    try {
      // 页面可能混有裸 %（如 100%），先转义非法百分号再做整体解码
      raw = decodeURIComponent(raw.replace(/%(?![0-9A-Fa-f]{2})/g, '%25'));
    } catch (e) {
      // 仍无法解码时保留原文，后续按未编码字段提取
    }
    const body: string = TextKit.unescape(raw);
    const item = new MediaItem();
    item.platform = 'toutiao';
    item.platformName = Parser.platformName('toutiao');
    item.referer = url;
    item.noWatermark = true;

    let title: string = TextKit.grab(body,
      '<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']+)["\']');
    if (title.length === 0) {
      title = TextKit.grab(body, '<title>([^<]{1,200})</title>');
    }
    item.title = TextKit.cleanTitle(title);
    if (item.title.length === 0) {
      item.title = '今日头条图文';
    }

    let author: string = TextKit.grab(body,
      '"user"\\s*:\\s*\\{\\s*"info"\\s*:\\s*\\{[^}]{0,600}?"name"\\s*:\\s*"([^"]{1,40})"');
    if (author.length === 0) {
      const ogDesc: string = TextKit.grab(body,
        '<meta[^>]+property=["\']og:description["\'][^>]+content=["\']([^"\']{1,80})["\']');
      const cut: number = ogDesc.indexOf('发布了一条');
      if (cut > 0 && cut <= 24) {
        author = ogDesc.substring(0, cut);
      }
    }
    item.author = author;

    // 头条视频页：main_url / backup_url_1 可能是 Base64 编码的 MP4 地址
    const vkeys: string[] = ['main_url', 'backup_url_1', 'video_url', 'play_url'];
    for (let vi = 0; vi < vkeys.length && item.videoUrl.length === 0; vi++) {
      const vraw: string = TextKit.grab(body, '"' + vkeys[vi] + '"\\s*:\\s*"([^"]{8,})"');
      if (vraw.length === 0) {
        continue;
      }
      let vu: string = vraw;
      if (vu.indexOf('http') !== 0) {
        vu = Parser.decodeB64Text(vraw);
      }
      if (vu.indexOf('http') === 0 && (vu.indexOf('.mp4') >= 0 || vu.indexOf('.m3u8') >= 0
        || vu.indexOf('video') >= 0)) {
        item.videoUrl = vu;
        item.variants.push(Parser.mkVariant('视频直链', vu));
      }
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"poster_url"\\s*:\\s*"([^"]+)"');
    }

    let arr: string = Parser.jsonArrayBody(body, 'largeImageList');
    if (arr.length === 0) {
      arr = Parser.jsonArrayBody(body, 'imageList');
    }
    if (arr.length > 0) {
      const urls: string[] = TextKit.grabAll(arr, '"url"\\s*:\\s*"([^"]+toutiaoimg\\.com[^"]+)"');
      for (let i = 0; i < urls.length && item.images.length < 12; i++) {
        let u: string = urls[i];
        if (u.indexOf('//') === 0) {
          u = 'https:' + u;
        }
        if (u.indexOf('http') === 0 && item.images.indexOf(u) < 0) {
          item.images.push(u);
        }
      }
    }
    if (item.images.length === 0) {
      let ogi: string = TextKit.grab(body,
        '<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']');
      if (ogi.length === 0) {
        ogi = TextKit.grab(body,
          '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']');
      }
      if (ogi.length > 0) {
        if (ogi.indexOf('//') === 0) {
          ogi = 'https:' + ogi;
        }
        // 过滤头像类图片，优先正文配图
        if (ogi.indexOf('user-avatar') < 0 && ogi.indexOf('toutiaoimg.com') >= 0) {
          item.images.push(ogi);
        }
      }
    }
    if (item.images.length > 0) {
      item.cover = item.images[0];
    }
    if (item.author.length === 0) {
      item.author = Parser.authorFromTitle(item.title);
    }
    if (item.videoUrl.length > 0) {
      return item;
    }
    // 视频页的 og:image 只是封面，不能降级成图文返回，交给浏览器通道抓播放地址
    if (url.indexOf('/video/') >= 0 && item.videoUrl.length === 0) {
      return null;
    }
    if (item.images.length === 0) {
      // 其他类型交给通用解析兜底
      return null;
    }
    return item;
  }

  private static async parseByPage(url: string, platform: string, cookie: string): Promise<MediaItem | null> {
    let resp: HttpResp = await Http.getText(url, UA_PC, url, cookie);
    const pcHasMedia: boolean = resp.ok && Parser.pageLooksPlayable(resp.body);
    if (!resp.ok || resp.body.length < 200 || !pcHasMedia) {
      // PC 页面是空壳 SPA 或不含播放字段时，移动端 SSR 页面往往能直接带出直链
      const mr: HttpResp = await Http.getText(url, UA_IOS, url, cookie);
      if (mr.ok && (mr.body.length > resp.body.length || (!pcHasMedia && Parser.pageLooksPlayable(mr.body)))) {
        resp = mr;
      }
    }
    if (!resp.ok) {
      return null;
    }
    const body: string = TextKit.unescape(resp.body);
    const item = new MediaItem();
    item.platform = platform;
    item.platformName = Parser.platformName(platform);
    item.referer = url;
    item.title = TextKit.grab(body, '<title>([^<]{1,120})</title>');
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '"title":"([^"]{1,120})');
    }
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '<meta[^>]+property=["\']og:title["\'][^>]+content=["\']([^"\']{1,120})["\']');
    }
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']{1,120})["\'][^>]+property=["\']og:title["\']');
    }
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '<meta[^>]+name=["\']twitter:title["\'][^>]+content=["\']([^"\']{1,120})["\']');
    }
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']{1,120})["\'][^>]+name=["\']twitter:title["\']');
    }
    if (item.title.length === 0) {
      item.title = TextKit.grab(body, '"@type"\\s*:\\s*"VideoObject"[\\s\\S]{0,3000}?"name"\\s*:\\s*"([^"]{1,120})');
    }
    if (platform === 'acfun') {
      const acDesc: string = TextKit.grab(body,
        '<meta[^>]+name=["\']description["\'][^>]+content=["\']([^"\']{1,200})["\']');
      if (acDesc.length > 0) {
        const acComma: number = acDesc.indexOf(',');
        item.title = acComma > 0 ? acDesc.substring(0, acComma) : acDesc;
      }
    }
    item.author = TextKit.grab(body, '"nickname":"([^"]{1,40})');
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '"author"\\s*:\\s*"([^"]{1,40})"');
    }
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '"author_name"\\s*:\\s*"([^"]{1,40})"');
    }
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '<meta[^>]+name=["\']author["\'][^>]+content=["\']([^"\']{1,40})["\']');
    }
    if (item.author.length === 0) {
      item.author = TextKit.grab(body, '"author"\\s*:\\s*\\{[\\s\\S]{0,300}?"name"\\s*:\\s*"([^"]{1,40})"');
    }
    if (item.author.length === 0 && platform === 'acfun') {
      item.author = TextKit.grab(body, '"user"\\s*:\\s*\\{[\\s\\S]{0,4000}?"name"\\s*:\\s*"([^"]{1,40})"');
    }
    item.cover = TextKit.grab(body, '"cover":"([^"]+)"');
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"thumbnailUrl"\\s*:\\s*"([^"]+)"');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"thumbnailUrl"\\s*:\\s*\\["([^"]+)"');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"thumbnail_url"\\s*:\\s*"([^"]+)"');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:image["\']');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '<meta[^>]+property=["\']og:image:secure_url["\'][^>]+content=["\']([^"\']+)["\']');
    }
    if (item.cover.length === 0) {
      item.cover = TextKit.grab(body, '"poster"\\s*:\\s*"([^"]+)"');
    }
    if (item.cover.indexOf('//') === 0) {
      item.cover = 'https:' + item.cover;
    }

    const mp4s: string[] = TextKit.grabAll(body, '((?:https?:)?//[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
    const mp4Cands: string[] = [];
    const mp4Scores: number[] = [];
    for (let i = 0; i < mp4s.length; i++) {
      let c: string = mp4s[i];
      if (c.indexOf('//') === 0) {
        c = 'https:' + c;
      }
      const clean: string = c.replace('playwm', 'play');
      if (mp4Cands.indexOf(clean) >= 0) {
        continue;
      }
      mp4Cands.push(clean);
      mp4Scores.push(Parser.qualityScore(clean));
    }
    for (let i = 0; i < mp4Cands.length; i++) {
      for (let j = i + 1; j < mp4Cands.length; j++) {
        if (mp4Scores[j] > mp4Scores[i]) {
          const tc: string = mp4Cands[i];
          mp4Cands[i] = mp4Cands[j];
          mp4Cands[j] = tc;
          const ts: number = mp4Scores[i];
          mp4Scores[i] = mp4Scores[j];
          mp4Scores[j] = ts;
        }
      }
    }
    // og:video 是页面声明的权威播放地址，优先于页面里可能混入的广告/预览 MP4
    let ogv: string = TextKit.grab(body, '<meta[^>]+property=["\']og:video(?::url|:secure_url)?["\'][^>]+content=["\']([^"\']+)["\']');
    if (ogv.length === 0) {
      ogv = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+property=["\']og:video(?::url|:secure_url)?["\']');
    }
    if (ogv.length === 0) {
      ogv = TextKit.grab(body, '<meta[^>]+property=["\']twitter:player:stream["\'][^>]+content=["\']([^"\']+)["\']');
    }
    if (ogv.length === 0) {
      ogv = TextKit.grab(body, '<meta[^>]+name=["\']twitter:player:stream["\'][^>]+content=["\']([^"\']+)["\']');
    }
    if (ogv.length === 0) {
      ogv = TextKit.grab(body, '<meta[^>]+content=["\']([^"\']+)["\'][^>]+name=["\']twitter:player:stream["\']');
    }
    if (ogv.indexOf('//') === 0) {
      ogv = 'https:' + ogv;
    }
    const ogvOk: boolean = ogv.indexOf('http') === 0
      && (ogv.indexOf('.mp4') >= 0 || ogv.indexOf('.m3u8') >= 0 || ogv.indexOf('video') >= 0);
    let best: string = ogvOk ? ogv : '';
    if (best.length === 0 && mp4Cands.length > 0) {
      best = mp4Cands[0];
    }
    if (best.length === 0) {
      let cu: string = TextKit.grab(body, '"contentUrl"\\s*:\\s*"([^"]+)"');
      if (cu.length === 0) {
        cu = TextKit.grab(body, '"video_url"\\s*:\\s*"([^"]+)"');
      }
      if (cu.indexOf('//') === 0) {
        cu = 'https:' + cu;
      }
      if (cu.length > 8 && cu.indexOf('http') === 0) {
        best = cu;
      }
    }
    if (best.length === 0) {
      // TikTok / Facebook / AcFun 等页面内嵌播放字段，按高画质优先
      const playKeys: string[] = ['playAddr', 'downloadAddr', 'playable_url_quality_hd', 'playable_url',
        'browser_native_hd_url', 'browser_native_sd_url', 'hd_src', 'sd_src', 'playUrl', 'play_url', 'videoUrl',
        'playbackUrl', 'hlsUrl', 'hls_url', 'masterUrl', 'master_url', 'mp4Url', 'mp4_url',
        'videoUrlHd', 'videoUrlSd', 'video_url_hd', 'video_url_sd', 'playUrlHd', 'playUrlSd', 'video_addr'];
      for (let ki = 0; ki < playKeys.length && best.length === 0; ki++) {
        let pv: string = TextKit.grab(body, '"' + playKeys[ki] + '"\\s*:\\s*"([^"]+)"');
        if (pv.indexOf('//') === 0) {
          pv = 'https:' + pv;
        }
        if (pv.length > 8 && pv.indexOf('http') === 0) {
          best = pv;
        }
      }
    }
    if (best.length === 0) {
      // 最后兜底：HTML5 video/source 标签的 src（不要求以 .mp4 结尾）
      let tagv: string = TextKit.grab(body, '<video[^>]+src=["\'](https?://[^"\']+)["\']');
      if (tagv.length === 0) {
        tagv = TextKit.grab(body, '<source[^>]+src=["\'](https?://[^"\']+)["\']');
      }
      if (tagv.indexOf('//') === 0) {
        tagv = 'https:' + tagv;
      }
      if (tagv.indexOf('http') === 0 && tagv.indexOf('blob:') < 0) {
        best = tagv;
      }
    }
    if (best.length > 0 && body.indexOf('.m3u8') >= 0
      && (platform === 'acfun' || mp4Cands.length <= 1)) {
      best = '';
    }
    if (best.length > 0) {
      item.videoUrl = best.replace('playwm', 'play');
      item.noWatermark = best.indexOf('watermark') < 0 && best.indexOf('playwm') < 0;
      if (mp4Cands.length > 0) {
        let dupSeen: string[] = [];
        const seenUrls: string[] = [];
        // 默认直链（如 og:video）必须排在第一个候选，保证界面默认选中的画质一致
        if (item.videoUrl.length > 0 && mp4Cands[0] !== item.videoUrl) {
          const bq: number = Parser.qualityScore(item.videoUrl);
          const bl: string = Parser.qualityLabel(item.videoUrl, bq);
          item.variants.push(Parser.mkVariant(bl, item.videoUrl));
          dupSeen.push(bl);
          seenUrls.push(item.videoUrl);
        }
        for (let vi = 0; vi < mp4Cands.length; vi++) {
          const vu: string = mp4Cands[vi];
          if (seenUrls.indexOf(vu) >= 0) {
            continue;
          }
          const rawQ: string = Parser.qualityLabel(vu, mp4Scores[vi]);
          if (mp4Scores[vi] > 0 && dupSeen.indexOf(rawQ) >= 0) {
            continue;
          }
          dupSeen.push(rawQ);
          seenUrls.push(vu);
          item.variants.push(Parser.mkVariant(rawQ, vu));
        }
      } else {
        item.variants.push(Parser.mkVariant('视频直链', item.videoUrl));
      }
    } else {
      const m3u8s: string[] = TextKit.grabAll(body, '((?:https?:)?//[^"\\\\s]+?\\.m3u8[^"\\\\s]*)');
      const m3uCands: string[] = [];
      const m3uRanks: number[] = [];
      for (let mi = 0; mi < m3u8s.length; mi++) {
        let mu: string = m3u8s[mi];
        if (mu.indexOf('//') === 0) {
          mu = 'https:' + mu;
        }
        if (mu.length < 12 || mu.indexOf('m3u8') < 0 || m3uCands.indexOf(mu) >= 0) {
          continue;
        }
        const lowMu: string = mu.toLowerCase();
        const isMaster: boolean = lowMu.indexOf('master') >= 0 || lowMu.indexOf('index') >= 0;
        let rank: number = Parser.qualityScore(mu) * 10 + (isMaster ? 100 : 0);
        rank += lowMu.indexOf('hevc') >= 0 ? -2 : 1;
        m3uCands.push(mu);
        m3uRanks.push(rank);
      }
      for (let i = 0; i < m3uCands.length; i++) {
        for (let j = i + 1; j < m3uCands.length; j++) {
          if (m3uRanks[j] > m3uRanks[i]) {
            const tu: string = m3uCands[i];
            m3uCands[i] = m3uCands[j];
            m3uCands[j] = tu;
            const tr: number = m3uRanks[i];
            m3uRanks[i] = m3uRanks[j];
            m3uRanks[j] = tr;
          }
        }
      }
      if (m3uCands.length > 0) {
        const bestM3u: string = m3uCands[0];
        item.videoUrl = bestM3u;
        item.noWatermark = true;
        const added: boolean = await Parser.addHlsVariants(bestM3u, url, cookie, item);
        const candVars: MediaVariant[] = [];
        const labelsSeen: string[] = [];
        for (let ci = 0; ci < m3uCands.length; ci++) {
          const cu: string = m3uCands[ci];
          const cq: number = Parser.qualityScore(cu);
          if (cq <= 0) {
            continue;
          }
          const cl: string = Parser.qualityLabel(cu, cq);
          if (labelsSeen.indexOf(cl) >= 0) {
            continue;
          }
          labelsSeen.push(cl);
          candVars.push(Parser.mkVariant(cl, cu));
        }
        if (candVars.length > 0 && (!added || candVars.length > item.variants.length)) {
          item.variants.splice(0, item.variants.length);
          for (let vi = 0; vi < candVars.length; vi++) {
            item.variants.push(candVars[vi]);
          }
          item.videoUrl = item.variants[0].url;
        } else if (!added && candVars.length === 0) {
          const hq: number = Parser.qualityScore(bestM3u);
          const hlabel: string = hq > 0 ? ('HLS · ' + Parser.qualityLabel(bestM3u, hq)) : 'HLS 流';
          item.variants.push(Parser.mkVariant(hlabel, bestM3u));
        }
      }
    }
    if (item.videoUrl.length === 0 && item.images.length === 0) {
      const gpics: string[] = Parser.collectPageImages(body);
      for (let gi = 0; gi < gpics.length && item.images.length < 12; gi++) {
        item.images.push(gpics[gi]);
      }
      if (item.images.length > 0 && item.cover.length === 0) {
        item.cover = item.images[0];
      }
    }
    const ogDur: string = TextKit.grab(body,
      '<meta[^>]+property=["\']og:video:duration["\'][^>]+content=["\'](\\d{1,6})["\']');
    if (ogDur.length > 0) {
      item.durationSec = Number(ogDur);
    } else if (item.durationSec === undefined || item.durationSec === null || item.durationSec <= 0) {
      const jd: string = TextKit.grab(body, '"duration"\\s*:\\s*(\\d{1,6})');
      if (jd.length > 0) {
        item.durationSec = Number(jd);
      }
    }
    item.title = TextKit.cleanTitle(item.title);
    if (item.author.length === 0 && platform === 'toutiao') {
      item.author = Parser.authorFromTitle(item.title);
    }
    return item;
  }

  /** 头条视频标题常见「作者：正文」，作者字段缺失时从标题前缀兜底提取 */
  private static authorFromTitle(title: string): string {
    let cut: number = title.indexOf('：');
    if (cut < 0) {
      cut = title.indexOf(':');
    }
    if (cut >= 2 && cut <= 12) {
      const prefix: string = title.substring(0, cut).trim();
      if (prefix.length >= 2 && prefix.indexOf(' ') < 0 && prefix.indexOf('，') < 0
        && prefix.indexOf('。') < 0) {
        return prefix;
      }
    }
    return '';
  }

  /* ---------------- 自定义解析接口 ---------------- */

  private static async tryCustomApi(url: string, platform: string, api: string,
                                    cookie: string): Promise<MediaItem | null> {
    let endpoint: string = api;
    if (endpoint.indexOf('{url}') >= 0) {
      endpoint = endpoint.replace('{url}', TextKit.encode(url));
    } else {
      endpoint = endpoint + (endpoint.indexOf('?') >= 0 ? '&' : '?') + 'url=' + TextKit.encode(url);
    }

    const resp: HttpResp = await Http.getText(endpoint, UA_PC, '', cookie);
    if (!resp.ok) {
      return null;
    }
    try {
      let obj: CustomResp = JSON.parse(resp.body) as CustomResp;
      if (obj.data !== undefined && obj.data !== null) {
        obj = obj.data;
      }
      const item = new MediaItem();
      item.platform = platform;
      item.platformName = Parser.platformName(platform);
      item.referer = 'https://www.douyin.com/';
      const t: string | undefined = obj.title !== undefined ? obj.title : obj.desc;
      item.title = t !== undefined ? t : '';
      const a: string | undefined = obj.author !== undefined ? obj.author : obj.nickname;
      item.author = a !== undefined ? a : '';
      item.cover = obj.cover !== undefined ? obj.cover : '';
      const v: string | undefined =
        obj.video_url !== undefined ? obj.video_url : (obj.videoUrl !== undefined ? obj.videoUrl : obj.play_url);
      item.videoUrl = v !== undefined ? v : (obj.url !== undefined ? obj.url : '');
      if (obj.images !== undefined) {
        item.images = obj.images;
      }
      if (item.videoUrl.length > 0) {
        item.noWatermark = true;
        item.variants.push(Parser.mkVariant('解析直链', item.videoUrl));
      }
      if (item.videoUrl.length === 0 && item.images.length === 0) {
        return null;
      }
      return item;
    } catch (e) {
      return null;
    }
  }

  private static hlsLabel(shortSide: number): string {
    if (shortSide >= 2000) {
      return '4K';
    }
    if (shortSide >= 1400) {
      return '2K';
    }
    if (shortSide >= 1000) {
      return '1080P';
    }
    if (shortSide >= 700) {
      return '720P';
    }
    if (shortSide >= 500) {
      return '540P';
    }
    if (shortSide >= 440) {
      return '480P';
    }
    return shortSide + 'P';
  }

  static qualityScore(u: string): number {
    const s: string = u.toLowerCase().split('?')[0].split('#')[0];
    if (s.indexOf('2160') >= 0 || s.indexOf('4k') >= 0) {
      return 60;
    }
    if (s.indexOf('1440') >= 0 || s.indexOf('2k') >= 0) {
      return 50;
    }
    if (s.indexOf('1080') >= 0) {
      return 40;
    }
    if (s.indexOf('720') >= 0) {
      return 30;
    }
    if (s.indexOf('540') >= 0) {
      return 20;
    }
    if (s.indexOf('480') >= 0) {
      return 15;
    }
    if (s.indexOf('360') >= 0) {
      return 10;
    }
    return 0;
  }

  static qualityLabel(u: string, score: number): string {
    const s: string = u.toLowerCase().split('?')[0].split('#')[0];
    if (s.indexOf('2160') >= 0 || s.indexOf('4k') >= 0) {
      return '4K';
    }
    if (s.indexOf('1440') >= 0 || s.indexOf('2k') >= 0) {
      return '2K';
    }
    if (s.indexOf('1080') >= 0) {
      return '1080P';
    }
    if (s.indexOf('720') >= 0) {
      return '720P';
    }
    if (s.indexOf('540') >= 0) {
      return '540P';
    }
    if (s.indexOf('480') >= 0) {
      return '480P';
    }
    if (s.indexOf('360') >= 0) {
      return '360P';
    }
    return '视频直链';
  }

  private static mkVariant(label: string, url: string): MediaVariant {
    const v = new MediaVariant();
    v.label = label;
    v.url = url;
    return v;
  }
}
