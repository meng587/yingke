import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MediaItem, MediaVariant, TaskItem } from '../model/Types';
import { AppStore } from '../store/AppStore';
import { Downloader } from './Downloader';
import { YtNative } from './YtNative';
import { Http, UA_PC } from './HttpClient';
import { NativeTool } from './NativeTool';

/**
 * 无界面自测：进程内直接跑「解析 → HLS 下载」，把结果写进 files/selftest.log。
 * 触发方式：把 URL 写进 files/yt_self.txt 后启动应用（验证完删文件即可）。
 */
export class SelfTest {
  private static log(s: string): void {
    hilog.info(0x0000, 'shiyi', 'SELFTEST %{public}s', s);
    try {
      const f = fs.openSync(AppStore.filesDir() + '/selftest.log',
        fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.APPEND);
      fs.writeSync(f.fd, (new Date().toISOString() + ' ' + s + '\n'));
      fs.closeSync(f);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'SELFTEST log fail');
    }
  }

  private static sleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(() => {
        resolve();
      }, ms);
    });
  }

  private static tag(html: string, key: string): string {
    const m: RegExpMatchArray | null = html.match(new RegExp('"' + key + '":"([^"]*)"'));
    return m !== null && m.length > 1 ? m[1] : '';
  }

  /** 传了 URL 就直接跑；否则读 files/yt_self.txt，都没有就返回 */
  static async kick(arg: string, gearArg: string = ''): Promise<void> {
    // 先跑原生层自测（AVCC 转换 / NAL 切分 / 自写 MP4 封装），结果落日志
    const st: string = NativeTool.selftest(AppStore.filesDir());
    SelfTest.log('原生自测 ' + (st.length === 0 ? '通过' : '失败：' + st));
    let url: string = arg.length > 10 ? arg : '';
    if (url.length === 0) {
      const p: string = AppStore.filesDir() + '/yt_self.txt';
      if (!fs.accessSync(p)) {
        return;
      }
      try {
        url = fs.readTextSync(p).trim();
      } catch (e) {
        return;
      }
    }
    if (url.length < 10) {
      return;
    }
    SelfTest.log('=== 启动自测 ' + url);
    const raw: string = await YtNative.resolve(url, null);
    const hls: string = SelfTest.tag(raw, 'hls');
    if (hls.length < 20) {
      SelfTest.log('自测失败：没拿到 HLS 直链 rawlen=' + raw.length);
      return;
    }
    SelfTest.log('HLS ' + hls.length + ' 字符 ' + hls);
    if (url.indexOf('diagonly') >= 0) {
      const r0 = await Http.getText(hls, UA_PC, 'https://www.youtube.com/', '', 25000);
      try {
        const f = fs.openSync(AppStore.filesDir() + '/hls.txt',
          fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        fs.writeSync(f.fd, ('code=' + r0.code + ' len=' + r0.body.length + '\n' + r0.body));
        fs.closeSync(f);
      } catch (e) {
        SelfTest.log('hls dump fail');
      }
      return;
    }
    const item: MediaItem = new MediaItem();
    item.platform = 'youtube';
    item.platformName = 'YouTube';
    item.referer = 'https://www.youtube.com/';
    const t: string = SelfTest.tag(raw, 't');
    item.title = t.length > 0 ? t : 'selftest';
    item.author = SelfTest.tag(raw, 'by');
    item.cover = SelfTest.tag(raw, 'th');
    item.noWatermark = true;
    item.audioUrl = '';
    item.videoUrl = hls;
    // 选档：files/gear.txt 里写高度（如 720），没有就取 1080，都取不到退回最高档
    let target: number = 1080;
    if (gearArg.length > 0) {
      const g0: number = Number.parseInt(gearArg);
      if (!Number.isNaN(g0) && g0 > 0) {
        target = g0;
      }
    }
    const gp: string = AppStore.filesDir() + '/gear.txt';
    if (fs.accessSync(gp)) {
      try {
        const g: number = Number.parseInt(fs.readTextSync(gp).trim());
        if (!Number.isNaN(g) && g > 0) {
          target = g;
        }
      } catch (e) {
        SelfTest.log('gear 读取失败');
      }
    }
    let selUrl: string = hls;
    try {
      const pr: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
      const hv: Object[] = pr['hlsv'] as Object[];
      if (hv !== undefined && hv !== null && hv.length > 0) {
        let best: Record<string, Object> | null = null;
        let bestDiff: number = 1 << 30;
        for (const o of hv) {
          const g: Record<string, Object> = o as Record<string, Object>;
          const h: number = g['h'] as number;
          const d: number = Math.abs(h - target);
          if (d < bestDiff) {
            bestDiff = d;
            best = g;
          }
        }
        if (best !== null) {
          const u: string = best['u'] as string;
          const a: string = best['a'] as string;
          if (u !== undefined && u.length > 20) {
            selUrl = a !== undefined && a.length > 20 ? (u + '#' + a) : u;
          }
          SelfTest.log('选档 ' + (best['w'] as number) + 'x' + (best['h'] as number) +
            ' 共 ' + hv.length + ' 档');
        }
      }
    } catch (e) {
      SelfTest.log('hlsv 解析失败');
    }
    item.videoUrl = selUrl;
    const v: MediaVariant = new MediaVariant();
    v.url = selUrl;
    v.label = 'HLS selftest';
    item.variants.push(v);
    const task: TaskItem = Downloader.create(item, selUrl);
    for (let i = 0; i < 900; i++) {
      await SelfTest.sleep(2000);
      if (task.status === 'done') {
        SelfTest.log('完成 ' + task.filePath + ' ' + task.totalBytes);
        return;
      }
      if (task.status === 'failed') {
        SelfTest.log('失败 ' + task.error + ' 已下 ' + task.downloadedBytes);
        return;
      }
      if (i % 10 === 0) {
        SelfTest.log('进度 ' + task.stage + ' ' + task.downloadedBytes);
      }
    }
    SelfTest.log('超时未完成 ' + task.stage + ' ' + task.downloadedBytes);
  }
}
