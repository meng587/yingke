import { MediaItem } from '../model/Types';
import { Http, HttpResp, UA_IOS } from './HttpClient';
import { hilog } from '@kit.PerformanceAnalysisKit';

interface WkDocInfo {
  docTitle?: string;
  totalPageNum?: number;
  freepagenum?: number;
  isPaymentDoc?: number;
  docPrice?: number;
  docType?: number;
  can_dump?: number;
}

interface WkDocInfoResp {
  doc_id?: string;
  md5sum?: string;
  rsign?: string;
  title?: string;
  docInfo?: WkDocInfo;
}

interface WkParag {
  c?: string;
}

interface WkPage {
  parags?: WkParag[];
  page?: number;
}

/**
 * 百度文库：页面 HTML 有安全验证（403），但文档接口和正文接口可匿名访问。
 * getdocinfo 取 md5sum / rsign / 页数，再从 retype/text 拉取全文 JSON。
 */
export class WenkuParser {
  private static readonly REFERER: string = 'https://wenku.baidu.com/';

  static async parse(url: string): Promise<MediaItem | null> {
    let docId: string = WenkuParser.grab(url, '/view/([A-Za-z0-9_-]+)');
    if (docId.length === 0) {
      docId = WenkuParser.grab(url, '[?&]doc_id=([A-Za-z0-9_-]+)');
    }
    if (docId.indexOf('.html') >= 0) {
      docId = docId.substring(0, docId.indexOf('.html'));
    }
    if (docId.length < 6) {
      throw new Error('百度文库链接格式不正确，没有识别到文档 ID');
    }

    const infoUrl: string = 'https://wenku.baidu.com/api/doc/getdocinfo?callback=cb&doc_id=' + docId;
    const infoResp: HttpResp = await Http.getText(infoUrl, UA_IOS, WenkuParser.REFERER, '', 20000);
    if (!infoResp.ok) {
      throw new Error('百度文库文档信息读取失败（HTTP ' + infoResp.code + '），请稍后重试');
    }
    const cbMatch: RegExpExecArray | null = /\/\*\*\/cb\(([\s\S]*)\)\s*$/.exec(infoResp.body);
    if (cbMatch === null || cbMatch.length < 2) {
      throw new Error('百度文库文档信息格式异常，可能已改版');
    }
    let info: WkDocInfoResp;
    try {
      info = JSON.parse(cbMatch[1]) as WkDocInfoResp;
    } catch (e) {
      throw new Error('百度文库文档信息解析失败，可能已改版');
    }
    const di: WkDocInfo = (info.docInfo !== undefined && info.docInfo !== null) ? info.docInfo : {};
    const title: string = WenkuParser.cleanTitle(
      di.docTitle !== undefined && di.docTitle !== null && di.docTitle.length > 0
        ? di.docTitle
        : (info.title !== undefined && info.title !== null ? info.title : '百度文库文档'));
    let pages: number = 1;
    if (di.totalPageNum !== undefined && di.totalPageNum !== null && di.totalPageNum > 0) {
      pages = di.totalPageNum;
    } else if (di.freepagenum !== undefined && di.freepagenum !== null && di.freepagenum > 0) {
      pages = di.freepagenum;
    }
    const md5: string = info.md5sum !== undefined && info.md5sum !== null ? info.md5sum : '';
    const rsign: string = info.rsign !== undefined && info.rsign !== null ? info.rsign : '';
    if (md5.length === 0) {
      throw new Error('该百度文库文档暂无可提取的正文（可能需要登录或会员）');
    }

    const txtUrl: string = 'https://wkretype.bdimg.com/retype/text/' + docId +
      '?rn=' + pages + '&type=txt' + md5 + '&rsign=' + rsign;
    const txtResp: HttpResp = await Http.getText(txtUrl, UA_IOS, WenkuParser.REFERER, '', 30000);
    if (!txtResp.ok) {
      throw new Error('百度文库正文读取失败（HTTP ' + txtResp.code + '），请稍后重试');
    }
    let rawPages: WkPage[];
    try {
      rawPages = JSON.parse(txtResp.body) as WkPage[];
    } catch (e) {
      throw new Error('百度文库正文格式异常，可能需要登录或会员');
    }
    let text: string = '';
    for (let i = 0; i < rawPages.length; i++) {
      const pg: WkPage = rawPages[i];
      if (pg.parags === undefined || pg.parags === null) {
        continue;
      }
      let pageText: string = '';
      for (let j = 0; j < pg.parags.length; j++) {
        const parag: WkParag = pg.parags[j];
        if (parag.c !== undefined && parag.c !== null && parag.c.length > 0) {
          pageText += parag.c;
        }
      }
      if (pageText.length > 0) {
        if (text.length > 0) {
          text += '\n';
        }
        text += pageText;
      }
    }
    text = text.replace(/\\r\\n/g, '\n').replace(/\r\n/g, '\n').replace(/\x0c/g, '\n');
    text = text.replace(/\n\s*\d{1,3}\s*\n/g, '\n');
    text = text.replace(/[ \t]+/g, ' ');
    text = text.replace(/\n{3,}/g, '\n\n').trim();
    if (text.length < 10) {
      throw new Error('该百度文库文档未返回正文，可能需要登录或会员');
    }

    const item: MediaItem = new MediaItem();
    item.platform = 'wenku';
    item.platformName = '百度文库';
    item.title = title;
    item.author = '百度文库';
    item.referer = WenkuParser.REFERER;
    item.noWatermark = true;
    item.textContent = text;
    item.rawHint = '百度文库文档 · 共 ' + pages + ' 页 · 已提取正文 ' + text.length + ' 字';
    hilog.info(0x0000, 'shiyi', 'WENKU ok pages=%{public}d chars=%{public}d', pages, text.length);
    return item;
  }

  private static grab(text: string, pattern: string): string {
    const m: RegExpExecArray | null = new RegExp(pattern).exec(text);
    return (m !== null && m.length > 1) ? m[1] : '';
  }

  private static cleanTitle(raw: string): string {
    let s: string = raw.replace(/\s+/g, ' ').trim();
    s = s.replace(/\.(docx?|pdf|pptx?|xlsx?|txt)$/i, '');
    return s.length > 0 ? s : '百度文库文档';
  }
}