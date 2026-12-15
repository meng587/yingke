import { hilog } from '@kit.PerformanceAnalysisKit';
import { Http, UA_PC } from './HttpClient';

/**
 * 纯 HTTP 调 InnerTube 拿 YouTube HLS 清单。
 * 不走 WebView，绕开 WebView（Chromium 网络栈）在代理下的 QUIC / 连接重置问题。
 * 返回与页面 JS 一致的 JSON 文本：{"st":"OK","t":..,"by":..,"th":..,"dur":..,"hls":..}
 */
export class YtNative {
  private static tag(html: string, key: string): string {
    const m: RegExpMatchArray | null = html.match(new RegExp('"' + key + '":"([^"]*)"'));
    return m !== null && m.length > 1 ? m[1] : '';
  }

  private static esc(s: string): string {
    return s.replace(/\\/g, '\\\\').replace(/"/g, '\\"');
  }

  private static hlsOf(body: string): string {
    const m: RegExpMatchArray | null = body.match(/"hlsManifestUrl":"([^"]+)"/);
    if (m === null || m.length < 2) {
      return '';
    }
    return m[1].split('\\u0026').join('&').split('\\/').join('/');
  }

  /** 解析主清单，返回各档 [{"w":..,"h":..,"bw":..,"c":"..","u":"..","a":".."}] */
  private static async listVariants(master: string): Promise<string> {
    const mp = await Http.getText(master, UA_PC, 'https://www.youtube.com/', '', 20000);
    hilog.info(0x0000, 'shiyi', 'YT native master code=%{public}d len=%{public}d',
      mp.code, mp.body.length);
    if (!mp.ok || mp.body.length === 0) {
      return '';
    }
    const aud: Map<string, string> = new Map();
    const audDef: Map<string, string> = new Map();
    const out: string[] = [];
    const ls: string[] = mp.body.split('\n');
    let cur: Record<string, string> | null = null;
    for (let i = 0; i < ls.length; i++) {
      const ln: string = ls[i].trim();
      if (ln.length === 0) {
        continue;
      }
      if (ln.indexOf('#EXT-X-MEDIA') === 0 && YtNative.attr(ln, 'TYPE') === 'AUDIO') {
        const g: string = YtNative.attr(ln, 'GROUP-ID');
        const u: string = YtNative.attr(ln, 'URI');
        if (g.length > 0 && u.length > 10) {
          if (!aud.has(g)) {
            aud.set(g, u);
          }
          if (YtNative.attr(ln, 'DEFAULT') === 'YES' && !audDef.has(g)) {
            audDef.set(g, u);
          }
        }
        continue;
      }
      if (ln.indexOf('#EXT-X-STREAM-INF') === 0) {
        const o: Record<string, string> = {};
        o['res'] = YtNative.attr(ln, 'RESOLUTION');
        o['bw'] = YtNative.attr(ln, 'BANDWIDTH');
        o['co'] = YtNative.attr(ln, 'CODECS');
        o['grp'] = YtNative.attr(ln, 'AUDIO');
        cur = o;
        continue;
      }
      if (ln.indexOf('#') === 0) {
        continue;
      }
      if (cur !== null) {
        const res: string = cur['res'];
        let w: number = 0;
        let h: number = 0;
        const xp: number = res.indexOf('x');
        if (xp > 0) {
          w = Number.parseInt(res.substring(0, xp));
          h = Number.parseInt(res.substring(xp + 1));
          if (Number.isNaN(w) || Number.isNaN(h)) {
            w = 0;
            h = 0;
          }
        }
        const bw: number = Number.parseInt(cur['bw']);
        const grp: string = cur['grp'];
        let au: string = '';
        if (grp.length > 0) {
          au = audDef.has(grp) ? (audDef.get(grp) as string)
            : (aud.has(grp) ? (aud.get(grp) as string) : '');
        }
        if (w > 0 && h > 0) {
          out.push('{"w":' + w + ',"h":' + h + ',"bw":' + (Number.isNaN(bw) ? 0 : bw) +
            ',"c":"' + YtNative.esc(cur['co']) + '","u":"' + YtNative.esc(ln) +
            '","a":"' + YtNative.esc(au) + '"}');
        }
        cur = null;
      }
    }
    hilog.info(0x0000, 'shiyi', 'YT native variants=%{public}d', out.length);
    return out.join(',');
  }

  /** 取 m3u8 属性值（带引号/裸值都支持） */
  private static attr(line: string, key: string): string {
    const i: number = line.indexOf(key + '=');
    if (i < 0) {
      return '';
    }
    let v: string = line.substring(i + key.length + 1).trim();
    if (v.indexOf('"') === 0) {
      v = v.substring(1);
      const e: number = v.indexOf('"');
      if (e >= 0) {
        v = v.substring(0, e);
      }
    } else {
      const c: number = v.indexOf(',');
      if (c >= 0) {
        v = v.substring(0, c);
      }
    }
    return v.trim();
  }

  /** 成功返回 JSON 文本，失败返回空串 */
  static async resolve(link: string, stop: (() => boolean) | null = null): Promise<string> {
    // 支持 watch?v=、youtu.be/ID、/shorts/、/embed/、/live/ 这几种形态
    const im: RegExpMatchArray | null =
      link.match(/(?:[?&]v=|youtu\.be\/|\/shorts\/|\/embed\/|\/live\/)([A-Za-z0-9_-]{11})/);
    if (im === null) {
      return '';
    }
    const vid: string = im[1];
    const pageUrl: string = 'https://www.youtube.com/watch?v=' + vid + '&hl=en';
    const rp = await Http.getText(pageUrl, UA_PC, 'https://www.youtube.com/', '', 25000);
    hilog.info(0x0000, 'shiyi', 'YT native page code=%{public}d len=%{public}d',
      rp.code, rp.body.length);
    const html: string = rp.ok ? rp.body : '';
    const stm: RegExpMatchArray | null = html.match(/"STS":(\d+)/);
    const sts: number = stm !== null && stm.length > 1 ? Number(stm[1]) : 0;
    const key: string = YtNative.tag(html, 'INNERTUBE_API_KEY');
    const vis: string = YtNative.tag(html, 'VISITOR_DATA');
    hilog.info(0x0000, 'shiyi', 'YT native sts=%{public}d key=%{public}d vis=%{public}d',
      sts, key.length, vis.length);
    let title: string = '';
    let author: string = '';
    let thumb: string = '';
    const oe = await Http.getText(
      'https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D' + vid + '&format=json',
      UA_PC, 'https://www.youtube.com/', '', 15000);
    if (oe.ok) {
      title = YtNative.tag(oe.body, 'title');
      author = YtNative.tag(oe.body, 'author_name');
      thumb = YtNative.tag(oe.body, 'thumbnail_url');
    }
    if (title.length === 0) {
      title = YtNative.tag(html, 'title');
    }
    const api: string = 'https://www.youtube.com/youtubei/v1/player?key=' +
      (key.length > 10 ? key : 'AIzaSyAO_FJ2SlqU8Q4STEHLGCilw_Y9_11qcW8') + '&prettyPrint=false';
    const uaVis: string = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) ' +
      'Version/26.0 Safari/605.1.15,gzip(gfe)';
    const names: string[] = ['VISIONOS', 'WEB', 'IOS'];
    const vers: string[] = ['1.02', '2.20260708.00.00', '21.26.4'];
    const ids: string[] = ['101', '1', '5'];
    const extras: string[] = [
      ',"deviceMake":"Apple","deviceModel":"RealityDevice17,1","osName":"visionOS","osVersion":"26.5.23O471"',
      '',
      ',"deviceMake":"Apple","deviceModel":"iPhone16,2","osName":"iPhone","osVersion":"18.5.0.22F76"'
    ];
    let hls: string = '';
    let dur: number = 0;
    for (let i = 0; i < names.length; i++) {
      if (stop !== null && stop()) {
        return '';
      }
      const cv: string = vers[i];
      const body: string = '{"context":{"client":{"clientName":"' + names[i] + '","clientVersion":"' + cv +
        '","hl":"en","gl":"US"' + (vis.length > 10 ? ',"visitorData":"' + vis + '"' : '') + extras[i] +
        '}},"videoId":"' + vid + '","contentCheckOk":true,"racyCheckOk":true,' +
        '"playbackContext":{"contentPlaybackContext":{"html5Preference":"HTML5_PREF_WANTS","signatureTimestamp":' +
        sts + '}}}';
      const hdrs: Record<string, string> = {
        'User-Agent': uaVis,
        'X-Youtube-Client-Name': ids[i],
        'X-Youtube-Client-Version': cv,
        'Origin': 'https://www.youtube.com',
        'Referer': 'https://www.youtube.com/',
        'Accept': 'application/json'
      };
      if (vis.length > 10) {
        hdrs['X-Goog-Visitor-Id'] = vis;
      }
      const rr = await Http.postJsonH(api, body, hdrs);
      const one: string = rr.ok ? YtNative.hlsOf(rr.body) : '';
      hilog.info(0x0000, 'shiyi', 'YT native %{public}s:%{public}d:HLS%{public}d',
        names[i], rr.code, one.length);
      if (one.length > 20) {
        hls = one;
        const dm: RegExpMatchArray | null = rr.body.match(/"lengthSeconds":"(\d+)"/);
        dur = dm !== null && dm.length > 1 ? Number(dm[1]) : 0;
        break;
      }
    }
    if (hls.length < 20) {
      return '';
    }
    hilog.info(0x0000, 'shiyi', 'YT native hls ok len=%{public}d', hls.length);
    const vars: string = await YtNative.listVariants(hls);
    return '{"st":"OK","t":"' + YtNative.esc(title) + '","by":"' + YtNative.esc(author) +
      '","th":"' + YtNative.esc(thumb) + '","dur":' + dur + ',"hls":"' + YtNative.esc(hls) +
      '","hlsv":[' + vars + ']}';
  }
}
