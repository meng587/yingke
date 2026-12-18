import { MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp } from './HttpClient';
import { hilog } from '@kit.PerformanceAnalysisKit';

interface CrtOptions {
  duration?: number;
  hdUrl?: string;
  sdUrl?: string;
}

interface PickVariant {
  url: string;
  label: string;
}

/**
 * Tumblr 原生解析：
 * 识别 xxx.tumblr.com/post/<id>、www.tumblr.com/<blog>/<id> 及 tmblr.co 短链，
 * 直接读取公开帖子页面：优先解析视频（iframe 的 hdUrl/sdUrl、og:video、<video> 源），
 * 没有视频时提取图文帖子的图片列表。全程本地发起请求，不使用自建接口。
 */
export class TumblrParser {

  static async parse(url: string): Promise<MediaItem | null> {
    const target: string = TumblrParser.clean(url);
    let blog: string = '';
    let id: string = '';
    let pageUrl: string = '';
    const directUrl: string = TumblrParser.postUrl(target);
    const direct: string[] = TumblrParser.blogId(target);
    blog = direct[0];
    id = direct[1];
    if (directUrl.length > 0 && id.length > 0 && blog.length > 0) {
      pageUrl = directUrl;
    } else if (TumblrParser.host(target).indexOf('tmblr.co') >= 0) {
      // 短链先请求一次，从跳转后的页面里找 canonical 帖子链接
      let shortBody: string = '';
      try {
        const sr: HttpResp = await Http.getText(target, 'WhatsApp/2.0', 'https://www.tumblr.com/', '');
        shortBody = sr.body;
      } catch (e) {
        shortBody = '';
      }
      const canon: string = TumblrParser.grab(shortBody,
        'rel=["\']canonical["\'][^>]+href=["\']([^"\']+)["\']');
      const canon2: string = canon.length > 0 ? canon : TumblrParser.grab(shortBody,
        'href=["\']([^"\']*tumblr\\.com/(?:post|[A-Za-z0-9_-]+)/[0-9]{5,}[^"\']*)["\']');
      const canonClean: string = TumblrParser.clean(canon2);
      const got: string[] = TumblrParser.blogId(canonClean);
      blog = got[0];
      id = got[1];
      const canonPost: string = TumblrParser.postUrl(canonClean);
      if (blog.length > 0 && id.length > 0 && canonPost.length > 0) {
        pageUrl = canonPost;
      }
    }
    if (blog.length === 0 || id.length === 0 || pageUrl.length === 0) {
      throw new Error('没有识别到 Tumblr 帖子链接，请复制 xxx.tumblr.com/post/数字 的帖子链接');
    }

    const headers: Record<string, string> = {
      'User-Agent': 'WhatsApp/2.0',
      'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
      'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      'Referer': 'https://www.tumblr.com/'
    };
    let resp: HttpResp | null = null;
    try {
      resp = await Http.getTextH(pageUrl, headers, 20000);
    } catch (e) {
      throw new Error('Tumblr 连接失败，请检查网络或开启代理后重试');
    }
    if (resp === null || !resp.ok) {
      const code: number = resp !== null ? resp.code : 0;
      hilog.info(0x0000, 'shiyi', 'TB http code=%{public}d id=%{public}s', code, id);
      if (code === 404 || code === 410) {
        throw new Error('Tumblr 帖子不存在或已删除');
      }
      if (code === 401 || code === 403) {
        throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');
      }
      if (code === 429) {
        throw new Error('请求过于频繁，请稍后重试');
      }
      throw new Error('Tumblr 页面暂时无法访问（HTTP ' + code + '）');
    }

    let html: string = TumblrParser.clean(resp.body);
    let low: string = html.toLowerCase();
    let restricted: boolean = html.length < 200
      || (low.indexOf('login_required') >= 0 && low.indexOf('og:video') < 0 && low.indexOf('og:image') < 0);
    const noMediaMark: boolean = low.indexOf('og:video') < 0 && low.indexOf('og:image') < 0
      && low.indexOf('media.tumblr.com') < 0 && low.indexOf('amp-video') < 0;
    // 敏感/受保护博客会被 Tumblr 跳到登录页；改走 /amp 页面，通常仍能拿到公开媒体
    if (restricted || noMediaMark) {
      try {
        const ar: HttpResp = await Http.getTextH(pageUrl + '/amp', headers, 15000);
        if (ar.ok && ar.body.length >= 200) {
          const ah: string = TumblrParser.clean(ar.body);
          const al: string = ah.toLowerCase();
          if (al.indexOf('og:video') >= 0 || al.indexOf('og:image') >= 0
            || al.indexOf('media.tumblr.com') >= 0 || al.indexOf('amp-video') >= 0) {
            html = ah;
            low = al;
            restricted = false;
          }
        }
      } catch (e) {
        // AMP 兜底失败时保持原判断
      }
    }
    if (restricted) {
      throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');
    }

    const titleRaw: string = TumblrParser.meta(html, 'og:title');
    let title: string = titleRaw.length > 0 ? titleRaw : TumblrParser.titleTag(html);
    title = TumblrParser.textOf(title);
    if (title.length > 100) {
      title = title.substring(0, 100);
    }
    if (title.length === 0) {
      title = blog + ' · Tumblr';
    }
    let cover: string = TumblrParser.normUrl(TumblrParser.meta(html, 'og:image'));
    if (cover.length === 0) {
      cover = TumblrParser.normUrl(TumblrParser.meta(html, 'og:image:secure_url'));
    }
    if (cover.length === 0) {
      cover = TumblrParser.normUrl(TumblrParser.meta(html, 'twitter:image'));
    }
    const authorName: string = TumblrParser.meta(html, 'og:site_name');
    let author: string = authorName.length > 0 ? TumblrParser.textOf(authorName) : blog;
    if (author.toLowerCase() === 'tumblr' || author.length === 0) {
      author = blog;
    }

    const item: MediaItem = new MediaItem();
    item.platform = 'tumblr';
    item.platformName = '社交';
    item.referer = pageUrl;
    item.title = title;
    item.author = author;
    item.cover = cover;

    const variants: PickVariant[] = [];
    const seen: Set<string> = new Set<string>();
    let durationSec: number = 0;
    const addVideo = (raw: string, label: string): void => {
      const u: string = TumblrParser.normUrl(TumblrParser.unescape(raw));
      if (u.length < 10 || seen.has(u)) {
        return;
      }
      const ul: string = u.toLowerCase();
      if (ul.indexOf('.m3u8') >= 0 || ul.indexOf('mpegurl') >= 0) {
        return;
      }
      if (ul.indexOf('.mp4') < 0 && ul.indexOf('.webm') < 0 && ul.indexOf('.mov') < 0
        && ul.indexOf('/video_file/') < 0 && ul.indexOf('media.tumblr.com') < 0) {
        return;
      }
      seen.add(u);
      const pv: PickVariant = { url: u, label: label };
      variants.push(pv);
    };

    // 1) 内嵌视频 iframe：data-crt-options 里带 hdUrl / duration，source 为 SD
    let iframeUrl: string = TumblrParser.grab(html,
      'src=["\'](https?://(?:www\\.)?tumblr\\.com/video/[^"\']+)["\']');
    if (iframeUrl.length === 0) {
      iframeUrl = TumblrParser.grab(html,
        'src=["\'](https?://va\\.media\\.tumblr\\.com/video_file/[^"\']+)["\']');
    }
    iframeUrl = TumblrParser.unescape(iframeUrl);
    if (iframeUrl.length > 10) {
      let iframeHtml: string = '';
      try {
        const ir: HttpResp = await Http.getTextH(TumblrParser.normUrl(iframeUrl), headers, 15000);
        if (ir.ok) {
          iframeHtml = TumblrParser.clean(ir.body);
        }
      } catch (e) {
        iframeHtml = '';
      }
      if (iframeHtml.length > 0) {
        const optStr: string = TumblrParser.unescape(TumblrParser.attrValue(iframeHtml, 'data-crt-options'));
        if (optStr.length > 0) {
          let opt: CrtOptions = {};
          try {
            opt = JSON.parse(optStr) as CrtOptions;
          } catch (e) {
            opt = {};
          }
          const hd: string = opt.hdUrl !== undefined && opt.hdUrl !== null ? opt.hdUrl : '';
          const sd: string = opt.sdUrl !== undefined && opt.sdUrl !== null ? opt.sdUrl : '';
          const dur: number = opt.duration !== undefined && opt.duration !== null ? opt.duration : 0;
          if (dur > 0) {
            durationSec = Math.round(dur);
          }
          addVideo(sd, '标清');
          addVideo(hd, '高清');
        }
        if (optStr.length === 0) {
          // 没有 crt options 时从 iframe 的 <video>/<source> 取直链
          const vSrc: string = TumblrParser.grab(iframeHtml,
            '<video[^>]+src=["\']([^"\']+)["\']');
          addVideo(vSrc, '视频直链');
        }
        const srcInIframe: string = TumblrParser.grab(iframeHtml,
          '<source[^>]+src=["\']([^"\']+)["\']');
        addVideo(srcInIframe, '标清');
      }
    }

    // 2) 页面 og:video（多数帖子最稳的视频直链）
    const ogVideo: string = TumblrParser.meta(html, 'og:video');
    const ogVideo2: string = TumblrParser.meta(html, 'og:video:secure_url');
    const ogVideo3: string = TumblrParser.meta(html, 'og:video:url');
    addVideo(ogVideo, '视频直链');
    addVideo(ogVideo2, '视频直链');
    addVideo(ogVideo3, '视频直链');

    // 3) 页面内 <video>/<amp-video>/<source> 直链兜底
    const ampVideo: string = TumblrParser.grab(html,
      '<amp-video[^>]+src=["\']([^"\']+)["\']');
    addVideo(ampVideo, '视频直链');
    const videoTag: string = TumblrParser.grab(html,
      '<video[^>]+(?:data-source|src)=["\']([^"\']+)["\']');
    addVideo(videoTag, '视频直链');
    const sourceTag: string = TumblrParser.grab(html,
      '<source[^>]+src=["\']([^"\']+)["\']');
    addVideo(sourceTag, '视频直链');
    // 兜底：页面里直接出现的 Tumblr 视频 CDN 地址
    const cdnVideos: string[] = TumblrParser.allMatches(html,
      'https?://(?:va|vtt|media)\\.(?:media\\.)?tumblr\\.com/[^"\'<>\\s]+?\\.(?:mp4|webm|mov)(?:\\?[^"\'<>\\s]*)?');
    for (let i = 0; i < cdnVideos.length; i++) {
      addVideo(cdnVideos[i], '视频直链');
    }

    if (variants.length > 0) {
      const vw: number = TumblrParser.parseInt(TumblrParser.meta(html, 'og:video:width'));
      const vh: number = TumblrParser.parseInt(TumblrParser.meta(html, 'og:video:height'));
      for (let i = 0; i < variants.length; i++) {
        const mv: MediaVariant = new MediaVariant();
        mv.url = variants[i].url;
        let lb: string = variants[i].label;
        if (variants.length === 1 && vw > 0 && vh > 0) {
          lb = TumblrParser.gearName(Math.min(vw, vh)) + ' · ' + vw + '×' + vh;
        }
        mv.label = lb;
        item.variants.push(mv);
      }
      item.videoUrl = item.variants[0].url;
      if (cover.length === 0) {
        cover = TumblrParser.normUrl(TumblrParser.meta(html, 'og:image'));
      }
      if (durationSec > 0) {
        item.durationSec = durationSec;
      }
      item.noWatermark = true;
      hilog.info(0x0000, 'shiyi', 'TB ok id=%{public}s gears=%{public}d duration=%{public}d',
        id, item.variants.length, item.durationSec);
      return item;
    }

    // 4) 图文帖子：按图片身份分组，同一张图的不同分辨率只算一张，并保留分辨率选项
    const allUrls: string[] = [];
    const allKeys: string[] = [];
    const allRanks: number[] = [];
    const addImage = (raw: string): void => {
      const u: string = TumblrParser.normUrl(TumblrParser.unescape(raw));
      if (u.length < 12) {
        return;
      }
      const ul: string = u.toLowerCase();
      if (ul.indexOf('media.tumblr.com') < 0 && ul.indexOf('assets.tumblr.com') < 0) {
        return;
      }
      if (ul.indexOf('.jpg') < 0 && ul.indexOf('.jpeg') < 0 && ul.indexOf('.png') < 0
        && ul.indexOf('.webp') < 0 && ul.indexOf('.gif') < 0) {
        return;
      }
      if (ul.indexOf('avatar') >= 0 || ul.indexOf('sprite') >= 0 || ul.indexOf('favicon') >= 0
        || ul.indexOf('logo') >= 0 || ul.indexOf('icon') >= 0) {
        return;
      }
      if (allUrls.indexOf(u) >= 0) {
        return;
      }
      allUrls.push(u);
      allKeys.push(TumblrParser.imgKey(ul));
      allRanks.push(TumblrParser.imgRank(ul));
    };
    addImage(TumblrParser.meta(html, 'og:image'));
    addImage(TumblrParser.meta(html, 'og:image:secure_url'));
    addImage(TumblrParser.meta(html, 'twitter:image'));
    const imgRe: RegExp = new RegExp('<img\\b[^>]*>', 'g');
    let im: RegExpExecArray | null = imgRe.exec(html);
    let guard: number = 0;
    while (im !== null && allUrls.length < 80 && guard < 300) {
      guard++;
      const tag: string = im[0];
      const src: string = TumblrParser.attrValue(tag, 'data-src');
      if (src.length > 0) {
        addImage(src);
      }
      const src2: string = TumblrParser.attrValue(tag, 'src');
      if (src2.length > 0) {
        addImage(src2);
      }
      im = imgRe.exec(html);
    }
    const rawImgs: string[] = TumblrParser.allMatches(html,
      'https?://(?:[0-9]+\\.)?media\\.tumblr\\.com/[^"\'<>\\s]+?\\.(?:jpe?g|png|webp|gif)');
    for (let i = 0; i < rawImgs.length && allUrls.length < 80; i++) {
      addImage(rawImgs[i]);
    }

    const groupKeys: string[] = [];
    const groupBest: string[] = [];
    const groupBestRank: number[] = [];
    const groupVars: MediaVariant[][] = [];
    for (let i = 0; i < allUrls.length; i++) {
      const k: string = allKeys[i];
      let gi: number = groupKeys.indexOf(k);
      if (gi < 0) {
        gi = groupKeys.length;
        groupKeys.push(k);
        groupBest.push(allUrls[i]);
        groupBestRank.push(allRanks[i]);
        groupVars.push([]);
      } else if (allRanks[i] > groupBestRank[gi]) {
        groupBestRank[gi] = allRanks[i];
        groupBest[gi] = allUrls[i];
      }
      const lb: string = TumblrParser.imgLabel(allUrls[i]);
      const vars: MediaVariant[] = groupVars[gi];
      let dupLb: boolean = false;
      for (let vi = 0; vi < vars.length; vi++) {
        if (vars[vi].label === lb) {
          dupLb = true;
          break;
        }
      }
      if (!dupLb) {
        const mv: MediaVariant = new MediaVariant();
        mv.label = lb;
        mv.url = allUrls[i];
        vars.push(mv);
      }
    }
    const images: string[] = groupBest;
    // 同一张照片有多个分辨率时，作为清晰度选项展示（按分辨率从高到低）
    if (groupVars.length === 1 && groupVars[0].length > 1) {
      const vs: MediaVariant[] = groupVars[0];
      for (let a = 0; a < vs.length; a++) {
        for (let b = a + 1; b < vs.length; b++) {
          if (TumblrParser.imgRank(vs[b].url.toLowerCase()) > TumblrParser.imgRank(vs[a].url.toLowerCase())) {
            const t: MediaVariant = vs[a];
            vs[a] = vs[b];
            vs[b] = t;
          }
        }
      }
      item.variants = vs;
    }

    if (images.length === 0) {
      if (low.indexOf('login_required') >= 0 || low.indexOf('safe-mode') >= 0
        || low.indexOf('blog/view') >= 0) {
        throw new Error('Tumblr 帖子受保护或需要登录，暂无法直接解析');
      }
      throw new Error('未在该 Tumblr 帖子中找到可下载的视频或图片');
    }
    item.images = images;
    if (item.cover.length === 0) {
      item.cover = images[0];
    }
    hilog.info(0x0000, 'shiyi', 'TB ok id=%{public}s images=%{public}d', id, images.length);
    return item;
  }

  /** 图片唯一标识：忽略 CDN 子域、尺寸路径段、尺寸后缀和查询参数 */
  private static imgKey(ul: string): string {
    let p: string = ul.split('?')[0].split('#')[0];
    p = p.replace(/^https?:\/\/[^/]+\//, '');
    const seg: RegExpExecArray | null = new RegExp('/(?:s\\d+x\\d+|s\\d+|w\\d+h\\d+|raw|original|master|small|large)/')
      .exec(p);
    if (seg !== null && seg.index > 0) {
      return p.substring(0, seg.index);
    }
    p = p.replace(/_(\d+|raw|original|master|small|large|inline)\??\.(jpg|jpeg|png|webp|gif)$/,
      '.$2');
    p = p.replace(/_(\d+)x(\d+)\.(jpg|jpeg|png|webp|gif)$/, '.$3');
    return p;
  }

  /** 从 URL 提取分辨率标签 */
  private static imgLabel(ul: string): string {
    const m: RegExpExecArray | null = new RegExp('s(\\d+)x(\\d+)').exec(ul);
    if (m !== null) {
      return m[1] + '×' + m[2];
    }
    const s: RegExpExecArray | null = new RegExp('_(\\d+)x(\\d+)\\.').exec(ul);
    if (s !== null) {
      return s[1] + '×' + s[2];
    }
    const m2: RegExpExecArray | null = new RegExp('_(\\d+)\\.(jpg|jpeg|png|webp|gif)').exec(ul);
    if (m2 !== null) {
      return m2[1] + 'px';
    }
    if (ul.indexOf('original') >= 0 || ul.indexOf('raw') >= 0 || ul.indexOf('/source.') >= 0) {
      return '原图';
    }
    return '原始画质';
  }

  /** 估计同一张图各尺寸版本的质量，保留最大版本 */
  private static imgRank(ul: string): number {
    const m: RegExpExecArray | null = new RegExp('s(\\d+)x(\\d+)').exec(ul);
    if (m !== null) {
      return parseInt(m[1], 10) * 10000 + parseInt(m[2], 10);
    }
    const s: RegExpExecArray | null = new RegExp('_(\\d+)x(\\d+)\\.').exec(ul);
    if (s !== null) {
      return parseInt(s[1], 10) * 10000 + parseInt(s[2], 10);
    }
    if (ul.indexOf('original') >= 0 || ul.indexOf('raw') >= 0 || ul.indexOf('/source.') >= 0) {
      return 999999999;
    }
    const m2: RegExpExecArray | null = new RegExp('_(\\d+)\\.(jpg|jpeg|png|webp|gif)').exec(ul);
    if (m2 !== null) {
      return parseInt(m2[1], 10);
    }
    if (ul.indexOf('inline') >= 0) {
      return 0;
    }
    return 500;
  }

  private static clean(text: string): string {
    if (text === undefined || text === null) {
      return '';
    }
    return text.replace(/\\u002F/g, '/').replace(/\\u0026/g, '&')
      .replace(/&amp;/g, '&').replace(/\\\//g, '/');
  }

  private static unescape(text: string): string {
    if (text === undefined || text === null) {
      return '';
    }
    return text.replace(/\\u002F/g, '/').replace(/\\u0026/g, '&')
      .replace(/&amp;/g, '&').replace(/&quot;/g, '"')
      .replace(/&#0*39;/g, "'").replace(/&#x0*27;/gi, "'")
      .replace(/&apos;/g, "'").replace(/&nbsp;/g, ' ')
      .replace(/\\\//g, '/');
  }

  private static normUrl(raw: string): string {
    let u: string = raw.trim();
    if (u.startsWith('//')) {
      u = 'https:' + u;
    }
    if (u.startsWith('http://')) {
      u = 'https://' + u.substring(7);
    }
    return u;
  }

  private static host(url: string): string {
    const m: RegExpExecArray | null = new RegExp('https?://([^/?#]+)').exec(url);
    return m !== null ? m[1].toLowerCase() : '';
  }

  private static grab(text: string, pattern: string): string {
    const m: RegExpExecArray | null = new RegExp(pattern).exec(text);
    if (m !== null && m.length > 1) {
      return m[1];
    }
    return '';
  }

  private static allMatches(text: string, pattern: string): string[] {
    const out: string[] = [];
    const re: RegExp = new RegExp(pattern, 'g');
    let m: RegExpExecArray | null = re.exec(text);
    let guard: number = 0;
    while (m !== null && out.length < 60 && guard < 300) {
      guard++;
      if (m.length > 0) {
        out.push(m[0]);
      }
      m = re.exec(text);
    }
    return out;
  }

  /** 取 <meta property/name="key" content="...">，兼容属性顺序相反 */
  private static meta(html: string, key: string): string {
    const esc: string = key.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    let m: RegExpExecArray | null = new RegExp(
      '<meta\\b[^>]*(?:property|name|itemprop)=["\']' + esc + '["\'][^>]*>').exec(html);
    if (m !== null) {
      const c: string = TumblrParser.attrValue(m[0], 'content');
      if (c.length > 0) {
        return TumblrParser.unescape(c);
      }
    }
    m = new RegExp(
      '<meta\\b[^>]*content=["\']([^"\']*)["\'][^>]*(?:property|name|itemprop)=["\']' + esc
      + '["\']').exec(html);
    if (m !== null && m.length > 1) {
      return TumblrParser.unescape(m[1]);
    }
    return '';
  }

  private static attrValue(tag: string, name: string): string {
    const esc: string = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    const m: RegExpExecArray | null = new RegExp(
      '(?:^|[\\s])' + esc + '\\s*=\\s*(?:"([^"]*)"|\'([^\']*)\')').exec(tag);
    if (m !== null) {
      if (m.length > 1 && m[1] !== undefined && m[1] !== null) {
        return m[1];
      }
      if (m.length > 2 && m[2] !== undefined && m[2] !== null) {
        return m[2];
      }
    }
    return '';
  }

  private static titleTag(html: string): string {
    const m: RegExpExecArray | null = new RegExp('<title[^>]*>([\\s\\S]*?)</title>', 'i').exec(html);
    if (m !== null && m.length > 1) {
      let t: string = m[1];
      t = t.replace(/\s*\|\s*Tumblr\s*$/i, '').replace(/\s+on Tumblr\s*$/i, '');
      return t;
    }
    return '';
  }

  private static textOf(raw: string): string {
    let t: string = raw.replace(/<[^>]+>/g, ' ');
    t = TumblrParser.unescape(t);
    return t.replace(/\s+/g, ' ').trim();
  }

  private static parseInt(raw: string): number {
    if (raw.length === 0) {
      return 0;
    }
    const m: RegExpExecArray | null = new RegExp('([0-9]+)').exec(raw);
    if (m !== null) {
      const n: number = Number.parseInt(m[1]);
      return Number.isNaN(n) ? 0 : n;
    }
    return 0;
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

  /** 归一化帖子页地址；支持 blog.tumblr.com/post/id、自定义域名/post/id、tumblr.com/blog/id */
  private static postUrl(url: string): string {
    const u: string = url.trim();
    let m: RegExpExecArray | null = new RegExp(
      '^https?://([^/?#]+)/post/([0-9]{5,})', 'i').exec(u);
    if (m !== null && m.length > 2) {
      return 'https://' + m[1].toLowerCase() + '/post/' + m[2];
    }
    m = new RegExp(
      '^https?://(?:www\\.)?tumblr\\.com/([a-z0-9-]+)/(?:post/)?([0-9]{5,})', 'i').exec(u);
    if (m !== null && m.length > 2) {
      const b: string = m[1].toLowerCase();
      if (b !== 'dashboard' && b !== 'explore' && b !== 'search' && b !== 'tagged') {
        return 'https://' + b + '.tumblr.com/post/' + m[2];
      }
    }
    return '';
  }

  /** 从帖子链接里取 [blog, postId]；支持子域名、自定义域名、www.tumblr.com/<blog>/<id> */
  private static blogId(url: string): string[] {
    const u: string = url.trim();
    let m: RegExpExecArray | null = new RegExp(
      '^https?://([^/?#]+)/(?:post|video)/([0-9]{5,})', 'i').exec(u);
    if (m !== null && m.length > 2) {
      const host: string = m[1].toLowerCase();
      let name: string = host;
      if (host.endsWith('.tumblr.com')) {
        name = host.substring(0, host.length - 11);
      } else {
        const parts: string[] = host.split('.');
        name = parts.length >= 3 ? parts[parts.length - 2] : parts[0];
      }
      if (name.length > 0 && name !== 'www') {
        return [name, m[2]];
      }
    }
    m = new RegExp(
      '^https?://(?:www\\.)?tumblr\\.com/([a-z0-9-]+)/(?:post/)?([0-9]{5,})', 'i').exec(u);
    if (m !== null && m.length > 2) {
      const b: string = m[1].toLowerCase();
      if (b !== 'dashboard' && b !== 'explore' && b !== 'search' && b !== 'tagged') {
        return [b, m[2]];
      }
    }
    return ['', ''];
  }
}