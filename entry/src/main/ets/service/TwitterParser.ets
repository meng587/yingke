import { MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp, UA_IOS, UA_PC } from './HttpClient';
import { hilog } from '@kit.PerformanceAnalysisKit';

/* ---------------- fxtwitter 公开接口返回结构（只声明用得到的字段） ---------------- */

interface FxFormat {
  url?: string;
  bitrate?: number;
  container?: string;
  codec?: string;
  content_type?: string;
  width?: number;
  height?: number;
}

interface FxVideo {
  id?: string;
  url?: string;
  thumbnail_url?: string;
  width?: number;
  height?: number;
  duration?: number;
  format?: string;
  type?: string;
  formats?: FxFormat[];
  variants?: FxFormat[];
}

interface FxPhoto {
  url?: string;
  thumbnail_url?: string;
  width?: number;
  height?: number;
}

interface FxMedia {
  videos?: FxVideo[];
  photos?: FxPhoto[];
}

interface FxAuthor {
  name?: string;
  screen_name?: string;
  avatar_url?: string;
}

interface FxTweet {
  text?: string;
  url?: string;
  author?: FxAuthor;
  media?: FxMedia;
}

interface FxRoot {
  code?: number;
  message?: string;
  tweet?: FxTweet;
}

interface PickVariant {
  url: string;
  bitrate: number;
  width: number;
  height: number;
}

/**
 * 推特（X）原生解析：
 * 识别 x.com / twitter.com / t.co 的推文链接，提取推文 id 后调用公开的 fxtwitter 接口，
 * 拿视频/图片直链（MP4 多码率按清晰度从高到低列出）。全程在本地发起请求，不使用自建接口。
 */
export class TwitterParser {

  static async parse(url: string): Promise<MediaItem | null> {
    const id: string = await TwitterParser.tweetId(url);
    if (id.length === 0) {
      throw new Error('没有识别到推文链接，请复制 x.com 或 twitter.com 的推文分享链接');
    }
    const api: string = 'https://api.fxtwitter.com/status/' + id;
    const headers: Record<string, string> = {
      'User-Agent': UA_PC,
      'Accept': 'application/json,text/plain,*/*',
      'Referer': 'https://x.com/'
    };
    let resp: HttpResp | null = null;
    try {
      resp = await Http.getTextH(api, headers, 15000);
    } catch (e) {
      throw new Error('推特接口连接失败，请检查网络后重试');
    }
    if (resp === null || !resp.ok) {
      const code: number = resp !== null ? resp.code : 0;
      hilog.info(0x0000, 'shiyi', 'TW http code=%{public}d id=%{public}s', code, id);
      if (code === 404) {
        throw new Error('推文不存在或已删除');
      }
      if (code === 401 || code === 403) {
        throw new Error('推文受保护或需要登录，暂无法直接解析');
      }
      if (code === 429) {
        throw new Error('请求过于频繁，请稍后重试');
      }
      throw new Error('推特解析接口暂时不可用（HTTP ' + code + '）');
    }
    let root: FxRoot = {};
    try {
      root = JSON.parse(resp.body) as FxRoot;
    } catch (e) {
      throw new Error('推特解析接口返回异常，请稍后重试');
    }
    const code2: number = root.code !== undefined && root.code !== null ? root.code : 200;
    if (code2 === 404) {
      throw new Error('推文不存在或已删除');
    }
    if (code2 === 401 || code2 === 403) {
      throw new Error('推文受保护或需要登录，暂无法直接解析');
    }
    if (code2 !== 200) {
      throw new Error('推特解析接口返回异常（code ' + code2 + '），请稍后重试');
    }
    const tweet: FxTweet | undefined = root.tweet;
    if (tweet === undefined || tweet === null) {
      throw new Error('推文不存在或已删除');
    }
    const author: FxAuthor = tweet.author !== undefined && tweet.author !== null ? tweet.author : {};
    const authorName: string = author.name !== undefined && author.name !== null ? author.name : '';
    const screenName: string = author.screen_name !== undefined && author.screen_name !== null
      ? author.screen_name : '';
    const avatar: string = author.avatar_url !== undefined && author.avatar_url !== null
      ? author.avatar_url : '';
    let title: string = tweet.text !== undefined && tweet.text !== null ? tweet.text : '';
    title = title.replace(/\s+/g, ' ').trim();
    if (title.length > 100) {
      title = title.substring(0, 100);
    }
    if (title.length === 0) {
      title = authorName.length > 0 ? authorName : 'X 推文';
    }
    let authorText: string = authorName;
    if (screenName.length > 0) {
      authorText = authorName.length > 0 ? (authorName + ' (@' + screenName + ')') : ('@' + screenName);
    }

    const media: FxMedia = tweet.media !== undefined && tweet.media !== null ? tweet.media : {};
    const videos: FxVideo[] = media.videos !== undefined && media.videos !== null ? media.videos : [];
    const photos: FxPhoto[] = media.photos !== undefined && media.photos !== null ? media.photos : [];

    const item: MediaItem = new MediaItem();
    item.platform = 'twitter';
    item.platformName = '社交';
    item.referer = 'https://x.com/';
    item.title = title;
    item.author = authorText;
    item.cover = avatar;

    if (videos.length > 0) {
      // 同一推文有多段视频时，取分辨率/码率最高的一段
      let pick: FxVideo = videos[0];
      let bestScore: number = TwitterParser.videoScore(pick);
      for (let i = 1; i < videos.length; i++) {
        const sc: number = TwitterParser.videoScore(videos[i]);
        if (sc > bestScore) {
          bestScore = sc;
          pick = videos[i];
        }
      }
      const thumb: string = pick.thumbnail_url !== undefined && pick.thumbnail_url !== null
        ? pick.thumbnail_url : '';
      if (thumb.length > 0) {
        item.cover = thumb;
      }
      const dur: number = pick.duration !== undefined && pick.duration !== null ? pick.duration : 0;
      if (dur > 0) {
        item.durationSec = Math.round(dur);
      }

      const got: PickVariant[] = [];
      const seen: Set<string> = new Set<string>();
      const pushVariant = (rawUrl: string, bitrate: number, w: number, h: number): void => {
        if (rawUrl.length < 10 || seen.has(rawUrl)) {
          return;
        }
        const low: string = rawUrl.toLowerCase();
        if (low.indexOf('.m3u8') >= 0 || low.indexOf('mpegurl') >= 0) {
          return;
        }
        seen.add(rawUrl);
        const dims: number[] = TwitterParser.dimsFromUrl(rawUrl);
        const pw: number = w > 0 ? w : (dims.length > 1 ? dims[0] : 0);
        const ph: number = h > 0 ? h : (dims.length > 1 ? dims[1] : 0);
        const pv: PickVariant = {
          url: rawUrl,
          bitrate: bitrate,
          width: pw,
          height: ph
        };
        got.push(pv);
      };

      const fs: FxFormat[] = pick.formats !== undefined && pick.formats !== null ? pick.formats : [];
      for (let i = 0; i < fs.length; i++) {
        const f: FxFormat = fs[i];
        const u: string = f.url !== undefined && f.url !== null ? f.url : '';
        const br: number = f.bitrate !== undefined && f.bitrate !== null ? f.bitrate : 0;
        const fw: number = f.width !== undefined && f.width !== null ? f.width : 0;
        const fh: number = f.height !== undefined && f.height !== null ? f.height : 0;
        pushVariant(u, br, fw, fh);
      }
      const vs: FxFormat[] = pick.variants !== undefined && pick.variants !== null ? pick.variants : [];
      for (let i = 0; i < vs.length; i++) {
        const v0: FxFormat = vs[i];
        const u: string = v0.url !== undefined && v0.url !== null ? v0.url : '';
        const br: number = v0.bitrate !== undefined && v0.bitrate !== null ? v0.bitrate : 0;
        pushVariant(u, br, 0, 0);
      }
      // 主直链兜底：如果 formats/variants 里没有，或主直链不在列表里
      const mainUrl: string = pick.url !== undefined && pick.url !== null ? pick.url : '';
      if (mainUrl.length >= 10) {
        const mainLow: string = mainUrl.toLowerCase();
        if (mainLow.indexOf('.m3u8') < 0 && !seen.has(mainUrl)) {
          seen.add(mainUrl);
          const dims: number[] = TwitterParser.dimsFromUrl(mainUrl);
          const mw: number = pick.width !== undefined && pick.width !== null && pick.width > 0
            ? pick.width : (dims.length > 1 ? dims[0] : 0);
          const mh: number = pick.height !== undefined && pick.height !== null && pick.height > 0
            ? pick.height : (dims.length > 1 ? dims[1] : 0);
          const pv0: PickVariant = {
            url: mainUrl,
            bitrate: 0,
            width: mw,
            height: mh
          };
          got.push(pv0);
        }
      }

      got.sort((a: PickVariant, b: PickVariant): number => {
        const ha: number = TwitterParser.shortSide(a.width, a.height);
        const hb: number = TwitterParser.shortSide(b.width, b.height);
        if (hb !== ha) {
          return hb - ha;
        }
        return b.bitrate - a.bitrate;
      });

      for (let i = 0; i < got.length; i++) {
        const g: PickVariant = got[i];
        const mv: MediaVariant = new MediaVariant();
        mv.url = g.url;
        const ss: number = TwitterParser.shortSide(g.width, g.height);
        let lb: string = TwitterParser.gearName(ss);
        if (g.width > 0 && g.height > 0) {
          lb = lb + ' · ' + g.width + '×' + g.height;
        }
        if (g.bitrate > 0) {
          lb = lb + ' · ' + (Math.round(g.bitrate / 1048576 * 10) / 10) + 'Mbps';
        }
        mv.label = lb;
        item.variants.push(mv);
      }

      if (item.variants.length === 0) {
        if (mainUrl.length >= 10) {
          // 只有 HLS 或非 MP4 时也把主直链交出去，交给下载器按流处理
          const mv2: MediaVariant = new MediaVariant();
          mv2.url = mainUrl;
          mv2.label = '视频直链';
          item.variants.push(mv2);
        } else {
          throw new Error('该推文没有可下载的视频或图片');
        }
      }
      item.videoUrl = item.variants[0].url;
      item.noWatermark = true;
      hilog.info(0x0000, 'shiyi', 'TW ok id=%{public}s gears=%{public}d', id, item.variants.length);
      return item;
    }

    if (photos.length > 0) {
      const imgs: string[] = [];
      for (let i = 0; i < photos.length; i++) {
        const p: FxPhoto = photos[i];
        const u: string = p.url !== undefined && p.url !== null ? p.url : '';
        if (u.length >= 10 && imgs.indexOf(u) < 0) {
          imgs.push(u);
        }
      }
      if (imgs.length === 0) {
        throw new Error('该推文没有可下载的视频或图片');
      }
      item.images = imgs;
      if (avatar.length === 0) {
        item.cover = imgs[0];
      }
      hilog.info(0x0000, 'shiyi', 'TW ok id=%{public}s images=%{public}d', id, imgs.length);
      return item;
    }

    throw new Error('该推文没有可下载的视频或图片');
  }

  private static grab(text: string, pattern: string): string {
    const re: RegExp = new RegExp(pattern);
    const m: RegExpExecArray | null = re.exec(text);
    if (m !== null && m.length > 1) {
      return m[1];
    }
    return '';
  }

  private static host(url: string): string {
    const m: RegExpExecArray | null = new RegExp('https?://([^/?#]+)').exec(url);
    return m !== null ? m[1].toLowerCase() : '';
  }

  private static unescape(text: string): string {
    return text.replace(/\\u002F/g, '/').replace(/\\u0026/g, '&').replace(/\\\//g, '/');
  }

  /** 从推文链接取数字 id；t.co 短链先请求一次，从跳转后的页面里找 id */
  private static async tweetId(url: string): Promise<string> {
    let id: string = TwitterParser.grab(url, '/(?:status|statuses)/([0-9]{5,25})');
    if (id.length > 0) {
      return id;
    }
    const host: string = TwitterParser.host(url).split(':')[0];
    if (host === 't.co') {
      try {
        const r: HttpResp = await Http.getText(url, UA_IOS, 'https://x.com/', '');
        const body: string = TwitterParser.unescape(r.body);
        id = TwitterParser.grab(body, '/(?:status|statuses)/([0-9]{5,25})');
        if (id.length === 0) {
          id = TwitterParser.grab(body, 'status%2F([0-9]{5,25})');
        }
      } catch (e) {
        id = '';
      }
    }
    return id;
  }

  private static dimsFromUrl(url: string): number[] {
    const m: RegExpExecArray | null = new RegExp('/([0-9]{2,4})x([0-9]{2,4})/').exec(url);
    if (m !== null && m.length > 2) {
      const w: number = Number.parseInt(m[1]);
      const h: number = Number.parseInt(m[2]);
      if (!Number.isNaN(w) && !Number.isNaN(h)) {
        return [w, h];
      }
    }
    return [];
  }

  private static shortSide(w: number, h: number): number {
    if (w <= 0 && h <= 0) {
      return 0;
    }
    if (w <= 0) {
      return h;
    }
    if (h <= 0) {
      return w;
    }
    return Math.min(w, h);
  }

  private static videoScore(v: FxVideo): number {
    const w: number = v.width !== undefined && v.width !== null ? v.width : 0;
    const h: number = v.height !== undefined && v.height !== null ? v.height : 0;
    return w * h;
  }

  private static gearName(short: number): string {
    if (short >= 2160) {
      return '4K';
    }
    if (short >= 1440) {
      return '2K';
    }
    if (short >= 1080) {
      return '1080P';
    }
    if (short >= 720) {
      return '720P';
    }
    if (short >= 480) {
      return '480P';
    }
    if (short >= 360) {
      return '360P';
    }
    return short > 0 ? (short + 'P') : '视频直链';
  }
}