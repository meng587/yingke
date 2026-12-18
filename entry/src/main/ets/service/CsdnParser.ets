import { CollectionPart, MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp, UA_PC } from './HttpClient';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

/* ---------------- CSDN 学院（edu.csdn.net）接口数据结构 ---------------- */

interface CsdnCourseInfo {
  course_name?: string;
  author?: string;
}

interface CsdnLessonItem {
  lesson_id?: number;
  lesson_title?: string;
  is_free_real?: number;
  video_time_text?: string;
}

interface CsdnDirectory {
  lesson_list?: Record<string, CsdnLessonItem[]>;
}

interface CsdnPerm {
  is_can_play?: number;
  no_play_msg?: string;
  buy_type_detail?: string;
}

interface CsdnPlayInfoData {
  course_info?: CsdnCourseInfo;
  directory?: CsdnDirectory;
  permission_info?: CsdnPerm;
}

interface CsdnPlayInfoResp {
  code?: number;
  data?: CsdnPlayInfoData;
}

interface CsdnMaterialInfo {
  playUrl?: string;
  videoId?: number;
  hwVideoId?: string;
}

interface CsdnMaterialData {
  info?: CsdnMaterialInfo;
}

interface CsdnMaterialResp {
  code?: number;
  msg?: string;
  data?: CsdnMaterialData;
}

/**
 * CSDN 学院（edu.csdn.net）原生解析：
 * 目录接口 playInfo 匿名可读；课时播放地址走 bizapi 的 material/info，
 * 需要 x-ca-key / x-ca-nonce / x-ca-signature（HMAC-SHA256）签名。
 * 返回的 m3u8 是标准 HLS + AES-128（KEY 地址带 token，匿名可拿），由 Downloader 解密合并。
 */
export class CsdnParser {
  private static readonly APP_KEY: string = '203866374';
  private static readonly APP_SECRET: string = 'Et9j9OntJ0zNRQvFxZoL4N9Y2uPDsoe4';
  private static readonly ACCEPT: string = 'application/json, text/plain, */*';
  private static readonly UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/144.0.0.0 Safari/537.36';
  private static readonly REFERER: string = 'https://edu.csdn.net/';

  static async parse(url: string, cookie: string): Promise<MediaItem | null> {
    // /learn/<courseId>/<lessonId> 或 /course/detail/<courseId>
    let courseId: string = CsdnParser.grab(url, 'learn/([0-9]+)');
    let lessonId: string = CsdnParser.grab(url, 'learn/[0-9]+/([0-9]+)');
    if (courseId.length === 0) {
      courseId = CsdnParser.grab(url, 'course/(?:detail/)?([0-9]+)');
    }
    if (courseId.length === 0) {
      return null;
    }

    let courseName: string = '';
    const lessons: CsdnLessonItem[] = [];
    let author: string = '';
    const piUrl: string = 'https://edu-core-api.csdn.net/web/lesson/playInfo?courseId=' + courseId;
    const pr: HttpResp = await Http.getText(piUrl, UA_PC, CsdnParser.REFERER, cookie);
    if (pr.ok) {
      try {
        const pj: CsdnPlayInfoResp = JSON.parse(pr.body) as CsdnPlayInfoResp;
        if (pj.data !== undefined && pj.data !== null) {
          const ci: CsdnCourseInfo | undefined = pj.data.course_info;
          if (ci !== undefined && ci !== null) {
            author = ci.author !== undefined && ci.author !== null ? ci.author : '';
            courseName = ci.course_name !== undefined && ci.course_name !== null ? ci.course_name : '';
          }
          const dl: CsdnDirectory | undefined = pj.data.directory;
          if (dl !== undefined && dl !== null && dl.lesson_list !== undefined && dl.lesson_list !== null) {
            const ll: Record<string, CsdnLessonItem[]> = dl.lesson_list;
            const keys: string[] = Object.keys(ll).sort();
            for (let i = 0; i < keys.length; i++) {
              const arr: CsdnLessonItem[] | undefined = ll[keys[i]];
              if (arr !== undefined && arr !== null) {
                for (let j = 0; j < arr.length; j++) {
                  lessons.push(arr[j]);
                }
              }
            }
          }
        }
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'CSDN playInfo parse fail');
      }
    }

    // 没指定课时（课程详情页）时取第一节
    if (lessonId.length === 0 && lessons.length > 0) {
      const id0: number | undefined = lessons[0].lesson_id;
      if (id0 !== undefined && id0 !== null) {
        lessonId = id0 + '';
      }
    }
    if (lessonId.length === 0) {
      return null;
    }

    let lessonTitle: string = '';
    let durationSec: number = 0;
    for (let i = 0; i < lessons.length; i++) {
      const li: CsdnLessonItem = lessons[i];
      if (li.lesson_id !== undefined && li.lesson_id !== null && (li.lesson_id + '') === lessonId) {
        lessonTitle = li.lesson_title !== undefined && li.lesson_title !== null ? li.lesson_title : '';
        durationSec = CsdnParser.parseDur(li.video_time_text !== undefined && li.video_time_text !== null
          ? li.video_time_text : '');
        break;
      }
    }

    const playUrl: string = await CsdnParser.playUrl(courseId, lessonId, cookie);
    if (playUrl.length === 0) {
      throw new Error('该课程需要登录或购买后才能下载，可在「我的」里配置 CSDN Cookie');
    }

    const item = new MediaItem();
    item.platform = 'csdn';
    item.platformName = '课程';
    item.referer = CsdnParser.REFERER;
    item.title = lessonTitle.length > 0 ? lessonTitle : ('CSDN 课程 ' + courseId);
    item.author = author;
    item.durationSec = durationSec;
    item.noWatermark = true;
    item.videoUrl = playUrl;
    item.variants.push(CsdnParser.mkVariant('原画 · HLS', playUrl));
    await CsdnParser.expandHls(playUrl, item, cookie);

    if (lessons.length > 1) {
      const parts: CollectionPart[] = [];
      for (let i = 0; i < lessons.length; i++) {
        const li: CsdnLessonItem = lessons[i];
        if (li.lesson_id === undefined || li.lesson_id === null) {
          continue;
        }
        const p = new CollectionPart();
        p.title = li.lesson_title !== undefined && li.lesson_title !== null ? li.lesson_title : '';
        p.bvid = courseId;
        p.cid = li.lesson_id + '';
        p.durationSec = CsdnParser.parseDur(li.video_time_text !== undefined && li.video_time_text !== null
          ? li.video_time_text : '');
        parts.push(p);
      }
      if (parts.length > 1) {
        item.collection = parts;
        item.collectionTitle = courseName.length > 0 ? courseName : '课程目录';
      }
    }
    return item;
  }

  /** 合集单集解析：按 courseId + lessonId 取 m3u8 */
  static async parseLesson(part: CollectionPart, cookie: string): Promise<MediaItem | null> {
    if (part.bvid.length === 0 || part.cid.length === 0) {
      return null;
    }
    const playUrl: string = await CsdnParser.playUrl(part.bvid, part.cid, cookie);
    if (playUrl.length === 0) {
      return null;
    }
    const item = new MediaItem();
    item.platform = 'csdn';
    item.platformName = '课程';
    item.referer = CsdnParser.REFERER;
    item.title = part.title.length > 0 ? part.title : ('课时 ' + part.cid);
    item.durationSec = part.durationSec;
    item.noWatermark = true;
    item.videoUrl = playUrl;
    item.variants.push(CsdnParser.mkVariant('原画 · HLS', playUrl));
    await CsdnParser.expandHls(playUrl, item, cookie);
    return item;
  }

  /** 展开 HLS 主清单里的多档清晰度（按短边去重降序，最高档沿用原地址，其余带 #ykh= 选流） */
  private static async expandHls(m3u8: string, item: MediaItem, cookie: string): Promise<void> {
    try {
      const mr: HttpResp = await Http.getText(m3u8, UA_PC, CsdnParser.REFERER, cookie);
      if (!mr.ok || mr.body.length === 0) {
        return;
      }
      const heights: number[] = [];
      let pending: string = '';
      const lines: string[] = mr.body.split('\n');
      for (let i = 0; i < lines.length; i++) {
        const ln: string = lines[i].trim();
        if (ln.indexOf('#EXT-X-STREAM-INF') === 0) {
          pending = ln;
        } else if (ln.length > 0 && ln.indexOf('#') !== 0 && pending.length > 0) {
          const resM: RegExp = new RegExp('RESOLUTION=(\\d+)x(\\d+)');
          const mt: RegExpExecArray | null = resM.exec(pending);
          pending = '';
          if (mt !== null) {
            const rw: number = Number.parseInt(mt[1]);
            const rh: number = Number.parseInt(mt[2]);
            const sh: number = rw < rh ? rw : rh;
            if (sh > 0 && heights.indexOf(sh) < 0) {
              heights.push(sh);
            }
          }
        }
      }
      if (heights.length < 2) {
        return;
      }
      heights.sort((a: number, b: number): number => b - a);
      const maxN: number = heights.length;
      const vars: MediaVariant[] = [];
      for (let i = 0; i < maxN; i++) {
        const sh: number = heights[i];
        let nm: string = sh + 'P';
        if (sh >= 2160) {
          nm = '4K 2160P';
        } else if (sh >= 1440) {
          nm = '2K 1440P';
        } else if (sh >= 1080) {
          nm = '1080P';
        } else if (sh >= 720) {
          nm = '720P';
        } else if (sh >= 540) {
          nm = '540P';
        } else if (sh >= 360) {
          nm = '360P';
        }
        const u: string = i === 0 ? m3u8 : (m3u8 + '#ykh=' + sh);
        const mv: MediaVariant = new MediaVariant();
        mv.label = nm + ' · HLS';
        mv.url = u;
        vars.push(mv);
      }
      if (vars.length > 0) {
        item.variants.splice(0, item.variants.length);
        for (let i = 0; i < vars.length; i++) {
          item.variants.push(vars[i]);
        }
        item.videoUrl = vars[0].url;
      }
    } catch (e) {
    }
  }

  /** 调 bizapi material/info 取课时 m3u8，失败返回空串 */
  private static async playUrl(courseId: string, lessonId: string, cookie: string): Promise<string> {
    try {
      const q: string = 'cId=' + courseId + '&courseId=' + courseId + '&isFree=2&isMember=2&materialId=' +
        lessonId + '&playerVersion=2';
      const uri: string = '/edu-academy-web/v1/material/info?' + q;
      const nonce: string = await CsdnParser.nonce();
      const sig: string = await CsdnParser.sign(uri, nonce);
      const headers: Record<string, string> = {
        'Accept': CsdnParser.ACCEPT,
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'User-Agent': CsdnParser.UA,
        'Referer': CsdnParser.REFERER,
        'x-ca-key': CsdnParser.APP_KEY,
        'x-ca-nonce': nonce,
        'x-ca-signature': sig,
        'x-ca-signature-headers': 'x-ca-key,x-ca-nonce'
      };
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const r: HttpResp = await Http.getTextH('https://bizapi.csdn.net' + uri, headers);
      if (!r.ok) {
        hilog.warn(0x0000, 'shiyi', 'CSDN material http=%{public}d', r.code);
        return '';
      }
      const mj: CsdnMaterialResp = JSON.parse(r.body) as CsdnMaterialResp;
      if (mj.data === undefined || mj.data === null || mj.data.info === undefined || mj.data.info === null) {
        return '';
      }
      const u: string | undefined = mj.data.info.playUrl;
      return u !== undefined && u !== null ? u : '';
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'CSDN material err');
      return '';
    }
  }

  /** X-Ca-Signature：HMAC-SHA256(appSecret, 规范串) 的 base64 */
  private static async sign(uri: string, nonce: string): Promise<string> {
    const enc: util.TextEncoder = new util.TextEncoder();
    const keyGen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('HMAC');
    const symKey: cryptoFramework.SymKey = await keyGen.convertKey({ data: enc.encodeInto(CsdnParser.APP_SECRET) });
    const mac: cryptoFramework.Mac = cryptoFramework.createMac('SHA256');
    await mac.init(symKey);
    const msg: string = 'GET\n' + CsdnParser.ACCEPT + '\n\n\n\n' +
      'x-ca-key:' + CsdnParser.APP_KEY + '\n' +
      'x-ca-nonce:' + nonce + '\n' + uri;
    await mac.update({ data: enc.encodeInto(msg) });
    const out: cryptoFramework.DataBlob = await mac.doFinal();
    const b64: util.Base64Helper = new util.Base64Helper();
    return b64.encodeToStringSync(out.data);
  }

  private static async nonce(): Promise<string> {
    const rnd: cryptoFramework.Random = cryptoFramework.createRandom();
    const d: cryptoFramework.DataBlob = rnd.generateRandomSync(16);
    let s: string = '';
    for (let i = 0; i < d.data.length; i++) {
      const h: string = d.data[i].toString(16);
      s += h.length < 2 ? ('0' + h) : h;
    }
    return s;
  }

  private static parseDur(t: string): number {
    const ps: string[] = t.split(':');
    let sec: number = 0;
    for (let i = 0; i < ps.length; i++) {
      const n: number = Number.parseInt(ps[i]);
      if (!Number.isNaN(n)) {
        sec = sec * 60 + n;
      }
    }
    return sec;
  }

  private static grab(text: string, pattern: string): string {
    const m: RegExpExecArray | null = new RegExp(pattern).exec(text);
    return m !== null && m.length > 1 ? m[1] : '';
  }

  private static mkVariant(label: string, url: string): MediaVariant {
    const v = new MediaVariant();
    v.label = label;
    v.url = url;
    return v;
  }
}