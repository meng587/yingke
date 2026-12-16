import { MediaItem, MediaVariant } from '../model/Types';
import { Http, HttpResp, UA_IOS } from './HttpClient';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';


/* ---------------- 西瓜 m 站 _SSR_DATA 数据结构（只声明用得到的字段） ---------------- */

interface XgMediaUser {
  screen_name?: string;
  avatar_url?: string;
}

interface XgResultRaw {
  title?: string;
  url?: string;
  cover_image_url?: string;
  duration?: number;
  gid?: string;
  item_status?: number;
  media_user?: XgMediaUser;
  definition?: string[];
}

interface XgVideoDataRaw {
  result?: XgResultRaw;
}

interface XgDetailRaw {
  videoData?: XgVideoDataRaw;
}

interface XgStoreStateRaw {
  detail?: XgDetailRaw;
}

interface XgDataRaw {
  storeState?: XgStoreStateRaw;
}

interface XgSsrRaw {
  data?: XgDataRaw;
}

/**
 * 中视频（西瓜）原生解析：
 * m 站页面匿名可读，_SSR_DATA 里的 result.url 是加密 blob——
 * 反转字符串 → base64 解码得 OpenSSL Salted__ 格式 →
 * 口令 xigua.fe.web_mobile 走 EVP_BytesToKey(MD5) 派生 key/iv →
 * AES-256-CBC 解出带签名 mp4 直链。全程无需页面执行。
 */
export class XiguaParser {

  private static readonly XG_PASS: string = 'xigua.fe.web_mobile';

  static async parse(url: string, cookie: string = ''): Promise<MediaItem | null> {
    // 取 15 位以上数字作视频 id，统一转 m 站详情页
    const m: RegExpExecArray | null = new RegExp('[0-9]{15,}').exec(url);
    const gid: string = m !== null && m.length > 0 ? m[0] : '';
    if (gid.length === 0) {
      return null;
    }
    const target: string = 'https://m.ixigua.com/video/' + gid + '/';
    const resp: HttpResp = await Http.getText(target, UA_IOS, 'https://m.ixigua.com/', cookie);
    if (!resp.ok) {
      hilog.info(0x0000, 'shiyi', 'XGN http code=%{public}d len=%{public}d', resp.code, resp.body.length);
      return null;
    }
    const result: XgResultRaw | null = XiguaParser.ssrResult(resp.body);
    if (result === null) {
      hilog.info(0x0000, 'shiyi', 'XGN ssr miss len=%{public}d', resp.body.length);
      return null;
    }
    const blob: string = result.url !== undefined && result.url !== null ? result.url : '';
    if (blob.length < 50) {
      hilog.info(0x0000, 'shiyi', 'XGN url empty blobLen=%{public}d', blob.length);
      return null;
    }
    const direct: string = await XiguaParser.decryptXgUrl(blob);
    if (direct.length < 10 || direct.indexOf('http') !== 0) {
      hilog.info(0x0000, 'shiyi', 'XGN decrypt fail blobLen=%{public}d', blob.length);
      return null;
    }
    hilog.info(0x0000, 'shiyi', 'XGN ok url len=%{public}d', direct.length);

    const item: MediaItem = new MediaItem();
    item.platform = 'xigua';
    item.platformName = '中视频';
    item.referer = 'https://m.ixigua.com/';
    let t: string = result.title !== undefined && result.title !== null ? result.title : '';
    if (t.length > 40) {
      t = t.substring(0, 40);
    }
    item.title = t;
    if (result.media_user !== undefined && result.media_user !== null) {
      item.author = result.media_user.screen_name !== undefined && result.media_user.screen_name !== null
        ? result.media_user.screen_name : '';
    }
    item.cover = result.cover_image_url !== undefined && result.cover_image_url !== null
      ? result.cover_image_url : '';
    if (result.duration !== undefined && result.duration !== null && result.duration > 0) {
      item.durationSec = Math.round(result.duration);
    }
    const defs: string[] = result.definition !== undefined && result.definition !== null
      ? result.definition : [];
    const mv: MediaVariant = new MediaVariant();
    mv.label = defs.length > 0 && defs[0].length > 0 ? (defs[0] + ' · 西瓜视频') : '视频直链';
    mv.url = direct;
    item.variants.push(mv);
    item.videoUrl = direct;
    item.noWatermark = true;
    return item;
  }

  /** 从页面里定位 _SSR_DATA 并取 videoData.result */
  private static ssrResult(body: string): XgResultRaw | null {
    const mark: string = '_SSR_DATA';
    const mi: number = body.indexOf(mark);
    if (mi < 0) {
      return null;
    }
    const s: number = body.indexOf('{', mi);
    if (s < 0) {
      return null;
    }
    let e: number = body.indexOf('</script>', s);
    if (e < 0) {
      e = body.length;
    }
    let txt: string = body.substring(s, e).trim();
    if (txt.length < 10) {
      return null;
    }
    if (txt.endsWith(';')) {
      txt = txt.substring(0, txt.length - 1);
    }
    let ssr: XgSsrRaw = {};
    try {
      ssr = JSON.parse(txt) as XgSsrRaw;
    } catch (err) {
      return null;
    }
    const data: XgDataRaw | undefined = ssr.data;
    if (data === undefined || data === null) {
      return null;
    }
    const st: XgStoreStateRaw | undefined = data.storeState;
    if (st === undefined || st === null) {
      return null;
    }
    const dt: XgDetailRaw | undefined = st.detail;
    if (dt === undefined || dt === null) {
      return null;
    }
    const vd: XgVideoDataRaw | undefined = dt.videoData;
    if (vd === undefined || vd === null) {
      return null;
    }
    const r: XgResultRaw | undefined = vd.result;
    if (r === undefined || r === null) {
      return null;
    }
    return r;
  }

  /**
   * 解密 result.url blob：
   * 反转 → base64 → Salted__ + 8 字节盐 + 密文 → EVP_BytesToKey(MD5, 口令, 盐) → AES-256-CBC。
   * 失败返回空串。
   */
  static async decryptXgUrl(blob: string): Promise<string> {
    try {
      const rev: string = blob.split('').reverse().join('');
      const b64: util.Base64Helper = new util.Base64Helper();
      const raw: Uint8Array = b64.decodeSync(rev);
      hilog.info(0x0000, 'shiyi', 'XGN dec raw=%{public}d', raw.length);
      if (raw.length < 32 || raw.length % 16 !== 0) {
        return '';
      }
      let magic: string = '';
      for (let i = 0; i < 8; i++) {
        magic += String.fromCharCode(raw[i]);
      }
      if (magic !== 'Salted__') {
        return '';
      }
      const salt: Uint8Array = raw.slice(8, 16);
      const ct: Uint8Array = raw.slice(16);
      const ki: Uint8Array = await XiguaParser.evpKeyIv(XiguaParser.XG_PASS, salt);
      hilog.info(0x0000, 'shiyi', 'XGN dec ki=%{public}d', ki.length);
      if (ki.length < 48) {
        return '';
      }
      const key: Uint8Array = ki.slice(0, 32);
      const iv: Uint8Array = ki.slice(32, 48);

      const keyGen: cryptoFramework.SymKeyGenerator = cryptoFramework.createSymKeyGenerator('AES256');
      const symKey: cryptoFramework.SymKey = await keyGen.convertKey({ data: key });
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('AES256|CBC|PKCS7');
      const ivSpec: cryptoFramework.IvParamsSpec = {
        algName: 'IvParamsSpec',
        iv: { data: iv }
      };
      await cipher.init(cryptoFramework.CryptoMode.DECRYPT_MODE, symKey, ivSpec);
      const out: cryptoFramework.DataBlob = await cipher.doFinal({ data: ct });
      hilog.info(0x0000, 'shiyi', 'XGN dec out=%{public}d', out.data.length);
      const dec: util.TextDecoder = util.TextDecoder.create('utf-8');
      const plain: string = dec.decodeToString(out.data);
      return plain.trim();
    } catch (e) {
      hilog.info(0x0000, 'shiyi', 'XGN decrypt err %{public}s', JSON.stringify(e));
      return '';
    }
  }

  /** OpenSSL EVP_BytesToKey：MD5 迭代派生 32 字节 key + 16 字节 iv（共 48 字节） */
  private static async evpKeyIv(pass: string, salt: Uint8Array): Promise<Uint8Array> {
    const enc: util.TextEncoder = new util.TextEncoder();
    const passBytes: Uint8Array = enc.encodeInto(pass);
    let d: Uint8Array = new Uint8Array(0);
    let prev: Uint8Array = new Uint8Array(0);
    while (d.length < 48) {
      prev = await XiguaParser.md5(prev, passBytes, salt);
      d = XiguaParser.concatBytes(d, prev);
    }
    return d;
  }

  /** 空段跳过：cryptoFramework 对空 Uint8Array 会抛错，EVP 首轮 prev 为空 */
  private static async md5(a: Uint8Array, b: Uint8Array, c: Uint8Array): Promise<Uint8Array> {
    const md: cryptoFramework.Md = cryptoFramework.createMd('MD5');
    if (a.length > 0) {
      await md.update({ data: a });
    }
    await md.update({ data: b });
    await md.update({ data: c });
    const digest: cryptoFramework.DataBlob = await md.digest();
    return digest.data;
  }

  private static concatBytes(a: Uint8Array, b: Uint8Array): Uint8Array {
    const out: Uint8Array = new Uint8Array(a.length + b.length);
    out.set(a, 0);
    out.set(b, a.length);
    return out;
  }
}
