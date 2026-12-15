import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export const UA_IOS: string =
  'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 ' +
  '(KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

export const UA_ANDROID: string =
  'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/120.0.0.0 Mobile Safari/537.36';

export const UA_PC: string =
  'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) ' +
  'Chrome/126.0.0.0 Safari/537.36';

export class HttpResp {
  code: number = 0;
  body: string = '';
  ok: boolean = false;
}

export class BufResp {
  code: number = 0;
  buf: ArrayBuffer = new ArrayBuffer(0);
  ok: boolean = false;
}

export class Http {

  /**
   * 流式下载，支持断点续传：文件已存在时用 Range: bytes=已下载- 续拉，直接写进原文件。
   * 返回空串表示成功，否则为错误描述。onProgress(receivedTotal, totalAll)。
   */
  /** 诊断用：取一次响应码与 body 片段（不落盘） */
  static async diag(url: string, ua: string, referer: string, cookie: string = ''): Promise<string> {
    const c = http.createHttp();
    const headers: Record<string, string> = { 'User-Agent': ua, 'Accept': '*/*' };
    if (referer.length > 0) {
      headers['Referer'] = referer;
    }
    if (cookie.length > 0) {
      headers['Cookie'] = cookie;
    }
    let out: string = '';
    try {
      const r: http.HttpResponse = await c.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        connectTimeout: 10000,
        readTimeout: 20000,
        usingCache: false,
        expectDataType: http.HttpDataType.STRING
      });
      let body: string = '';
      if (typeof r.result === 'string') {
        body = (r.result as string).substring(0, 300);
      }
      out = 'code=' + r.responseCode + ' ' + body;
    } catch (e) {
      out = 'diagErr ' + JSON.stringify(e);
    }
    c.destroy();
    return out;
  }

  static async downloadResume(url: string, path: string, ua: string, referer: string,
                              onProgress: (received: number, total: number) => void): Promise<string> {
    let start: number = 0;
    try {
      if (fs.accessSync(path)) {
        start = fs.statSync(path).size;
      }
    } catch (e) {
      start = 0;
    }

    const client = http.createHttp();
    let file: fs.File | null = null;
    let errMsg: string = '';
    const headers: Record<string, string> = {
      'User-Agent': ua,
      'Accept': '*/*'
    };
    if (referer.length > 0) {
      headers['Referer'] = referer;
    }
    if (start > 0) {
      headers['Range'] = 'bytes=' + start + '-';
    }

    const opts: http.HttpRequestOptions = {
      method: http.RequestMethod.GET,
      header: headers,
      connectTimeout: 15000,
      readTimeout: 120000,
      usingCache: false
    };

    let totalAll: number = start;
    let written: number = 0;

    const p: Promise<string> = new Promise<string>((resolve: (s: string) => void) => {
      try {
        file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.APPEND);
      } catch (e) {
        client.destroy();
        resolve('打开文件失败');
        return;
      }
      const fh: fs.File = file as fs.File;
      const fd: number = fh.fd;

      client.on('headersReceive', (h: Object) => {
        const hd: Record<string, string> = h as Record<string, string>;
        const keys: string[] = Object.keys(hd);
        for (let i = 0; i < keys.length; i++) {
          const k: string = keys[i].toLowerCase();
          const v: string = hd[keys[i]];
          if (k === 'content-range') {
            const slash: number = v.lastIndexOf('/');
            if (slash >= 0) {
              const n: number = Number.parseInt(v.substring(slash + 1).trim());
              if (!Number.isNaN(n) && n > 0) {
                totalAll = n;
              }
            }
          } else if (k === 'content-length' && totalAll === start) {
            const n: number = Number.parseInt(v.trim());
            if (!Number.isNaN(n) && n > 0) {
              totalAll = start + n;
            }
          }
        }
      });

      client.on('dataReceive', (data: ArrayBuffer) => {
        try {
          fs.writeSync(fd, data);
          written += data.byteLength;
          onProgress(start + written, totalAll);
        } catch (e) {
          errMsg = '写入失败';
        }
      });

      let done: boolean = false;
      let ended: boolean = false;
      let codeGot: boolean = false;
      let codeNow: number = 0;
      const finish = (code: number): void => {
        if (done) {
          return;
        }
        done = true;
        client.destroy();
        if (code > 0 && (code < 200 || code >= 300)) {
          resolve('HTTP ' + code);
          return;
        }
        if (errMsg.length > 0) {
          resolve(errMsg);
          return;
        }
        if (written + start === 0) {
          resolve('空响应');
          return;
        }
        if (totalAll > 0 && written + start < totalAll) {
          resolve('下载未完成');
          return;
        }
        resolve('');
      };

      client.on('dataEnd', () => {
        try {
          fs.closeSync(fd);
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'close file failed');
        }
        ended = true;
        if (codeGot) {
          finish(codeNow);
        }
      });

      client.requestInStream(url, opts).then((code: number) => {
        codeGot = true;
        codeNow = code;
        // 服务器忽略 Range 返回 200：说明是从头发的，需要清掉旧内容重写
        if (code === 200 && start > 0) {
          hilog.warn(0x0000, 'shiyi', 'resume not supported, restart');
        }
        if (ended) {
          finish(code);
        } else {
          // 状态码已知：401/403 之类不必等 body
          if (code < 200 || code >= 300) {
            finish(code);
          }
        }
      }).catch((e: Error) => {
        try {
          fs.closeSync(fd);
        } catch (e2) {
          hilog.warn(0x0000, 'shiyi', 'close file failed');
        }
        done = true;
        client.destroy();
        resolve('请求失败: ' + JSON.stringify(e));
      });
    });
    return p;
  }

  /**
   * 探一个直链的总字节数：用 Range: bytes=0-0 拿 Content-Range 的总长，
   * 服务端不支持 Range 时退回 Content-Length。失败返回 0。
   */
  static async probeSize(url: string, ua: string, referer: string, cookie: string): Promise<number> {
    const client = http.createHttp();
    let size: number = 0;
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Range': 'bytes=0-0',
        'Accept': '*/*'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 8000,
        usingCache: false
      };
      const resp = await client.request(url, options);
      const hd: Record<string, string> = resp.header as Record<string, string>;
      const keys: string[] = Object.keys(hd);
      for (let i = 0; i < keys.length; i++) {
        const k: string = keys[i].toLowerCase();
        const v: string = hd[keys[i]];
        if (k === 'content-range') {
          const slash: number = v.lastIndexOf('/');
          if (slash >= 0) {
            const total: number = Number.parseInt(v.substring(slash + 1).trim());
            if (!Number.isNaN(total) && total > 0) {
              size = total;
            }
          }
        } else if (k === 'content-length' && size === 0) {
          const n: number = Number.parseInt(v.trim());
          if (!Number.isNaN(n) && n > 0) {
            size = n;
          }
        }
      }
    } catch (e) {
      size = 0;
    } finally {
      client.destroy();
    }
    return size;
  }

  /** 按指定 Range 取一段二进制，失败返回空 buffer */
  private static async fetchRange(url: string, ua: string, referer: string, cookie: string,
                                  range: string): Promise<ArrayBuffer> {
    const client = http.createHttp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Range': range,
        'Accept': '*/*'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const resp = await client.request(url, {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 8000,
        readTimeout: 15000,
        usingCache: false
      });
      if (resp.result instanceof ArrayBuffer) {
        return resp.result as ArrayBuffer;
      }
      return new ArrayBuffer(0);
    } catch (e) {
      return new ArrayBuffer(0);
    } finally {
      client.destroy();
    }
  }

  /**
   * 在 MP4 字节里扫 tkhd 盒子，读出视频轨的编码宽高（16.16 定点数），返回 "宽×高"。
   * 音频轨宽高为 0 会被跳过；取不到返回空串。
   */
  private static dimsFromMp4(buf: ArrayBuffer): string {
    const u8 = new Uint8Array(buf);
    const n: number = u8.length;
    const tag = [0x74, 0x6B, 0x68, 0x64]; // 'tkhd'
    for (let i = 0; i + 96 <= n; i++) {
      if (u8[i] !== tag[0] || u8[i + 1] !== tag[1] || u8[i + 2] !== tag[2] || u8[i + 3] !== tag[3]) {
        continue;
      }
      // i 指向 'tkhd' 后的 4 字节是 version+flags
      const body: number = i + 4;
      const version: number = u8[body];
      // v0: 4+20=24；v1: 4+32=36，再各自跨过 8+2+2+2+2+36 到宽高
      const base: number = version === 1 ? body + 36 + 52 : body + 24 + 52;
      if (base + 8 > n) {
        continue;
      }
      const w: number = ((u8[base] << 24) | (u8[base + 1] << 16) | (u8[base + 2] << 8) | u8[base + 3]) >>> 16;
      const h: number = ((u8[base + 4] << 24) | (u8[base + 5] << 16) | (u8[base + 6] << 8) |
        u8[base + 7]) >>> 16;
      if (w > 0 && h > 0 && w <= 8000 && h <= 8000) {
        return w + '×' + h;
      }
    }
    return '';
  }

  /**
   * 探视频直链的分辨率：先取头部 256KB 找 moov，找不到再取尾部 256KB（moov 常在文件尾）。
   * 拿到返回 "544×960"，拿不到返回空串。
   */
  static async probeDims(url: string, ua: string, referer: string, cookie: string): Promise<string> {
    const head: ArrayBuffer = await Http.fetchRange(url, ua, referer, cookie, 'bytes=0-262143');
    let d: string = Http.dimsFromMp4(head);
    if (d.length > 0) {
      return d;
    }
    const tail: ArrayBuffer = await Http.fetchRange(url, ua, referer, cookie, 'bytes=-262144');
    d = Http.dimsFromMp4(tail);
    return d;
  }

  /**
   * 发起一次 GET 请求，返回文本。http 模块会自动跟随 302，所以短链最终页面可以直接解析。
   */
  static async getText(url: string, ua: string, referer: string, cookie: string,
                       timeoutMs: number = 20000): Promise<HttpResp> {
    const client = http.createHttp();
    const out = new HttpResp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Accept': 'text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: timeoutMs,
        usingCache: false
      };
      const resp = await client.request(url, options);
      out.code = resp.responseCode;
      const raw: string | Object | ArrayBuffer = resp.result;
      if (typeof raw === 'string') {
        out.body = raw;
      }
      out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
    } finally {
      client.destroy();
    }
    return out;
  }

  /** 取二进制（HLS 分片用） */
  static async getBuf(url: string, ua: string, referer: string, cookie: string,
                      timeoutMs: number = 30000): Promise<BufResp> {
    const client = http.createHttp();
    const out = new BufResp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Accept': '*/*'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: headers,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: timeoutMs,
        usingCache: false
      };
      const resp = await client.request(url, options);
      out.code = resp.responseCode;
      const raw: string | Object | ArrayBuffer = resp.result;
      if (raw instanceof ArrayBuffer) {
        out.buf = raw;
        out.ok = out.code >= 200 && out.code < 400 && raw.byteLength > 0;
      }
    } finally {
      client.destroy();
    }
    return out;
  }

  /** 带自定义请求头的 POST（InnerTube 用） */
  static async postJsonH(url: string, body: string, headers: Record<string, string>): Promise<HttpResp> {
    const client = http.createHttp();
    const out = new HttpResp();
    try {
      const h: Record<string, string> = headers;
      h['Content-Type'] = 'application/json';
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: h,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000
      };
      const resp = await client.request(url, options);
      out.code = resp.responseCode;
      const raw: string | Object | ArrayBuffer = resp.result;
      if (typeof raw === 'string') {
        out.body = raw;
      }
      out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
    } finally {
      client.destroy();
    }
    return out;
  }

  static async getJson(url: string, ua: string, referer: string, cookie: string): Promise<HttpResp> {
    return Http.getText(url, ua, referer, cookie);
  }

  /**
   * 发送 POST（自定义解析接口常用）
   */
  static async postJson(url: string, body: string, ua: string, referer: string,
                        cookie: string): Promise<HttpResp> {
    const client = http.createHttp();
    const out = new HttpResp();
    try {
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Content-Type': 'application/json',
        'Accept': 'application/json'
      };
      if (referer.length > 0) {
        headers['Referer'] = referer;
      }
      if (cookie.length > 0) {
        headers['Cookie'] = cookie;
      }
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.POST,
        header: headers,
        extraData: body,
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 30000
      };
      const resp = await client.request(url, options);
      out.code = resp.responseCode;
      const raw: string | Object | ArrayBuffer = resp.result;
      if (typeof raw === 'string') {
        out.body = raw;
      }
      out.ok = out.code >= 200 && out.code < 400 && out.body.length > 0;
    } finally {
      client.destroy();
    }
    return out;
  }
}
