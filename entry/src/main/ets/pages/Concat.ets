import { router, promptAction } from '@kit.ArkUI';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { window } from '@kit.ArkUI';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { Theme } from '../common/Theme';
import { NavChevron } from '../common/NavChevron';
import { AppStore } from '../store/AppStore';
import { Exporter } from '../service/Exporter';
import { NativeTool, OutFormat, TranscodeOpts } from '../service/NativeTool';

/** 拼接列表里的一段 */
class CItem {
  path: string = '';
  name: string = '';
  dur: number = 0;
  w: number = 0;
  h: number = 0;
  fps: number = 0;
  mime: string = '';
  hasAudio: boolean = false;
  start: number = 0;
  end: number = 0;
  thumb: image.PixelMap | null = null;

  len(): number {
    return this.end - this.start;
  }
}

function fmtMs(ms: number): string {
  const t: number = Math.max(0, Math.floor(ms));
  const total: number = Math.floor(t / 1000);
  const h: number = Math.floor(total / 3600);
  const m: number = Math.floor((total % 3600) / 60);
  const s: number = total % 60;
  const d: number = Math.floor((t % 1000) / 100);
  const mm: string = (m < 10 ? '0' + m : '' + m) + ':' + (s < 10 ? '0' + s : '' + s) + '.' + d;
  return h > 0 ? h + ':' + mm : mm;
}

function fmtSize(b: number): string {
  if (b >= 1024 * 1024) {
    return (b / 1024 / 1024).toFixed(1) + ' MB';
  }
  if (b >= 1024) {
    return (b / 1024).toFixed(0) + ' KB';
  }
  return b + ' B';
}

@Entry
@Component
struct Concat {
  @State items: CItem[] = [];
  @State busy: boolean = false;
  @State prog: number = 0;
  @State msg: string = '';
  @State sheet: number = 0;      // 0 无 1 来源 2 输出规格 3 完成
  @State outMode: number = 0;    // 0 原片一致 1 1080P 2 720P
  @State opIdx: number = -1;
  @State coverMap: image.PixelMap | null = null;
  @State trimStart: number = 0;
  @State trimEnd: number = 0;
  @State resultPath: string = '';
  @State resultSize: number = 0;
  @State dbg: string = '';
  @State lastErr: string = '';

  /** 沉浸式下的状态栏高度，标题不能压在时间上 */
  @State topH: number = 0;

  aboutToAppear(): void {
    this.sheet = 0;
    try {
      const ctx = getContext(this) as Context;
      window.getLastWindow(ctx).then((w: window.Window) => {
        w.setWindowBackgroundColor(Theme.bg2);
        const sys: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        this.topH = Math.max(0, Math.round(this.getUIContext().px2vp(sys.topRect.height)));
        w.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          statusBarContentColor: Theme.text
        });
      });
    } catch (e) {
      // 忽略：极少数设备不支持
    }
    this.purgeTmp();
  }

  /** 清掉历史导出残留的临时目录（应用沙箱内部，无需授权） */
  purgeTmp(): void {
    try {
      const dir: string = AppStore.outputDir();
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        if (names[i].indexOf('cattmp_') === 0) {
          this.rmTree(dir + '/' + names[i]);
        }
      }
    } catch (e) {
      // 目录不可读时忽略
    }
  }

  totalMs(): number {
    let t: number = 0;
    for (let i = 0; i < this.items.length; i++) {
      t += this.items[i].len();
    }
    return t;
  }

  estBytes(): number {
    const it: CItem[] = this.items;
    if (it.length === 0) {
      return 0;
    }
    let b: number = 0;
    const unify: boolean = this.needUnify();
    for (let i = 0; i < it.length; i++) {
      if (unify) {
        const bit: number = this.outMode === 2 ? 4000000 : (this.outMode === 1 ? 8000000 : 6000000);
        b += it[i].len() / 1000 * (bit + 128000) / 8;
      } else {
        try {
          const sz: number = fs.statSync(it[i].path).size;
          const ratio: number = it[i].dur > 0 ? it[i].len() / it[i].dur : 1;
          b += sz * ratio;
        } catch (e) {
          b += it[i].len() / 1000 * 750000 / 8;
        }
      }
    }
    return b;
  }

  needUnify(): boolean {
    if (this.outMode !== 0 || this.items.length < 2) {
      return this.outMode !== 0;
    }
    const a: CItem = this.items[0];
    for (let i = 1; i < this.items.length; i++) {
      const b: CItem = this.items[i];
      if (b.w !== a.w || b.h !== a.h || b.mime !== a.mime || b.hasAudio !== a.hasAudio) {
        return true;
      }
    }
    return false;
  }

  /** 统一规格目标尺寸：按输出档位（或首段尺寸）来，混比例时靠黑边补齐 */
  gTarget(): number[] {
    const it: CItem[] = this.items;
    if (it.length === 0) {
      return [0, 0];
    }
    const a: CItem = it[0];
    const portrait: boolean = a.h >= a.w;
    if (this.outMode === 1) {
      return portrait ? [1080, 1920] : [1920, 1080];
    }
    if (this.outMode === 2) {
      return portrait ? [720, 1280] : [1280, 720];
    }
    return [a.w, a.h];
  }

  /** 是否 H.264/Avc */
  mimeIsAvc(m: string): boolean {
    return m.indexOf('avc') >= 0 || m.indexOf('h264') >= 0;
  }

  /** 是否 HEVC/H.265 */
  mimeIsHevc(m: string): boolean {
    return m.indexOf('hevc') >= 0 || m.indexOf('h265') >= 0;
  }

  /** 两段视频编码是否同族（avc 对 avc、hevc 对 hevc） */
  mimeSame(a: string, b: string): boolean {
    if (this.mimeIsAvc(a) || this.mimeIsAvc(b)) {
      return this.mimeIsAvc(a) && this.mimeIsAvc(b);
    }
    if (this.mimeIsHevc(a) || this.mimeIsHevc(b)) {
      return this.mimeIsHevc(a) && this.mimeIsHevc(b);
    }
    return a === b;
  }

  /** 宽高比是否一致（容差 0.6%：比例一致时系统转码的拉伸等价于等比缩放） */
  ratioNear(w: number, h: number, tw: number, th: number): boolean {
    if (w <= 0 || h <= 0 || tw <= 0 || th <= 0) {
      return false;
    }
    const d: number = Math.abs(w * th - tw * h) / (tw * h);
    return d < 0.006;
  }

  /** 统一规格的目标编码：各段编码一致就用该编码，混编码则统一成 H.264 */
  targetMime(): string {
    const it: CItem[] = this.items;
    if (it.length === 0) {
      return '';
    }
    for (let i = 1; i < it.length; i++) {
      if (!this.mimeSame(it[i].mime, it[0].mime)) {
        return 'video/avc';
      }
    }
    return it[0].mime;
  }

  /**
   * 某段的处理方式。
   * 0=直通（同编码同尺寸，无损拼接）
   * 1=系统转码（比例一致且不放大，只换编码或等比缩小；硬件流水线，比自研缩放快一个量级）
   * 2=自研缩放（需要放大，或比例不同要补黑边，系统转码器做不到）
   */
  planFor(it: CItem, tw: number, th: number, tm: string): number {
    if (it.w === tw && it.h === th && this.mimeSame(it.mime, tm)) {
      return 0;
    }
    if (this.ratioNear(it.w, it.h, tw, th) && it.w >= tw && it.h >= th) {
      return 1;
    }
    return 2;
  }

  outBitrate(sz: number[]): number {
    const px: number = sz[0] * sz[1];
    if (px >= 1920 * 1080) {
      return 8000000;
    }
    if (px >= 1280 * 720) {
      return 4000000;
    }
    return 2500000;
  }

  /** 列表里是否横竖混排（混排时输出会补黑边） */
  anyPortraitMix(): boolean {
    const a: CItem[] = this.items;
    if (a.length < 2) {
      return false;
    }
    const p0: boolean = a[0].h >= a[0].w;
    for (let i = 1; i < a.length; i++) {
      if ((a[i].h >= a[i].w) !== p0) {
        return true;
      }
    }
    return false;
  }

  /** 行内用的紧凑分辨率档位（精确尺寸在顶部统计卡里看） */
  resTag(it: CItem): string {
    if (it.w <= 0 || it.h <= 0) {
      return '视频';
    }
    const mn: number = Math.min(it.w, it.h);
    let p: string = '标清';
    if (mn >= 2000) {
      p = '2K';
    } else if (mn >= 1000) {
      p = '1080P';
    } else if (mn >= 700) {
      p = '720P';
    } else {
      p = mn + 'P';
    }
    return (it.h > it.w ? '竖 ' : '') + p;
  }

  toast(m: string): void {
    promptAction.showToast({ message: m });
  }

  refresh(): void {
    this.items = this.items.slice();
  }

  /** 导入若干条视频到沙箱并追加到列表 */
  async addVideos(kind: number): Promise<void> {
    this.sheet = 0;
    if (this.busy) {
      return;
    }
    try {
      let uris: string[] = [];
      if (kind === 0) {
        const pv: picker.PhotoViewPicker = new picker.PhotoViewPicker();
        const opt: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
        opt.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
        opt.maxSelectNumber = 50;
        const res: picker.PhotoSelectResult = await pv.select(opt);
        uris = res.photoUris;
      } else {
        const dv: picker.DocumentViewPicker = new picker.DocumentViewPicker();
        const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
        opt.maxSelectNumber = 50;
        opt.fileSuffixFilters = ['视频|.mp4,.mov,.m4v'];
        uris = await dv.select(opt);
      }
      if (uris.length === 0) {
        return;
      }
      this.busy = true;
      this.prog = 0;
      let added: number = 0;
      for (let i = 0; i < uris.length; i++) {
        this.msg = '导入 ' + (i + 1) + '/' + uris.length;
        this.prog = i / uris.length * 100;
        try {
          const raw: string = uris[i];
          const nm: string = decodeURIComponent(raw.substring(raw.lastIndexOf('/') + 1));
          const dst: string = AppStore.outputDir() + '/cati_' + Date.now() + '_' + i + '_' + nm;
          const r: string = await Exporter.importTo(raw, dst);
          if (r.length === 0) {
            continue;
          }
          const meta = NativeTool.probe(r);
          if (meta === null || !meta.hasVideo) {
            continue;
          }
          const it: CItem = new CItem();
          it.path = r;
          it.name = nm;
          it.dur = Math.floor(meta.duration / 1000);
          it.w = meta.width;
          it.h = meta.height;
          it.fps = meta.frameRate;
          it.mime = meta.videoMime;
          it.hasAudio = meta.hasAudio;
          it.start = 0;
          it.end = Math.floor(meta.duration / 1000);
          this.items.push(it);
          added++;
          this.refresh();
          this.loadThumb(it);
        } catch (e) {
        }
      }
      this.busy = false;
      this.msg = '';
      if (added > 0) {
        this.toast('已添加 ' + added + ' 段');
      } else {
        this.toast('没有可用的视频');
      }
    } catch (e) {
      this.busy = false;
      this.msg = '';
      this.toast('选择视频失败或已取消');
    }
  }

  /** 自测用：把沙箱 outputs 里体积最小的几段视频直接加进来 */
  debugAdd(): void {
    try {
      const dir: string = AppStore.outputDir();
      const names: string[] = fs.listFileSync(dir);
      const cand: string[] = [];
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (n.lastIndexOf('.mp4') === n.length - 4) {
          cand.push(dir + '/' + n);
        }
      }
      cand.sort((a: string, b: string) => {
        const la: number = a.indexOf('/lib_') >= 0 ? 0 : 1;
        const lb: number = b.indexOf('/lib_') >= 0 ? 0 : 1;
        if (la !== lb) {
          return la - lb;
        }
        try {
          return fs.statSync(a).size - fs.statSync(b).size;
        } catch (e) {
          return 0;
        }
      });
      let add: number = 0;
      let seen: number = 0;
      let info: string = '';
      for (let i = 0; i < cand.length && add < 3; i++) {
        const p: string = cand[i];
        try {
          const st: fs.Stat = fs.statSync(p);
          if (st.size < 200000 || st.size > 60000000) {
            continue;
          }
          const meta = NativeTool.probe(p);
          if (meta === null || !meta.hasVideo || meta.duration < 800000 || meta.duration > 90000000) {
            continue;
          }
          const it: CItem = new CItem();
          it.path = p;
          it.name = p.substring(p.lastIndexOf('/') + 1);
          it.dur = Math.floor(meta.duration / 1000);
          it.w = meta.width;
          it.h = meta.height;
          it.fps = meta.frameRate;
          it.mime = meta.videoMime;
          it.hasAudio = meta.hasAudio;
          it.start = 0;
          it.end = Math.floor(meta.duration / 1000);
          this.items.push(it);
          add++;
          this.refresh();
          this.loadThumb(it);
        } catch (e) {
          // 单个文件跳过
        }
      }
      this.dbg = '候选 ' + cand.length + ' · 加入 ' + add + info;
      if (add > 0) {
        this.toast('自测加入 ' + add + ' 段');
      } else {
        this.toast('沙箱里没有可用短片');
      }
    } catch (e) {
      this.toast('自测读取失败');
    }
  }

  async loadThumb(it: CItem): Promise<void> {
    let gen: media.AVImageGenerator | null = null;
    let f: fs.File | null = null;
    try {
      gen = await media.createAVImageGenerator();
      f = await fs.open(it.path, fs.OpenMode.READ_ONLY);
      const st: fs.Stat = await fs.stat(f.fd);
      gen.fdSrc = { fd: f.fd, offset: 0, length: st.size } as media.AVFileDescriptor;
      const param: media.PixelMapParams = { width: 192, height: 108 };
      const t: number = Math.floor(it.start * 1000 + 400000);
      it.thumb = await gen.fetchFrameByTime(t,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param);
      this.refresh();
    } catch (e) {
    } finally {
      if (gen !== null) {
        try {
          await gen.release();
        } catch (e) {
        }
      }
      if (f !== null) {
        try {
          await fs.close(f);
        } catch (e) {
        }
      }
    }
  }

  move(i: number, dir: number): void {
    const j: number = i + dir;
    if (j < 0 || j >= this.items.length) {
      return;
    }
    const arr: CItem[] = this.items.slice();
    const tmp: CItem = arr[i];
    arr[i] = arr[j];
    arr[j] = tmp;
    this.items = arr;
  }

  removeAt(i: number): void {
    const arr: CItem[] = this.items.slice();
    arr.splice(i, 1);
    this.items = arr;
  }

  async openOps(i: number): Promise<void> {
    const it: CItem = this.items[i];
    this.sheet = 0;
    this.coverMap = null;
    this.opIdx = i;
    this.trimStart = it.start;
    this.trimEnd = it.end;
    await this.loadCover(i);
  }

  /** 抽当前段起点的清晰封面，供预览区在未播放时显示 */
  async loadCover(i: number): Promise<void> {
    if (i < 0 || i >= this.items.length) {
      return;
    }
    const it: CItem = this.items[i];
    let gen: media.AVImageGenerator | null = null;
    let f: fs.File | null = null;
    try {
      gen = await media.createAVImageGenerator();
      f = fs.openSync(it.path, fs.OpenMode.READ_ONLY);
      const st: fs.Stat = fs.statSync(it.path);
      gen.fdSrc = { fd: f.fd, offset: 0, length: st.size } as media.AVFileDescriptor;
      const cw: number = 1280;
      const ch: number = it.w > 0 ? Math.round(1280 * it.h / it.w) : 720;
      const param: media.PixelMapParams = { width: cw, height: ch };
      const t: number = Math.floor(it.start * 1000 + 300000);
      this.coverMap = await gen.fetchFrameByTime(t,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param);
    } catch (e) {
      this.coverMap = null;
    } finally {
      if (f !== null) {
        fs.closeSync(f);
      }
      if (gen !== null) {
        gen.release();
      }
    }
  }

  applyTrim(): void {
    const i: number = this.opIdx;
    if (i < 0 || i >= this.items.length) {
      this.opIdx = -1;
      return;
    }
    let s: number = Math.min(this.trimStart, this.trimEnd - 300);
    let e: number = Math.max(this.trimEnd, s + 300);
    s = Math.max(0, s);
    e = Math.min(this.items[i].dur, e);
    const arr: CItem[] = this.items.slice();
    arr[i].start = s;
    arr[i].end = e;
    this.items = arr;
    this.opIdx = -1;
  }

  /** 面板内上移/下移：跟随选中段并同步裁剪区间 */
  opMove(dir: number): void {
    const i: number = this.opIdx;
    const j: number = i + dir;
    if (i < 0 || j < 0 || j >= this.items.length) {
      this.toast(j < 0 ? '已是第一段' : '已是最后一段');
      return;
    }
    this.move(i, dir);
    this.opIdx = j;
    this.trimStart = this.items[j].start;
    this.trimEnd = this.items[j].end;
  }

  /** 面板内删除 */
  opRemove(): void {
    const i: number = this.opIdx;
    if (i < 0) {
      return;
    }
    this.opIdx = -1;
    this.removeAt(i);
  }

  /** 替换选中段：从图库单选一段，导入后原位替换 */
  async replaceAt(i: number): Promise<void> {
    if (this.busy || i < 0 || i >= this.items.length) {
      return;
    }
    try {
      const pv: picker.PhotoViewPicker = new picker.PhotoViewPicker();
      const opt: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
      opt.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
      opt.maxSelectNumber = 1;
      const res: picker.PhotoSelectResult = await pv.select(opt);
      if (res.photoUris.length === 0) {
        return;
      }
      this.busy = true;
      this.msg = '替换中…';
      this.prog = 20;
      const raw: string = res.photoUris[0];
      const nm: string = decodeURIComponent(raw.substring(raw.lastIndexOf('/') + 1));
      const dst: string = AppStore.outputDir() + '/cati_' + Date.now() + '_r_' + nm;
      const r: string = await Exporter.importTo(raw, dst);
      this.busy = false;
      this.msg = '';
      this.prog = 0;
      if (r.length === 0) {
        this.toast('导入失败');
        return;
      }
      const meta = NativeTool.probe(r);
      if (meta === null || !meta.hasVideo) {
        this.toast('选的不是可用的视频');
        return;
      }
      const it: CItem = new CItem();
      it.path = r;
      it.name = nm;
      it.dur = Math.floor(meta.duration / 1000);
      it.w = meta.width;
      it.h = meta.height;
      it.fps = meta.frameRate;
      it.mime = meta.videoMime;
      it.hasAudio = meta.hasAudio;
      it.start = 0;
      it.end = Math.floor(meta.duration / 1000);
      const arr: CItem[] = this.items.slice();
      arr[i] = it;
      this.items = arr;
      this.opIdx = -1;
      this.loadThumb(it);
      this.toast('已替换第 ' + (i + 1) + ' 段');
    } catch (e) {
      this.busy = false;
      this.msg = '';
      this.prog = 0;
      this.toast('替换失败或已取消');
    }
  }

  async doExport(): Promise<void> {
    if (this.busy) {
      return;
    }
    if (this.items.length < 2) {
      this.toast('至少需要两段视频');
      return;
    }
    this.busy = true;
    this.prog = 0;
    this.msg = '准备…';
    const dir: string = AppStore.outputDir();
    const stamp: number = Date.now();
    const tmp: string = dir + '/cattmp_' + stamp;
    try {
      if (!fs.accessSync(tmp)) {
        fs.mkdirSync(tmp, true);
      }
    } catch (e) {
      // ignore
    }
    const n: number = this.items.length;
    const unify: boolean = this.needUnify();
    const parts: string[] = [];
    const sz: number[] = this.gTarget();
    let tm: string = unify ? this.targetMime() : (n > 0 ? this.items[0].mime : '');
    if (unify && !this.mimeIsAvc(tm)) {
      // 目标编码不是 H.264 时，只要有段必须重编码，就整体降为 H.264（重编码只能出 avc）
      let need: boolean = false;
      for (let i = 0; i < n; i++) {
        if (this.planFor(this.items[i], sz[0], sz[1], tm) !== 0) {
          need = true;
          break;
        }
      }
      if (need) {
        tm = 'video/avc';
      }
    }
    try {
      for (let i = 0; i < n; i++) {
        const it: CItem = this.items[i];
        const cut: string = tmp + '/c' + i + '.mp4';
        const dst: string = tmp + '/p' + i + '.mp4';
        this.msg = '准备第 ' + (i + 1) + '/' + n + ' 段';
        let r: string = await NativeTool.remux(it.path, cut, it.start, it.end,
          OutFormat.MP4, (p: number) => {
            this.prog = (i + p / 100) / n * 45;
            this.msg = '剪切 ' + (i + 1) + '/' + n + ' · ' + Math.round(p) + '%';
          });
        if (r.length > 0) {
          throw new Error('第 ' + (i + 1) + ' 段剪切失败：' + r);
        }
        const plan: number = unify ? this.planFor(it, sz[0], sz[1], tm) : 0;
        if (plan === 1) {
          // 系统转码：同尺寸换编码或等比缩小，硬件流水线，比自研缩放快一个量级
          const opts: TranscodeOpts = {
            width: sz[0],
            height: sz[1],
            videoBitrate: this.outBitrate(sz),
            audioBitrate: it.hasAudio ? 128000 : 0,
            outFormat: OutFormat.MP4,
            videoMime: 'video/avc',
            audioMime: it.hasAudio ? 'audio/mp4a-latm' : ''
          };
          r = await NativeTool.transcode(cut, dst, opts, (p: number) => {
            this.prog = 45 + (i + p / 100) / n * 40;
            this.msg = '统一规格 ' + (i + 1) + '/' + n + ' · ' + Math.round(p) + '%';
          });
          if (r === 'cancelled') {
            this.busy = false;
            this.msg = '已取消';
            return;
          }
          if (r.length > 0) {
            throw new Error('第 ' + (i + 1) + ' 段统一规格失败：' + r);
          }
          // 系统转码输出自带音轨
          parts.push(dst);
        } else if (plan === 2) {
          r = await NativeTool.scaleVideo(cut, dst, sz[0], sz[1], this.outBitrate(sz),
            (p: number) => {
              this.prog = 45 + (i + p / 100) / n * 40;
              this.msg = '缩放补边 ' + (i + 1) + '/' + n + ' · ' + Math.round(p) + '%';
            });
          if (r === 'cancelled') {
            this.busy = false;
            this.msg = '已取消';
            return;
          }
          if (r.length > 0) {
            throw new Error('第 ' + (i + 1) + ' 段缩放失败：' + r);
          }
          // 缩放产物是无声视频，音频仍取本段已剪好的 cut
          parts.push(it.hasAudio ? (dst + '|' + cut) : dst);
        } else {
          parts.push(cut);
        }
      }

      const out: string = dir + '/拼接_' + stamp + '.mp4';
      this.msg = '正在拼接…';
      const r2: string = await NativeTool.concatFiles(parts, out, (p: number) => {
        this.prog = 85 + p * 0.15;
        this.msg = '拼接中 ' + p + '%';
      });
      if (r2 === 'cancelled') {
        this.busy = false;
        this.msg = '已取消';
        return;
      }
      if (r2.length > 0) {
        throw new Error(r2);
      }
      this.prog = 100;
      this.rmTree(tmp);
      this.resultPath = out;
      try {
        this.resultSize = fs.statSync(out).size;
      } catch (e) {
        this.resultSize = 0;
      }
      this.busy = false;
      this.msg = '';
      this.sheet = 3;
    } catch (e) {
      this.busy = false;
      this.msg = '';
      let em: string = '';
      try {
        em = String(e);
      } catch (e2) {
        em = '拼接失败';
      }
      this.lastErr = em.length > 0 ? em : '拼接失败';
      console.error('cat-export fail: ' + em);
      this.toast(this.lastErr);
    }
  }

  /** 递归删除导出临时目录（fs.rmdirSync 只能删空目录） */
  rmTree(p: string): void {
    try {
      const names: string[] = fs.listFileSync(p);
      for (let i = 0; i < names.length; i++) {
        const sub: string = p + '/' + names[i];
        try {
          const st: fs.Stat = fs.statSync(sub);
          if (st.isDirectory()) {
            this.rmTree(sub);
          } else {
            fs.unlinkSync(sub);
          }
        } catch (e) {
          // 单个文件失败不影响整体
        }
      }
      fs.rmdirSync(p);
    } catch (e) {
      // 目录不存在或已删除
    }
  }

  async saveAs(): Promise<void> {
    if (this.resultPath.length === 0) {
      return;
    }
    try {
      const r: string = await Exporter.saveAs(this.resultPath, '拼接_' + Date.now() + '.mp4');
      if (r.length > 0) {
        this.toast('已保存');
      }
    } catch (e) {
      this.toast('保存失败');
    }
  }

  @Builder
  navBar() {
    Row() {
      NavChevron({ colorStr: Theme.text })
        .width(44)
        .height(44)
        .onClick(() => {
          if (!this.busy) {
            router.back();
          }
        })
      Text('拼接合并')
        .fontSize(16.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .gesture(LongPressGesture({ duration: 800 })
          .onAction(() => {
            this.debugAdd();
          }))
      if (this.items.length > 0 && !this.busy) {
        Text('清空')
          .fontSize(12)
          .fontColor(Theme.dim)
          .width(44)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.items = [];
          })
      } else {
        Blank().width(44)
      }
    }
    .width('100%')
    .height(50)
    .padding({ left: 12, right: 12 })
  }

  @Builder
  emptyView() {
    Column({ space: 12 }) {
      Column({ space: 10 }) {
        Text('＋')
          .fontSize(22)
          .fontColor(Theme.sub)
          .width(52)
          .height(52)
          .textAlign(TextAlign.Center)
          .borderRadius(26)
          .backgroundColor(Theme.card2)

        Text('添加视频')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
          .margin({ top: 4 })
        Text('支持 mp4 / mov / mkv，可多选 2～50 段')
          .fontSize(11.5)
          .fontColor(Theme.dim)
      }
      .width('100%')
      .height(216)
      .borderRadius(16)
      .border({ width: 1, color: Theme.line, style: BorderStyle.Dashed })
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.sheet = 1;
      })

      Column({ space: 7 }) {
        Text('拼接要点').fontSize(11).fontColor(Theme.dim).margin({ bottom: 2 })
        Text('· 每段可单独设起止，只截取这一段参与拼接')
          .fontSize(11.5).fontColor(Theme.sub).lineHeight(17)
        Text('· 规格不一致会自动重编码到统一规格，耗时随片长增加')
          .fontSize(11.5).fontColor(Theme.sub).lineHeight(17)
        Text('· 全程本机处理，不上传云端')
          .fontSize(11.5).fontColor(Theme.sub).lineHeight(17)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding(14)
      .backgroundColor(Theme.card)
      .borderRadius(14)
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
    .margin({ top: 18 })
  }

  @Builder
  listItem(it: CItem, i: number) {
    Row({ space: 10 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        if (it.thumb !== null) {
          Image(it.thumb)
            .width(96)
            .height(54)
            .objectFit(ImageFit.Cover)
            .borderRadius(8)
        } else {
          Column()
            .width(96)
            .height(54)
            .borderRadius(8)
            .backgroundColor(Theme.line)
        }
        Text('▶')
          .fontSize(10)
          .fontColor('#FFFFFF')
          .width(26)
          .height(26)
          .textAlign(TextAlign.Center)
          .backgroundColor('#73000000')
          .borderRadius(13)
          .position({ x: 35, y: 14 })
        Text('' + (i + 1))
          .fontSize(10)
          .fontColor(Theme.onAccent)
          .fontWeight(FontWeight.Bold)
          .width(18)
          .height(18)
          .textAlign(TextAlign.Center)
          .borderRadius(9)
          .backgroundColor(Theme.accent)
          .margin({ left: 5, top: 5 })
      }
      .width(96)
      .height(54)
      .onClick(() => {
        this.openOps(i);
      })

      Column({ space: 5 }) {
        Text(it.name)
          .fontSize(12)
          .fontColor(Theme.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(fmtMs(it.len()) + ' · ' + this.resTag(it)
          + (it.hasAudio ? '' : ' · 静音'))
          .fontSize(10)
          .fontColor(Theme.dim)
          .maxLines(1)
          .width('100%')
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      Row({ space: 6 }) {
        Text('↑')
          .fontSize(12)
          .fontColor(Theme.sub)
          .width(26)
          .height(26)
          .textAlign(TextAlign.Center)
          .borderRadius(13)
          .backgroundColor(Theme.line)
          .onClick(() => {
            this.move(i, -1);
          })
        Text('↓')
          .fontSize(12)
          .fontColor(Theme.sub)
          .width(26)
          .height(26)
          .textAlign(TextAlign.Center)
          .borderRadius(13)
          .backgroundColor(Theme.line)
          .onClick(() => {
            this.move(i, 1);
          })
        Text('✕')
          .fontSize(11)
          .fontColor(Theme.accent)
          .width(26)
          .height(26)
          .textAlign(TextAlign.Center)
          .borderRadius(13)
          .backgroundColor(Theme.tint('26'))
          .onClick(() => {
            this.removeAt(i);
          })
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
    .border({ width: 1, color: Theme.line })
  }

  @Builder
  bottomBar() {
    Column() {
      if (this.items.length < 2) {
        Text(this.items.length === 0 ? '还没选视频，先加两段以上再合并' : '再加一段就能合并导出')
          .fontSize(10.5)
          .fontColor(Theme.dim2)
          .margin({ bottom: 8 })
      } else if (this.busy) {
        Row() {
          Progress({ value: this.prog, total: 100, type: ProgressType.Linear })
            .color(Theme.accent)
            .backgroundColor(Theme.line)
            .layoutWeight(1)
            .height(3)
        }
        .width('100%')
        .margin({ bottom: 8 })

        Text(this.msg)
          .fontSize(11)
          .fontColor(Theme.dim)
          .margin({ bottom: 8 })
      } else {
        Text(this.lastErr.length > 0 ? '上次失败：' + this.lastErr :
          ('共 ' + this.items.length + ' 段 · 预计 ' + fmtSize(this.estBytes()) +
            (this.needUnify() ? ' · 需统一规格转码' : ' · 无损直拼')))
          .fontSize(10.5)
          .fontColor(this.lastErr.length > 0 ? Theme.red : Theme.dim2)
          .margin({ bottom: 8 })
      }

      Row() {
        Text(this.busy ? '拼接中 ' + Math.round(this.prog) + '%' :
          (this.items.length === 0 ? '选择视频' :
            (this.items.length === 1 ? '继续添加视频' : '合并导出 · ' + this.items.length + ' 段')))
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.busy ? Theme.onAccent : Theme.onAccent)
          .width('100%')
          .height(48)
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor(this.busy ? Theme.tint('BB') : Theme.accent)
          .border({ width: 1, color: Theme.accent })
      }
      .width('100%')
      .onClick(() => {
        if (this.busy) {
          return;
        }
        if (this.items.length < 2) {
          this.sheet = 1;
        } else {
          this.doExport();
        }
      })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 22, top: 12 })
    .backgroundColor(Theme.bg)
    .border({ width: { top: 1 }, color: Theme.card2 })
  }

  @Builder
  statCard() {
    Row() {
      Column({ space: 3 }) {
        Text('总时长').fontSize(10).fontColor(Theme.dim)
        Text(fmtMs(this.totalMs())).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.text)
      }
      .alignItems(HorizontalAlign.Start)

      Divider().vertical(true).height(30).color(Theme.line).margin({ left: 16, right: 16 })

      Column({ space: 3 }) {
        Text(this.items.length + ' 段 · 预计 ' + fmtSize(this.estBytes()))
          .fontSize(11.5)
          .fontColor(Theme.sub)
        Text('输出 ' + this.gTarget()[0] + '×' + this.gTarget()[1] + ' · ' +
          Math.round(this.items[0].fps > 0 ? this.items[0].fps : 30) + 'fps' +
          (this.needUnify() && this.anyPortraitMix() ? ' · 异比例补黑边' : ''))
          .fontSize(10)
          .fontColor(Theme.dim)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('规格')
        .fontSize(11)
        .fontColor(Theme.accent)
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .backgroundColor(Theme.tint('33'))
        .borderRadius(12)
        .onClick(() => {
          this.sheet = 2;
        })
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.bg2)
    .borderRadius(14)
  }

  @Builder
  sheetMask() {
    Column()
      .width('100%')
      .height('100%')
      .backgroundColor('#AA000000')
      .onClick(() => {
        this.sheet = 0;
      })
  }

  @Builder
  pickSheet() {
    Column({ space: 10 }) {
      Text('添加视频')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .margin({ top: 18, bottom: 4 })
      Row({ space: 10 }) {
        Column({ space: 6 }) {
          Text('图库').fontSize(14).fontColor(Theme.text)
          Text('从手机相册多选').fontSize(11).fontColor(Theme.dim)
        }
        .layoutWeight(1)
        .height(64)
        .justifyContent(FlexAlign.Center)
        .borderRadius(14)
        .backgroundColor(Theme.card)
        .border({ width: 1, color: Theme.card2 })
        .onClick(() => {
          this.addVideos(0);
        })
        Column({ space: 6 }) {
          Text('文件').fontSize(14).fontColor(Theme.text)
          Text('从文件管理里多选').fontSize(11).fontColor(Theme.dim)
        }
        .layoutWeight(1)
        .height(64)
        .justifyContent(FlexAlign.Center)
        .borderRadius(14)
        .backgroundColor(Theme.card)
        .border({ width: 1, color: Theme.card2 })
        .onClick(() => {
          this.addVideos(1);
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
      Text('取消')
        .fontSize(13)
        .fontColor(Theme.dim)
        .width('100%')
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.sheet = 0;
        })
    }
    .width('100%')
    .backgroundColor(Theme.bg)
    .borderRadius({ topLeft: 18, topRight: 18 })
    .padding({ bottom: 10 })
  }

  @Builder
  modeSheet() {
    Column() {
      Text('输出规格')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .margin({ top: 18, bottom: 6 })
      this.modeRow('与原片一致', '按第一段的分辨率输出', 0)
      this.modeRow('1080P', '1080×1920 / 1920×1080', 1)
      this.modeRow('720P', '720×1280 / 1280×720', 2)
      Text('取消')
        .fontSize(14)
        .fontColor(Theme.dim)
        .width('100%')
        .height(46)
        .textAlign(TextAlign.Center)
        .margin({ top: 4, bottom: 14 })
        .onClick(() => {
          this.sheet = 0;
        })
    }
    .width('100%')
    .backgroundColor(Theme.bg2)
    .borderRadius({ topLeft: 18, topRight: 18 })
  }

  @Builder
  modeRow(title: string, desc: string, mode: number) {
    Row() {
      Column({ space: 3 }) {
        Text(title).fontSize(15).fontColor(Theme.text)
        Text(desc).fontSize(10.5).fontColor(Theme.dim)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (this.outMode === mode) {
        Text('✓').fontSize(15).fontColor(Theme.accent)
      }
    }
    .width('100%')
    .padding({ left: 22, right: 22, top: 12, bottom: 12 })
    .onClick(() => {
      this.outMode = mode;
      this.sheet = 0;
    })
  }

  @Builder
  doneSheet() {
    Column() {
      Text('拼接完成')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .margin({ top: 22 })
      Text(this.items.length + ' 段 · ' + fmtMs(this.totalMs()))
        .fontSize(11.5)
        .fontColor(Theme.dim)
        .margin({ top: 6 })
      Text(fmtSize(this.resultSize))
        .fontSize(22)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.accent)
        .margin({ top: 14 })

      Row({ space: 12 }) {
        Text('另存到文件')
          .fontSize(14)
          .fontColor(Theme.sub)
          .layoutWeight(1)
          .height(46)
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor(Theme.card)
          .border({ width: 1, color: Theme.card2 })
          .onClick(() => {
            this.saveAs();
          })
        Text('完成')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.accent)
          .layoutWeight(1)
          .height(46)
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor(Theme.bg2)
          .border({ width: 1, color: Theme.accent })
          .onClick(() => {
            // 关闭结果面板但保留当前工程，方便改一改再导出
            this.sheet = 0;
          })
      }
      .width('100%')
      .padding({ left: 22, right: 22 })
      .margin({ top: 22, bottom: 26 })
    }
    .width('100%')
    .backgroundColor(Theme.bg2)
    .borderRadius({ topLeft: 18, topRight: 18 })
  }

  @Builder
  opsSheet() {
    Column() {
      if (this.opIdx >= 0 && this.opIdx < this.items.length) {
        Row() {
          Text('第 ' + (this.opIdx + 1) + ' / ' + this.items.length + ' 段')
            .fontSize(11)
            .fontColor(Theme.sub)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .backgroundColor(Theme.line)
            .borderRadius(10)
          Blank()
          Text(fmtMs(this.items[this.opIdx].len()))
            .fontSize(11)
            .fontColor(Theme.sub)
            .padding({ left: 9, right: 9, top: 4, bottom: 4 })
            .backgroundColor(Theme.line)
            .borderRadius(10)
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: 14 })

        Stack() {
          if (this.coverMap !== null) {
            Image(this.coverMap)
              .width('100%')
              .height(200)
              .objectFit(ImageFit.Contain)
              .backgroundColor('#000000')
              .borderRadius(10)
          }
          Video({
            src: 'file://' + this.items[this.opIdx].path,
            previewUri: this.coverMap !== null ? this.coverMap : ''
          })
            .width('100%')
            .height(200)
            .objectFit(ImageFit.Contain)
            .autoPlay(false)
            .controls(true)
            .borderRadius(10)
        }
        .width('100%')
        .height(200)
        .margin({ top: 8 })

        Text(this.items[this.opIdx].name)
          .fontSize(10.5)
          .fontColor(Theme.dim)
          .margin({ top: 6 })
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('86%')

        Row() {
          Text('起点').fontSize(11).fontColor(Theme.dim).width(34)
          Slider({
            value: this.trimStart,
            min: 0,
            max: Math.max(1000, this.items[this.opIdx].dur - 300),
            step: 100,
            style: SliderStyle.OutSet
          })
            .selectedColor(Theme.accent)
            .trackColor(Theme.line)
            .blockColor(Theme.accent)
            .layoutWeight(1)
            .onChange((v: number) => {
              this.trimStart = v;
            })
          Text(fmtMs(this.trimStart)).fontSize(10.5).fontColor(Theme.sub).width(56)
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        .margin({ top: 4 })

        Row() {
          Text('终点').fontSize(11).fontColor(Theme.dim).width(34)
          Slider({
            value: this.trimEnd,
            min: 300,
            max: Math.max(1000, this.items[this.opIdx].dur),
            step: 100,
            style: SliderStyle.OutSet
          })
            .selectedColor(Theme.accent)
            .trackColor(Theme.line)
            .blockColor(Theme.accent)
            .layoutWeight(1)
            .onChange((v: number) => {
              this.trimEnd = v;
            })
          Text(fmtMs(this.trimEnd)).fontSize(10.5).fontColor(Theme.sub).width(56)
            .textAlign(TextAlign.End)
        }
        .width('100%')
        .padding({ left: 18, right: 18 })

        Text('本段保留 ' + fmtMs(Math.max(0, this.trimEnd - this.trimStart))
          + ' / 原长 ' + fmtMs(this.items[this.opIdx].len()))
          .fontSize(11)
          .fontColor(Theme.dim)
          .margin({ top: 4, bottom: 10 })

        Row() {
          Column({ space: 5 }) {
            Text('⇄').fontSize(16).fontColor(Theme.text).width(50).height(50)
              .textAlign(TextAlign.Center).backgroundColor(Theme.line).borderRadius(25)
              .onClick(() => {
                this.replaceAt(this.opIdx);
              })
            Text('替换').fontSize(10.5).fontColor(Theme.dim)
          }
          .width(64)
          Column({ space: 5 }) {
            Text('↑').fontSize(16).fontColor(Theme.text).width(50).height(50)
              .textAlign(TextAlign.Center).backgroundColor(Theme.line).borderRadius(25)
              .onClick(() => {
                this.opMove(-1);
              })
            Text('上移').fontSize(10.5).fontColor(Theme.dim)
          }
          .width(64)
          Column({ space: 5 }) {
            Text('↓').fontSize(16).fontColor(Theme.text).width(50).height(50)
              .textAlign(TextAlign.Center).backgroundColor(Theme.line).borderRadius(25)
              .onClick(() => {
                this.opMove(1);
              })
            Text('下移').fontSize(10.5).fontColor(Theme.dim)
          }
          .width(64)
          Column({ space: 5 }) {
            Text('✕').fontSize(15).fontColor(Theme.red).width(50).height(50)
              .textAlign(TextAlign.Center).backgroundColor(Theme.tint('26')).borderRadius(25)
              .onClick(() => {
                this.opRemove();
              })
            Text('删除').fontSize(10.5).fontColor(Theme.dim)
          }
          .width(64)
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceEvenly)
        .margin({ top: 6, bottom: 12 })

        Row({ space: 12 }) {
          Text('取消')
            .fontSize(14)
            .fontColor(Theme.text)
            .layoutWeight(1)
            .height(44)
            .textAlign(TextAlign.Center)
            .borderRadius(22)
            .backgroundColor(Theme.line)
            .onClick(() => {
              this.opIdx = -1;
            })
          Text('确定裁剪')
            .fontSize(14)
            .fontColor(Theme.onAccent)
            .layoutWeight(1)
            .height(44)
            .textAlign(TextAlign.Center)
            .borderRadius(22)
            .backgroundColor(Theme.solid)
            .onClick(() => {
              this.applyTrim();
            })
        }
        .width('100%')
        .padding({ left: 18, right: 18 })
        .margin({ bottom: 22 })
      }
    }
    .width('100%')
    .backgroundColor(Theme.bg2)
    .borderRadius({ topLeft: 18, topRight: 18 })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.navBar()
        if (this.items.length === 0) {
          this.emptyView()
        } else {
          Scroll() {
            Column({ space: 10 }) {
              this.statCard()

              ForEach(this.items, (it: CItem, i: number) => {
                this.listItem(it, i)
              }, (it: CItem, i: number) => i + '_' + it.path + '_' + it.start + '_' + it.end + '_' +
                (it.thumb === null ? '0' : '1'))

              Row() {
                Text('＋  继续添加视频')
                  .fontSize(13)
                  .fontColor(Theme.dim)
                  .width('100%')
                  .height(56)
                  .textAlign(TextAlign.Center)
              }
              .width('100%')
              .borderRadius(12)
              .border({ width: 1.2, color: Theme.line2, style: BorderStyle.Dashed })
              .onClick(() => {
                this.sheet = 1;
              })

              Text(this.needUnify() ?
                '规格不一致的段会重新编码到统一规格，耗时随片长增加' :
                '导出时先按段剪切，再无损直拼')
                .fontSize(10)
                .fontColor(Theme.dim2)
                .margin({ top: 4 })
            }
            .width('100%')
            .padding({ left: 20, right: 20, bottom: 140 })
          }
          .width('100%')
          .layoutWeight(1)
          .scrollBar(BarState.Off)
          .margin({ top: 6 })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.bg)
      .padding({ top: this.topH })

      this.bottomBar()

      if (this.sheet > 0) {
        this.sheetMask()
      }
      if (this.sheet === 1) {
        this.pickSheet()
      }
      if (this.sheet === 2) {
        this.modeSheet()
      }
      if (this.sheet === 3) {
        this.doneSheet()
      }
      if (this.opIdx >= 0) {
        this.opsSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }
}
