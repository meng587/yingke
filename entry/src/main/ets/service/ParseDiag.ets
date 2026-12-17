/** 单条解析诊断记录：只保留最近若干条，方便排查是接口改版、登录失效还是网络问题 */
export class DiagEntry {
  at: number = 0;
  platform: string = '';
  strategy: string = '';
  ok: boolean = false;
  ms: number = 0;
  err: string = '';
  host: string = '';
}

export class ParseDiag {
  private static readonly MAX: number = 30;
  private static list: DiagEntry[] = [];

  static load(raw: string): void {
    ParseDiag.list = [];
    try {
      if (raw === undefined || raw === null || raw.length <= 2) {
        return;
      }
      const arr: DiagEntry[] = JSON.parse(raw) as DiagEntry[];
      if (arr === null || arr === undefined) {
        return;
      }
      for (let i = 0; i < arr.length; i++) {
        if (arr[i] !== null && arr[i] !== undefined) {
          ParseDiag.list.push(arr[i]);
        }
      }
    } catch (e) {
      ParseDiag.list = [];
    }
  }

  static dump(): string {
    return JSON.stringify(ParseDiag.list);
  }

  static add(platform: string, strategy: string, ok: boolean, ms: number, err: string, link: string): void {
    const e: DiagEntry = new DiagEntry();
    e.at = Date.now();
    e.platform = platform;
    e.strategy = strategy;
    e.ok = ok;
    e.ms = ms;
    let host: string = '';
    try {
      const p: number = link.indexOf('://');
      const rest: string = p >= 0 ? link.substring(p + 3) : link;
      const slash: number = rest.indexOf('/');
      host = slash >= 0 ? rest.substring(0, slash) : rest;
      if (host.length > 40) {
        host = host.substring(0, 40);
      }
    } catch (e2) {
      host = '';
    }
    e.host = host;
    e.err = err.length > 120 ? err.substring(0, 120) : err;
    ParseDiag.list.push(e);
    while (ParseDiag.list.length > ParseDiag.MAX) {
      ParseDiag.list.shift();
    }
  }

  static lines(max: number): string[] {
    const out: string[] = [];
    const n: number = ParseDiag.list.length;
    const start: number = n > max ? n - max : 0;
    for (let i = n - 1; i >= start; i--) {
      const e: DiagEntry = ParseDiag.list[i];
      const d: Date = new Date(e.at);
      const hh: string = d.getHours() < 10 ? '0' + d.getHours() : '' + d.getHours();
      const mm: string = d.getMinutes() < 10 ? '0' + d.getMinutes() : '' + d.getMinutes();
      let ln: string = hh + ':' + mm + ' ' + e.platform + '/' + e.strategy + ' ' +
        (e.ok ? '成功' : '失败') + ' ' + e.ms + 'ms';
      if (e.host.length > 0) {
        ln += ' ' + e.host;
      }
      if (!e.ok && e.err.length > 0) {
        ln += ' · ' + e.err;
      }
      out.push(ln);
    }
    return out;
  }
}
