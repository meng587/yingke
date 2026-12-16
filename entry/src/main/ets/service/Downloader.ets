import { connection } from '@kit.NetworkKit';
import { request } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MediaItem, TaskItem } from '../model/Types';
import { AppStore } from '../store/AppStore';
import { Http, BufResp, HttpResp, UA_IOS, UA_PC } from './HttpClient';
import { NativeTool, OutFormat } from './NativeTool';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent } from '@kit.AbilityKit';

export class Downloader {
  /** 任务变化回调，UI 注册后自动刷新 */
  static onChange: ((tasks: TaskItem[]) => void) | null = null;
  private static handles: Map<string, request.DownloadTask> = new Map();
  private static running: number = 0;
  private static seq: number = 0;
  private static bgOn: boolean = false;

  /** 下载期间申请连续任务，切到后台/熄屏也不被冻结 */
  private static async keepBg(): Promise<void> {
    if (Downloader.bgOn) {
      return;
    }
    const ctx = AppStore.context;
    if (ctx === null) {
      return;
    }
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: ctx.abilityInfo.bundleName,
          abilityName: 'EntryAbility'
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await backgroundTaskManager.startBackgroundRunning(ctx,
        backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
      Downloader.bgOn = true;
      hilog.info(0x0000, 'shiyi', 'background running on');
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'background running fail');
    }
  }

  private static dropBg(): void {
    if (!Downloader.bgOn) {
      return;
    }
    const ctx = AppStore.context;
    if (ctx !== null) {
      backgroundTaskManager.stopBackgroundRunning(ctx).then(() => {
        hilog.info(0x0000, 'shiyi', 'background running off');
      }).catch(() => {
      });
    }
    Downloader.bgOn = false;
  }

  private static notify(): void {
    if (Downloader.onChange !== null) {
      Downloader.onChange(AppStore.tasks);
    }
  }

  private static sanitize(name: string): string {
    let s: string = name.replace(/[\\/:*?"<>|\n\r\t]/g, ' ').trim();
    s = s.replace(/\s+/g, ' ');
    if (s.length > 40) {
      s = s.slice(0, 40);
    }
    if (s.length === 0) {
      s = 'video_' + Date.now();
    }
    return s;
  }

  private static ensureDir(path: string): void {
    try {
      if (!fs.accessSync(path)) {
        fs.mkdirSync(path, true);
      }
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'mkdir %{public}s', path);
    }
  }

  private static guessExt(url: string): string {
    const low: string = url.toLowerCase();
    if (low.indexOf('.jpg') >= 0 || low.indexOf('jpeg') >= 0) {
      return 'jpg';
    }
    if (low.indexOf('.png') >= 0) {
      return 'png';
    }
    if (low.indexOf('webp') >= 0) {
      return 'webp';
    }
    if (low.indexOf('.m4a') >= 0) {
      return 'm4a';
    }
    if (low.indexOf('.mp3') >= 0) {
      return 'mp3';
    }
    return 'mp4';
  }

  /** 新建下载任务 */
  static create(item: MediaItem, url: string): TaskItem {
    Downloader.seq = (Downloader.seq + 1) % 1000;
    const t = new TaskItem();
    t.id = 't' + Date.now() + '_' + Downloader.seq;
    t.title = item.title.length > 0 ? item.title : '未命名作品';
    t.platform = item.platform;
    t.platformName = item.platformName;
    t.url = url;
    t.audioUrl = item.audioUrl;
    t.cover = item.cover;
    t.referer = item.referer;
    t.status = 'waiting';
    t.createdAt = Date.now();
    t.fileName = Downloader.sanitize(item.title) + '_' + t.createdAt + '_' + Downloader.seq + '.' +
      Downloader.guessExt(url);
    t.filePath = AppStore.downloadDir() + '/' + t.fileName;
    AppStore.tasks.unshift(t);
    AppStore.save();
    Downloader.notify();
    Downloader.pump();
    return t;
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  /** 调度排队任务 */
  /** 下载过程异常退出时兜底：收尾计数，避免队列被卡死 */
  private static crashed(t: TaskItem, tag: string, e: Object): void {
    const er = e as Error;
    t.status = 'failed';
    t.error = tag + ' 异常中断 ' + (er.message !== undefined ? er.message : '');
    Downloader.running--;
    if (Downloader.running < 0) {
      Downloader.running = 0;
    }
    try {
      AppStore.save();
    } catch (e2) {
      hilog.warn(0x0000, 'shiyi', 'save fail');
    }
    Downloader.notify();
    Downloader.pump();
  }

  /** 当前是否走蜂窝网络（仅 Wi-Fi 下载用） */
  static onCellular(): boolean {
    try {
      const net: connection.NetHandle = connection.getDefaultNetSync();
      if (!net || net.netId === 0) {
        return false;
      }
      const cap: connection.NetCapabilities = connection.getNetCapabilitiesSync(net);
      const types: number[] = cap.bearerTypes;
      for (let i = 0; i < types.length; i++) {
        if (types[i] === connection.NetBearType.BEARER_CELLULAR) {
          return true;
        }
      }
    } catch (e) {
      return false;
    }
    return false;
  }

  static pump(): void {
    const ctx = AppStore.context;
    if (ctx === null) {
      return;
    }
    if (AppStore.settings.wifiOnly && Downloader.onCellular()) {
      return;
    }
    Downloader.ensureDir(AppStore.downloadDir());
    const limit: number = AppStore.settings.concurrency > 0 ? AppStore.settings.concurrency : 2;
    // 自愈：计数残留但没有真正在下的任务时清零，否则队列永远排不进去
    if (Downloader.running > 0) {
      let live: number = 0;
      for (const tx of AppStore.tasks) {
        if (tx.status === 'downloading') {
          live++;
        }
      }
      if (live === 0) {
        Downloader.running = 0;
      }
    }
    for (let i = 0; i < AppStore.tasks.length; i++) {
      if (Downloader.running >= limit) {
        break;
      }
      const t: TaskItem = AppStore.tasks[i];
      if (t.status === 'waiting') {
        Downloader.start(t);
      }
    }
    let busy: boolean = false;
    for (let j = 0; j < AppStore.tasks.length; j++) {
      const tj: TaskItem = AppStore.tasks[j];
      if (tj.status === 'waiting' || tj.status === 'downloading') {
        busy = true;
        break;
      }
    }
    if (!busy) {
      Downloader.dropBg();
    }
  }

  /** 单文件下载到指定路径（支持断点续传），返回空串表示成功 */
  private static fetchOne(url: string, path: string, referer: string,
                          onP: (received: number, total: number) => void): Promise<string> {
    // B站 CDN 的签名与 UA 绑定：必须用与 WebView 一致的 PC UA，否则 403
    const ua: string = url.indexOf('bilivideo') >= 0 ? UA_PC : UA_IOS;
    return Http.downloadResume(url, path, ua, referer, onP);
  }

  private static absUrl(base: string, u: string): string {
    const t: string = u.trim();
    if (t.indexOf('http') === 0) {
      return t;
    }
    const q: number = base.indexOf('?');
    const b0: string = q >= 0 ? base.substring(0, q) : base;
    if (t.indexOf('/') === 0) {
      const hostEnd: number = b0.indexOf('/', b0.indexOf('//') + 2);
      return hostEnd > 0 ? b0.substring(0, hostEnd) + t : t;
    }
    const slash: number = b0.lastIndexOf('/');
    return slash > 0 ? b0.substring(0, slash + 1) + t : t;
  }

  private static hlsAttr(line: string, key: string): string {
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

  /** 把临时分片文件顺序追加进主文件（最大 1MB 一块，避免整段进内存） */
  private static appendSeg(src: string, fd: number): number {
    let total: number = 0;
    let size: number = 0;
    try {
      size = fs.statSync(src).size;
    } catch (e) {
      return 0;
    }
    const fh: fs.File = fs.openSync(src, fs.OpenMode.READ_ONLY);
    const chunk: ArrayBuffer = new ArrayBuffer(1048576);
    let off: number = 0;
    while (off < size) {
      const want: number = Math.min(1048576, size - off);
      let n: number = 0;
      try {
        n = fs.readSync(fh.fd, chunk, { offset: off, length: want });
      } catch (e) {
        break;
      }
      if (n <= 0) {
        break;
      }
      fs.writeSync(fd, chunk.slice(0, n));
      off += n;
      total += n;
    }
    fs.closeSync(fh);
    return total;
  }

  /** 单分片下载（带重试），成功返回空串 */
  private static async segOne(url: string, ua: string, ref: string, tmp: string,
                              tag: string, idx: number, total: number, t: TaskItem,
                              baseBytes: number): Promise<string> {
    let lastMsg: string = '';
    for (let att = 0; att < 6; att++) {
      let e2: string = '';
      try {
        e2 = await Http.downloadResume(url, tmp, ua, ref, (rec: number, tot: number) => {
          t.downloadedBytes = baseBytes + rec;
          Downloader.notify();
        });
      } catch (e) {
        const er = e as Error;
        e2 = er.message !== undefined ? er.message : '异常';
      }
      if (e2.length === 0) {
        let sz: number = 0;
        try {
          sz = fs.accessSync(tmp) ? fs.statSync(tmp).size : 0;
        } catch (e) {
          sz = 0;
        }
        if (sz > 0) {
          return '';
        }
        lastMsg = tag + ' 分片 ' + idx + ' 空响应';
      } else {
        lastMsg = tag + ' 分片 ' + idx + ' ' + e2;
      }
      if (att < 5) {
        t.stage = tag + ' 分片 ' + idx + '/' + total + ' 重试 ' + (att + 1);
        Downloader.notify();
        await Downloader.sleep(700 + att * 900);
      }
    }
    return lastMsg;
  }

  /** 下载一份媒体播放列表（HLS 分片）到 dst，base 为已写入字节基数；返回空串表示成功 */
  private static async dlSegs(pl: string, ua: string, ref: string, dst: string, t: TaskItem,
                              base: number, tag: string): Promise<string> {
    let r0: HttpResp = await Http.getText(pl, ua, ref, '');
    for (let a = 0; a < 3 && (!r0.ok || r0.body.length === 0); a++) {
      t.stage = tag + ' 读取列表 重试 ' + (a + 1);
      Downloader.notify();
      await Downloader.sleep(700);
      r0 = await Http.getText(pl, ua, ref, '');
    }
    if (!r0.ok) {
      return tag + ' 列表 HTTP ' + r0.code;
    }
    if (r0.body.length === 0) {
      return tag + ' 列表为空';
    }
    let initUrl: string = '';
    const segs: string[] = [];
    const ls: string[] = r0.body.split('\n');
    for (let i = 0; i < ls.length; i++) {
      const ln: string = ls[i].trim();
      if (ln.length === 0 || ln.indexOf('#EXT-X-STREAM-INF') === 0) {
        continue;
      }
      if (ln.indexOf('#EXT-X-MAP') === 0) {
        initUrl = Downloader.absUrl(pl, Downloader.hlsAttr(ln, 'URI'));
      } else if (ln.indexOf('#') !== 0) {
        segs.push(Downloader.absUrl(pl, ln));
      }
    }
    if (segs.length === 0) {
      return tag + ' 分片列表为空';
    }
    // 分片计数：HLS 没有总字节，进度条按「已完成片数 / 总片数」走
    if (tag === '视频') {
      t.segDone = 0;
      t.segTotal = segs.length;
    } else {
      t.segTotal = t.segTotal + segs.length;
    }
    Downloader.notify();
    Downloader.ensureDir(dst.substring(0, dst.lastIndexOf('/')));
    const fh: fs.File = fs.openSync(dst, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    const fd: number = fh.fd;
    let written: number = 0;
    if (initUrl.length > 20) {
      const ib: BufResp = await Http.getBuf(initUrl, ua, ref, '');
      if (ib.ok) {
        fs.writeSync(fd, ib.buf);
        written += ib.buf.byteLength;
      }
    }
    // 4 片并发拉，拉完按顺序追加，避免一片一片串行等（原来 5s 一片要 20s）
    const B: number = 4;
    for (let i = 0; i < segs.length; i += B) {
      const n: number = Math.min(B, segs.length - i);
      const tps: string[] = [];
      const jobs: Promise<string>[] = [];
      for (let k = 0; k < n; k++) {
        const tp: string = dst + '.p' + k + '.seg';
        Downloader.dropFile(tp);
        tps.push(tp);
        jobs.push(Downloader.segOne(segs[i + k], ua, ref, tp, tag, i + k + 1, segs.length,
          t, base + written));
      }
      t.stage = tag + ' 分片 ' + (i + 1) + '-' + (i + n) + '/' + segs.length;
      Downloader.notify();
      const rs: string[] = await Promise.all(jobs);
      let err: string = '';
      for (const r of rs) {
        if (r.length > 0 && err.length === 0) {
          err = r;
        }
      }
      if (err.length > 0) {
        for (const tp of tps) {
          Downloader.dropFile(tp);
        }
        fs.closeSync(fh);
        return err;
      }
      for (let k = 0; k < n; k++) {
        written += Downloader.appendSeg(tps[k], fd);
        Downloader.dropFile(tps[k]);
      }
      t.downloadedBytes = base + written;
      t.segDone = i + n;
      Downloader.notify();
    }
    fs.closeSync(fh);
    t.totalBytes = 0;
    return '';
  }

  private static dropFile(p: string): void {
    try {
      if (fs.accessSync(p)) {
        fs.unlinkSync(p);
      }
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'drop fail');
    }
  }

  /** HLS（m3u8）下载：主清单里选 ≤1080p 视频 + 对应音频 rendition，分片落盘后合流成 mp4 */
  private static async startHls(t: TaskItem): Promise<void> {
    t.status = 'downloading';
    t.stage = '读取播放列表';
    t.error = '';
    t.downloadedBytes = 0;
    t.segDone = 0;
    t.segTotal = 0;
    Downloader.notify();
    const ua: string = UA_PC;
    const ref: string = t.referer.length > 0 ? t.referer : 'https://www.youtube.com/';
    const vTmp: string = t.filePath + '.v.ts';
    const aTmp: string = t.filePath + '.a.ts';
    const fail = (msg: string): void => {
      t.status = 'failed';
      t.error = msg;
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
      Downloader.pump();
    };
    try {
      // url#音频清单：UI 选中的某一档，视频清单 + 对应音频清单都已给定，直接下
      let pl: string = t.url;
      let audioUrl: string = '';
      const hp: number = t.url.indexOf('#');
      if (hp > 0) {
        pl = t.url.substring(0, hp);
        const au: string = t.url.substring(hp + 1);
        if (au.indexOf('http') === 0) {
          audioUrl = au;
        }
      }
      let r0: HttpResp = await Http.getText(pl, ua, ref, '');
      for (let a = 0; a < 3 && (!r0.ok || r0.body.length === 0); a++) {
        t.stage = '读取播放列表 重试 ' + (a + 1);
        Downloader.notify();
        await Downloader.sleep(700);
        r0 = await Http.getText(pl, ua, ref, '');
      }
      if (!r0.ok) {
        fail('播放列表 HTTP ' + r0.code);
        return;
      }
      let body: string = r0.body;
      if (audioUrl.length === 0 && body.indexOf('#EXT-X-STREAM-INF') >= 0) {
        // 音频 rendition 表：GROUP-ID → URI（优先 DEFAULT=YES）
        const aud: Map<string, string> = new Map();
        const audDef: Map<string, string> = new Map();
        let bestBw: number = -1;
        let best: string = '';
        let bestGrp: string = '';
        let curBw: number = -1;
        let curGrp: string = '';
        const ls: string[] = body.split('\n');
        for (let i = 0; i < ls.length; i++) {
          const ln: string = ls[i].trim();
          if (ln.length === 0) {
            continue;
          }
          if (ln.indexOf('#EXT-X-MEDIA') === 0 && Downloader.hlsAttr(ln, 'TYPE') === 'AUDIO') {
            const g: string = Downloader.hlsAttr(ln, 'GROUP-ID');
            const u: string = Downloader.hlsAttr(ln, 'URI');
            if (g.length > 0 && u.length > 10) {
              if (!aud.has(g)) {
                aud.set(g, u);
              }
              if (Downloader.hlsAttr(ln, 'DEFAULT') === 'YES' && !audDef.has(g)) {
                audDef.set(g, u);
              }
            }
          } else if (ln.indexOf('#EXT-X-STREAM-INF') === 0) {
            const bw: number = Number.parseInt(Downloader.hlsAttr(ln, 'BANDWIDTH'));
            const res: string = Downloader.hlsAttr(ln, 'RESOLUTION');
            curGrp = Downloader.hlsAttr(ln, 'AUDIO');
            let w: number = 0;
            const xp: number = res.indexOf('x');
            if (xp > 0) {
              const nw: number = Number.parseInt(res.substring(0, xp));
              w = Number.isNaN(nw) ? 0 : nw;
            }
            // 手机不必吃 4K：优先 1080p 以内的最高码率
            curBw = w > 1920 ? -1 : (w * 100000 + (Number.isNaN(bw) ? 0 : bw));
          } else if (ln.indexOf('#') !== 0 && curBw >= bestBw) {
            bestBw = curBw;
            best = ln;
            bestGrp = curGrp;
          }
        }
        if (best.length === 0) {
          fail('子清单为空');
          return;
        }
        pl = Downloader.absUrl(t.url, best);
        if (bestGrp.length > 0) {
          const pu: string = audDef.has(bestGrp) ? (audDef.get(bestGrp) as string)
            : (aud.has(bestGrp) ? (aud.get(bestGrp) as string) : '');
          if (pu.length > 10) {
            audioUrl = Downloader.absUrl(t.url, pu);
          }
        }
      }
      t.stage = '下载视频';
      Downloader.notify();
      const e1: string = await Downloader.dlSegs(pl, ua, ref, vTmp, t, 0, '视频');
      if (e1.length > 0) {
        Downloader.dropFile(vTmp);
        fail(e1);
        return;
      }
      let e2: string = '';
      if (audioUrl.length > 20) {
        t.stage = '下载音频';
        Downloader.notify();
        let vSize: number = 0;
        try {
          vSize = fs.statSync(vTmp).size;
        } catch (e) {
          vSize = 0;
        }
        e2 = await Downloader.dlSegs(audioUrl, ua, ref, aTmp, t, vSize, '音频');
      }
      if (e2.length > 0) {
        Downloader.dropFile(vTmp);
        Downloader.dropFile(aTmp);
        fail(e2);
        return;
      }
      t.stage = '合流中';
      Downloader.notify();
      let mErr: string = '';
      try {
        if (audioUrl.length > 20) {
          mErr = await NativeTool.merge(vTmp, aTmp, t.filePath, (p: number) => {
            t.stage = '合流 ' + Math.round(p) + '%';
            Downloader.notify();
          });
        } else {
          mErr = await NativeTool.remux(vTmp, t.filePath, 0, 0, OutFormat.MP4, (p: number) => {
            t.stage = '转封装 ' + Math.round(p) + '%';
            Downloader.notify();
          });
        }
      } catch (e) {
        mErr = '合流异常: ' + JSON.stringify(e);
      }
      Downloader.dropFile(vTmp);
      Downloader.dropFile(aTmp);
      if (mErr.length > 0) {
        fail('合流失败 ' + mErr);
        return;
      }
      let fsz: number = 0;
      try {
        fsz = fs.statSync(t.filePath).size;
      } catch (e) {
        fsz = 0;
      }
      t.status = 'done';
      t.stage = '';
      t.totalBytes = fsz;
      t.downloadedBytes = fsz;
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
      Downloader.pump();
    } catch (e) {
      const err = e as Error;
      Downloader.dropFile(vTmp);
      Downloader.dropFile(aTmp);
      fail('HLS 异常: ' + (err.message !== undefined ? err.message : ''));
    }
  }

  /** DASH 音画分离：先下视频轨、再下音频轨，最后用原生封装器合流 */
  private static async startDash(t: TaskItem): Promise<void> {
    const vTmp: string = t.filePath + '.v.mp4';
    const aTmp: string = t.filePath + '.a.m4a';
    t.status = 'downloading';
    t.stage = '下载视频轨';
    t.error = '';
    Downloader.notify();

    const e1: string = await Downloader.fetchOne(t.url, vTmp, t.referer,
      (received: number, total: number) => {
        t.totalBytes = total;
        t.downloadedBytes = received;
        Downloader.notify();
      });
    if (e1.length > 0) {
      hilog.info(0x0000, 'shiyi', 'YT vfail url=%{public}s', t.url.substring(0, 500));
      hilog.info(0x0000, 'shiyi', 'YT vfail diag %{public}s', await Http.diag(t.url, UA_IOS, t.referer));
      const tl: number = t.url.length;
      hilog.info(0x0000, 'shiyi', 'YT vfail tail(%{public}d) %{public}s', tl, t.url.substring(tl > 250 ? tl - 250 : 0));
      t.status = 'failed';
      t.error = e1 === 'HTTP 403' ? '视频轨 403：YouTube 拒绝该直链（节点 IP 被限），换节点再试'
        : '视频轨' + e1;
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
      Downloader.pump();
      return;
    }

    t.stage = '下载音频轨';
    Downloader.notify();
    const e2: string = await Downloader.fetchOne(t.audioUrl, aTmp, t.referer,
      (received: number, total: number) => {
        t.downloadedBytes = t.totalBytes + received;
        Downloader.notify();
      });
    if (e2.length > 0) {
      t.status = 'failed';
      t.error = '音频轨' + e2;
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
      Downloader.pump();
      return;
    }

    t.stage = '合流中';
    t.status = 'muxing';
    Downloader.notify();
    let mergeErr: string = '';
    try {
      mergeErr = await NativeTool.merge(vTmp, aTmp, t.filePath, (p: number) => {
        t.stage = '合流中 ' + p + '%';
        Downloader.notify();
      });
    } catch (e) {
      mergeErr = '合流异常: ' + JSON.stringify(e);
    }

    try {
      if (fs.accessSync(vTmp)) {
        fs.unlinkSync(vTmp);
      }
      if (fs.accessSync(aTmp)) {
        fs.unlinkSync(aTmp);
      }
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'clean tmp failed');
    }

    if (mergeErr.length > 0) {
      // 合流失败：保留视频轨单独可用，至少不丢内容
      try {
        if (fs.accessSync(t.filePath)) {
          fs.unlinkSync(t.filePath);
        }
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'reset target failed');
      }
      t.status = 'failed';
      t.error = mergeErr;
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
      Downloader.pump();
      return;
    }

    t.status = 'done';
    t.stage = '';
    const sz: number = NativeTool.fileSize(t.filePath);
    t.totalBytes = sz;
    t.downloadedBytes = sz;
    Downloader.running--;
    AppStore.save();
    Downloader.notify();
    Downloader.pump();
  }

  private static async start(t: TaskItem): Promise<void> {
    const ctx = AppStore.context;
    if (ctx === null) {
      return;
    }
    Downloader.keepBg();
    if (t.url.indexOf('.m3u8') >= 0) {
      Downloader.running++;
      try {
        await Downloader.startHls(t);
      } catch (e) {
        Downloader.crashed(t, 'HLS', e);
      }
      return;
    }
    if (t.audioUrl.length > 0) {
      Downloader.running++;
      try {
        await Downloader.startDash(t);
      } catch (e) {
        Downloader.crashed(t, 'DASH', e);
      }
      return;
    }
    t.status = 'downloading';
    t.error = '';
    Downloader.running++;
    Downloader.notify();

    try {
      const ua: string = t.url.indexOf('bilivideo') >= 0 ? UA_PC : UA_IOS;
      const headers: Record<string, string> = {
        'User-Agent': ua,
        'Accept': '*/*',
        'Accept-Encoding': 'identity'
      };
      if (t.referer.length > 0) {
        headers['Referer'] = t.referer;
      }
      const cfg: request.DownloadConfig = {
        url: t.url,
        header: headers,
        filePath: t.filePath,
        enableMetered: true,
        enableRoaming: true,
        background: true
      };

      const dt = await request.downloadFile(ctx, cfg);
      Downloader.handles.set(t.id, dt);

      dt.on('progress', (received: number, total: number) => {
        t.downloadedBytes = received;
        t.totalBytes = total;
        Downloader.notify();
      });
      dt.on('complete', () => {
        t.status = 'done';
        t.totalBytes = t.totalBytes > 0 ? t.totalBytes : t.downloadedBytes;
        Downloader.running--;
        Downloader.handles.delete(t.id);
        AppStore.save();
        Downloader.notify();
        Downloader.pump();
      });
      dt.on('fail', (err: number) => {
        t.status = 'failed';
        t.error = '下载失败 code=' + err;
        Downloader.running--;
        Downloader.handles.delete(t.id);
        AppStore.save();
        Downloader.notify();
        Downloader.pump();
      });
    } catch (e) {
      t.status = 'failed';
      t.error = '创建任务失败: ' + JSON.stringify(e);
      Downloader.running--;
      AppStore.save();
      Downloader.notify();
    }
  }

  static async pause(t: TaskItem): Promise<void> {
    const dt = Downloader.handles.get(t.id);
    if (dt !== undefined) {
      try {
        await dt.pause();
        t.status = 'paused';
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'pause failed');
      }
    }
    Downloader.notify();
  }

  static async resume(t: TaskItem): Promise<void> {
    const dt = Downloader.handles.get(t.id);
    if (dt !== undefined) {
      try {
        await dt.resume();
        t.status = 'downloading';
      } catch (e) {
        t.status = 'waiting';
        Downloader.pump();
      }
    } else if (t.status === 'paused' || t.status === 'failed') {
      t.status = 'waiting';
      Downloader.pump();
    }
    Downloader.notify();
  }

  static async remove(t: TaskItem): Promise<void> {
    const dt = Downloader.handles.get(t.id);
    if (dt !== undefined) {
      try {
        await dt.delete();
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'delete task failed');
      }
      Downloader.handles.delete(t.id);
    }
    // 清理成品与 HLS/DASH 下载留下的全部临时轨与分片
    const junk: string[] = [t.filePath];
    const baseName: string = t.filePath.substring(t.filePath.lastIndexOf('/') + 1);
    if (baseName.length > 0) {
      try {
        const dlDir: string = AppStore.downloadDir();
        if (dlDir.length > 0 && fs.accessSync(dlDir)) {
          const names: string[] = fs.listFileSync(dlDir);
          for (let i = 0; i < names.length; i++) {
            const n: string = names[i];
            if (n === baseName || n.startsWith(baseName + '.')) {
              junk.push(dlDir + '/' + n);
            }
          }
        }
      } catch (e) {
        // 目录不可读时仍按基本列表清理
      }
    }
    if (t.outPaths !== undefined && t.outPaths !== null) {
      for (let i = 0; i < t.outPaths.length; i++) {
        junk.push(t.outPaths[i]);
      }
    }
    for (let k = 0; k < junk.length; k++) {
      try {
        if (fs.accessSync(junk[k])) {
          fs.unlinkSync(junk[k]);
        }
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'unlink failed');
      }
    }
    const idx: number = AppStore.tasks.indexOf(t);
    if (idx >= 0) {
      AppStore.tasks.splice(idx, 1);
    }
    AppStore.save();
    Downloader.notify();
  }

  /** 清理已完成任务，同时把它们的本地文件删掉，避免沙箱里留下看不见的孤儿文件 */
  static async clearFinished(): Promise<void> {
    const done: TaskItem[] = [];
    for (let i = 0; i < AppStore.tasks.length; i++) {
      const t: TaskItem = AppStore.tasks[i];
      if (t.status !== 'waiting' && t.status !== 'downloading' && t.status !== 'paused') {
        done.push(t);
      }
    }
    for (let i = 0; i < done.length; i++) {
      await Downloader.remove(done[i]);
    }
  }
}
