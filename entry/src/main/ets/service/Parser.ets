import { MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp, UA_IOS, UA_ANDROID, UA_PC } from './HttpClient';
import { XiguaParser } from './XiguaParser';


/* ---------------- 小红书页面数据结构（只声明用得到的字段） ---------------- */
interface XhsImg {
  urlDefault?: string;
  url?: string;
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

interface BiliPlayData {
  quality?: number;
  dash?: BiliDash;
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
      .replace(/\\\//g, '/')
      .replace(/\\"/g, '"')
      .replace(/&amp;/g, '&');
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

  static firstUrl(text: string): string {
    const m = new RegExp('https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&\'()*+,;=%]+').exec(text);
    return m !== null ? m[0] : '';
  }

  /** 提取文本里的全部链接（去重，最多 20 条） */
  static allUrls(text: string): string[] {
    const out: string[] = [];
    const re = new RegExp('https?://[A-Za-z0-9\\-._~:/?#\\[\\]@!$&\'()*+,;=%]+', 'g');
    let m = re.exec(text);
    while (m !== null) {
      const u: string = m[0];
      if (u.length > 10 && out.indexOf(u) < 0 && out.length < 20) {
        out.push(u);
      }
      m = re.exec(text);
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

export class Parser {
  /** 识别平台 */
  static detect(url: string): string {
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
    return 'generic';
  }

  static platformName(key: string): string {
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
    return '通用';
  }

  /** 从微博链接里取正文 id：m.weibo.cn/status/{id}、/detail/{id}、weibo.com/{uid}/{bid} */
  static weiboBid(url: string): string {
    let id: string = TextKit.grab(url, '/(?:status|detail)/([0-9A-Za-z]+)');
    if (id.length === 0) {
      id = TextKit.grab(url, 'weibo\\.(?:com|cn)/(?:u)?[0-9]+/([0-9A-Za-z]+)');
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
                     ckKuaishou: string, ckBilibili: string, preferNoWm: boolean): Promise<MediaItem> {
    const url: string = TextKit.firstUrl(input);
    if (url.length === 0) {
      throw new Error('没有识别到链接，请粘贴完整分享内容');
    }

    let custom: string = customApi !== undefined && customApi !== null ? customApi : '';
    const platform: string = Parser.detect(url);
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
    }

    if (custom.length > 0) {
      item = await Parser.tryCustomApi(url, platform, custom, cookie);
    }

    if (item === null) {
      if (platform === 'douyin') {
        item = await Parser.parseDouyin(url, cookie, preferNoWm);
      } else if (platform === 'xhs') {
        item = await Parser.parseXhs(url, cookie);
      } else if (platform === 'kuaishou') {
        item = await Parser.parseKuaishou(url, cookie);
      } else if (platform === 'bilibili') {
        item = await Parser.parseBilibili(url, cookie);
      } else if (platform === 'xigua') {
        // m 站 SSR 匿名可读，url blob 原生 AES 解密，不依赖页面执行
        item = await XiguaParser.parse(url);
      } else {
        item = await Parser.parseByPage(url, platform, cookie);
      }
    }

    if (item === null || (item.videoUrl.length === 0 && item.images.length === 0)) {
      throw new Error('解析失败：平台可能已改版或需要登录 Cookie，可在「我的」里配置自建解析接口');
    }

    item.shareText = input;
    item.sourceUrl = url;
    item.createdAt = Date.now();
    return item;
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
      const u: string = g.urlDefault !== undefined && g.urlDefault !== null ? g.urlDefault :
        (g.url !== undefined && g.url !== null ? g.url : '');
      if (u.length > 10) {
        imgs.push(u);
      }
    }
    if (imgs.length > 0) {
      item.cover = imgs[0];
    }

    // 优先取 originVideoKey 原始流：这是作者上传的原片，全无平台角标，且分辨率高于网页流
    let origin: string = '';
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
        mv.label = '原画 · 无水印 · ' +
          (dims.length > 0 ? dims + ' · ' : '') + (Math.round(osize / 1048576 * 10) / 10) + 'MB';
        item.variants.push(mv);
      }
    }

    // 网页流：media.stream 按编解码器分组，带平台角标，仅当原片拿不到时使用
    const media: XhsMedia | undefined = (note.video !== undefined && note.video !== null) ? note.video.media : undefined;
    if (item.variants.length === 0 && media !== undefined && media !== null &&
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
        if (seen.has(key)) {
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
      const v = new MediaVariant();
      v.label = '视频 · 无水印';
      v.url = cands[0];
      item.variants.push(v);
    }
    return item;
  }

  /* ---------------- B站 ---------------- */

  private static async parseBilibili(url: string, cookie: string): Promise<MediaItem | null> {
    const bvid: string = TextKit.grab(url, '(BV[0-9A-Za-z]{10})');
    if (bvid.length === 0) {
      // b23.tv 短链：先抓页面拿到 BV 号
      const r: HttpResp = await Http.getText(url, UA_PC, 'https://www.bilibili.com/', cookie);
      const b: string = TextKit.unescape(r.body);
      const bv: string = TextKit.grab(b, '(BV[0-9A-Za-z]{10})');
      if (bv.length === 0) {
        return null;
      }
      return Parser.parseBilibili('https://www.bilibili.com/video/' + bv, cookie);
    }

    const viewUrl: string = 'https://api.bilibili.com/x/web-interface/view?bvid=' + bvid;
    const view: HttpResp = await Http.getText(viewUrl, UA_PC, 'https://www.bilibili.com/', cookie);
    if (!view.ok) {
      return null;
    }
    const jb: string = TextKit.unescape(view.body);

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
    const cid: string = TextKit.grab(jb, '"cid":(\\d+)');

    if (cid.length > 0) {
      const playUrl: string =
        'https://api.bilibili.com/x/player/playurl?bvid=' + bvid + '&cid=' + cid +
        '&qn=112&fnval=1&fnver=0&fourk=1';
      const play: HttpResp = await Http.getText(playUrl, UA_PC, 'https://www.bilibili.com/video/' + bvid, cookie);
      if (play.ok) {
        const q112: number = Parser.biliQuality(play.body);
        const label: string = Parser.biliQName(q112);
        const szStr: string = TextKit.grab(play.body, '"durl":[^\]]{0,2000}?"size":(\d{6,})');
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
          const durl: string = TextKit.grab(play.body, '"durl":\[[^\]]{0,4000}?"url":"([^"]+)"');
          if (durl.length > 0) {
            item.videoUrl = durl;
            item.variants.push(Parser.mkVariant(dlLabel + ' · 单流含音轨', durl));
          } else {
            const mp4s: string[] = TextKit.grabAll(play.body, '(https?://[^"\\\s]+?\.mp4[^"\\\s]*)');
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
          'https://api.bilibili.com/x/player/playurl?bvid=' + bvid + '&cid=' + cid +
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
              lb = lb + ' · ' + (Math.round(bw / 1024 * 10 / 1024 / 10 * 10) / 10) + 'Mbps';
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

  /* ---------------- 通用网页解析（微博 / 西瓜 / 其它） ---------------- */


  private static biliQuality(body: string): number {
    const q: string = TextKit.grab(body, '"quality":(\d{2,3})');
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

  private static async parseByPage(url: string, platform: string, cookie: string): Promise<MediaItem | null> {
    const resp: HttpResp = await Http.getText(url, UA_PC, url, cookie);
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
    item.author = TextKit.grab(body, '"nickname":"([^"]{1,40})');
    item.cover = TextKit.grab(body, '"cover":"([^"]+)"');

    const mp4s: string[] = TextKit.grabAll(body, '(https?://[^"\\\\\\s]+?\\.mp4[^"\\\\\\s]*)');
    let best: string = '';
    for (let i = 0; i < mp4s.length; i++) {
      const c: string = mp4s[i];
      if (c.indexOf('playwm') >= 0) {
        continue;
      }
      if (best.length === 0 || c.length > best.length) {
        best = c;
      }
    }
    if (best.length === 0 && mp4s.length > 0) {
      best = mp4s[0];
    }
    if (best.length > 0) {
      item.videoUrl = best.replace('playwm', 'play');
      item.noWatermark = best.indexOf('watermark') < 0 && best.indexOf('playwm') < 0;
      item.variants.push(Parser.mkVariant('视频直链', item.videoUrl));
    }
    return item;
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

  private static mkVariant(label: string, url: string): MediaVariant {
    const v = new MediaVariant();
    v.label = label;
    v.url = url;
    return v;
  }
}
