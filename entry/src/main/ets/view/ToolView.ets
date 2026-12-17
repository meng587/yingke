import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { promptAction, router } from '@kit.ArkUI';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { MediaMeta } from '../model/Types';
import { NativeTool, OutFormat, TranscodeOpts } from '../service/NativeTool';
import { Exporter } from '../service/Exporter';
import { AppStore } from '../store/AppStore';
import { Theme, Fmt, IconColor } from '../common/Theme';

export interface VidTick {
  time: number;
}

export class CompressLevel {
  label: string = '';
  desc: string = '';
  maxHeight: number = 720;
  bitrate: number = 2000;
  audioBitrate: number = 128;
}

@Component
export struct ToolView {
  @State srcPath: string = '';
  @State srcName: string = '';
  @State hasSrc: boolean = false;
  @State meta: MediaMeta = new MediaMeta();
  @State mode: string = 'clip';
  @State clipStart: number = 0;
  @State clipEnd: number = 0;
  @State level: number = 0;
  @State fmtIndex: number = 0;
  @State running: boolean = false;
  @State progress: number = 0;
  @State resultPath: string = '';
  @State resultSize: number = 0;
  @State showPreview: boolean = false;
  @State message: string = '';
  /** false=工具首页（hub） true=参数二级页 */
  @State paramOpen: boolean = false;
  /** 压缩参数：保持原分辨率 / 保留原声 */
  @State keepRes: boolean = true;
  @State keepAudio: boolean = true;
  /** 预览播放位置（秒） */
  @State curTime: number = 0;
  @State playing: boolean = false;
  @State loopSel: boolean = true;
  /** 帧条缩略图：进入页面抽 8 帧缓存到内存 */
  @State thumbs: image.PixelMap[] = [];
  /** 时间轴可视宽度（vp），把手拖动换算用 */
  @State trackW: number = 0;
  /** 从任务页左滑「编辑」带过来的视频（沙箱内路径 + 显示名） */
  @Prop extPath: string = '';
  @Prop extName: string = '';
  @Prop @Watch('onExtTick') extTick: number = 0;
  onScrollDir: (down: boolean) => void = () => {
  };
  private scrollAcc: number = 0;

  /** 滚动方向累积：内容下滑（手指上滑）收起 Dock，下拉时重新露出；轻微抖动不触发 */
  private reportScroll(dy: number): void {
    this.scrollAcc = this.scrollAcc + dy;
    if (this.scrollAcc > 14) {
      this.scrollAcc = 0;
      this.onScrollDir(true);
    } else if (this.scrollAcc < -14) {
      this.scrollAcc = 0;
      this.onScrollDir(false);
    }
  }


  private vc: VideoController = new VideoController();
  private sc: Scroller = new Scroller();
  private seekGuardUntil: number = 0;
  private seekTarget: number = 0;
  private dragBase: number = 0;
  /** 当前拖动的是哪一端：0 起点 / 1 终点 */
  private dragWhich: number = 0;
  /** 点「剪辑」且还没有源：选完片直接进编辑器（与任务页「编辑」同一条路） */
  private pendingEditor: boolean = false;
  private lastSeekAt: number = 0;

  private levels: CompressLevel[] = [
    ToolView.mkLevel('原画', '保留细节', 0, 6000, 192),
    ToolView.mkLevel('均衡', '推荐', 720, 2000, 128),
    ToolView.mkLevel('最小', '体积优先', 480, 900, 64)
  ];

  private formats: string[] = ['MP4', 'FLV', 'M4A 音频'];

  static mkLevel(label: string, desc: string, h: number, br: number, abr: number): CompressLevel {
    const l = new CompressLevel();
    l.label = label;
    l.desc = desc;
    l.maxHeight = h;
    l.bitrate = br;
    l.audioBitrate = abr;
    return l;
  }

  /** 总时长（秒），最小 1 秒，避免除零 */
  dur(): number {
    // probe 返回的 duration 单位为微秒
    const d: number = this.meta.duration > 0 ? this.meta.duration / 1000000 : 1;
    return d < 1 ? 1 : d;
  }

  /** mm:ss.d 时间码，等宽不抖宽 */
  static tc(sec: number): string {
    const s: number = sec < 0 ? 0 : sec;
    const m: number = Math.floor(s / 60);
    const r: number = s - m * 60;
    const rs: string = r < 10 ? '0' + r.toFixed(1) : r.toFixed(1);
    const ms: string = m < 10 ? '0' + m : '' + m;
    return ms + ':' + rs;
  }

  aboutToAppear(): void {
    // 首次进入该页时 props 已就绪，@Watch 不会触发，这里补一次
    this.onExtTick();
  }

  async pickVideo(): Promise<void> {
    try {
      const ctx = AppStore.context;
      if (ctx === null) {
        return;
      }
      const dp: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['.mp4', '.mov', '.mkv', '.ts', '.flv', '.m4v', '.3gp'];
      const uris: string[] = await dp.select(opt);
      if (uris.length === 0) {
        this.pendingEditor = false;
        return;
      }
      const name: string = uris[0].substring(uris[0].lastIndexOf('/') + 1);
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e) {
        // ignore
      }
      const dst: string = dir + '/src_' + Date.now() + '.mp4';
      this.resultPath = '';
      this.message = '正在读取视频信息…';
      const local: string = await Exporter.importTo(uris[0], dst);
      await this.loadLocal(local, name);
    } catch (e) {
      this.message = '选择文件失败：' + JSON.stringify(e);
    }
  }

  /** 任务页左滑「编辑」进来时触发：直接用沙箱里的成品，不复制 */
  onExtTick(): void {
    if (this.extTick <= 0 || this.extPath.length === 0) {
      return;
    }
    this.paramOpen = false;
    this.loadLocal(this.extPath, this.extName.length > 0 ? this.extName : '任务视频.mp4');
  }

  /** 统一入口：读元信息、重置选区、抽缩略 */
  async loadLocal(local: string, name: string): Promise<void> {
    this.resultPath = '';
    this.message = '正在读取视频信息…';
    this.srcPath = local;
    this.srcName = name;
    const meta: MediaMeta | null = NativeTool.probe(local);
    if (meta === null) {
      this.message = '无法识别该视频（可能是不支持的封装格式）';
      this.hasSrc = false;
      return;
    }
    this.meta = meta;
    this.hasSrc = true;
    this.message = '';
    const durSec: number = meta.duration > 0 ? meta.duration / 1000000 : 0;
    this.clipStart = 0;
    this.clipEnd = durSec < 1 ? 1 : durSec;
    this.curTime = 0;
    this.playing = false;
    if (!this.paramOpen) {
      this.mode = 'clip';
    }
    this.makeThumbs();
    // 选完片先 seek 一次，让预览面出首帧（Video 不自带首帧渲染）
    setTimeout(() => {
      this.seekNow(0);
    }, 200);
    if (this.pendingEditor) {
      this.pendingEditor = false;
      setTimeout(() => {
        router.pushUrl({ url: 'pages/Editor', params: { path: this.srcPath, name: this.srcName } });
      }, 120);
    }
  }

  /** 抽 8 帧缩略；失败只是没有缩略，不影响剪辑与导出 */
  async makeThumbs(): Promise<void> {
    if (this.srcPath.length === 0) {
      return;
    }
    this.thumbs = [];
    const arr: image.PixelMap[] = [];
    let gen: media.AVImageGenerator | null = null;
    let fd: number = -1;
    try {
      const g: media.AVImageGenerator = await media.createAVImageGenerator();
      gen = g;
      const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
      fd = f.fd;
      const st: fs.Stat = fs.statSync(this.srcPath);
      const src: media.AVFileDescriptor = { fd: fd, offset: 0, length: st.size };
      gen.fdSrc = src;
      const totalUs: number = Math.floor(this.dur() * 1000000);
      const param: media.PixelMapParams = { width: 120, height: 120 };
      for (let i = 0; i < 8; i++) {
        const t: number = Math.floor(totalUs * (i + 0.5) / 8);
        try {
          const pm: image.PixelMap = await g.fetchFrameByTime(t,
            media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, param);
          arr.push(pm);
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'thumb %{public}d fail', i);
        }
      }
      if (arr.length > 0) {
        this.thumbs = arr;
      }
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'thumbs unavailable');
    } finally {
      if (gen !== null) {
        try {
          gen.release();
        } catch (e) {
          // ignore
        }
      }
      if (fd >= 0) {
        try {
          fs.closeSync(fd);
        } catch (e) {
          // ignore
        }
      }
    }
  }

  /** 拖动时间轴：60ms 节流把画面跳到该帧 */
  seekTo(t: number): void {
    let v: number = t < 0 ? 0 : t;
    if (v > this.dur()) {
      v = this.dur();
    }
    this.curTime = v;
    const now: number = Date.now();
    if (now - this.lastSeekAt >= 60) {
      this.lastSeekAt = now;
      try {
        this.vc.setCurrentTime(v);
      } catch (e) {
        // ignore
      }
    }
  }

  /** 松手后精确落帧 */
  seekNow(t: number): void {
    let v: number = t < 0 ? 0 : t;
    if (v > this.dur()) {
      v = this.dur();
    }
    this.curTime = v;
    this.lastSeekAt = Date.now();
    this.seekGuardUntil = Date.now() + 600;
    this.seekTarget = v;
    try {
      this.vc.setCurrentTime(v);
    } catch (e) {
      // ignore
    }
  }

  /** 播放 / 暂停；只在 [起点,终点] 内播 */
  togglePlay(): void {
    if (!this.hasSrc) {
      return;
    }
    if (this.playing) {
      this.playing = false;
      try {
        this.vc.pause();
      } catch (e) {
        // ignore
      }
      return;
    }
    let from: number = this.curTime;
    if (from < this.clipStart || from >= this.clipEnd) {
      from = this.clipStart;
    }
    this.playing = true;
    try {
      this.vc.setCurrentTime(from);
      this.vc.start();
    } catch (e) {
      this.playing = false;
    }
  }

  /** 播放进度回调：到终点自动回起点，循环选中段 */
  onTick(t: number): void {
    // seek 过程中 Video 会上报旧位置（常见 0），保护窗口内忽略掉
    if (Date.now() < this.seekGuardUntil && Math.abs(t - this.seekTarget) > 0.4) {
      return;
    }
    this.curTime = t;
    if (this.playing && this.loopSel && t >= this.clipEnd - 0.05) {
      try {
        this.vc.setCurrentTime(this.clipStart);
      } catch (e) {
        // ignore
      }
    }
  }

  reset(): void {
    this.clipStart = 0;
    this.clipEnd = this.dur();
    this.curTime = 0;
    this.playing = false;
    try {
      this.vc.pause();
      this.vc.setCurrentTime(0);
    } catch (e) {
      // ignore
    }
  }

  baseName(): string {
    const n: string = this.srcName.length > 0 ? this.srcName : 'video';
    const i: number = n.lastIndexOf('.');
    return i > 0 ? n.substring(0, i) : n;
  }

  outName(): string {
    const suffix: string = this.mode === 'compress' ? '_compressed'
      : (this.mode === 'convert' ? (this.fmtIndex === 2 ? '_audio' : '_remux') : '_clip');
    const ext: string = this.mode === 'convert' ? (this.fmtIndex === 1 ? 'flv' : (this.fmtIndex === 2 ? 'm4a' : 'mp4')) : 'mp4';
    return this.baseName() + suffix + '.' + ext;
  }

  dstFor(ext: string): string {
    const dir: string = AppStore.outputDir();
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
    let name: string = this.outName();
    if (ext !== 'mp4') {
      name = name.substring(0, name.lastIndexOf('.')) + '.' + ext;
    }
    let dst: string = dir + '/' + name;
    if (fs.accessSync(dst)) {
      dst = dir + '/' + this.baseName() + '_' + Date.now() + '.' + ext;
    }
    return dst;
  }

  srcBytes(): number {
    return this.srcPath.length > 0 ? NativeTool.fileSize(this.srcPath) : 0;
  }

  /** 压缩后预估体积（字节）：时长 ×（视频码率+音频码率）/8 */
  estBytes(): number {
    const l: CompressLevel = this.levels[this.level];
    const abr: number = this.keepAudio ? l.audioBitrate : 0;
    return Math.floor(this.dur() * (l.bitrate + abr) * 1000 / 8);
  }

  estRatio(): number {
    const src: number = this.srcBytes();
    if (src <= 0) {
      return 0;
    }
    return Math.min(100, Math.max(1, Math.round(this.estBytes() * 100 / src)));
  }

  /** 功能优先：先选功能进参数页，源在页内再选 */
  /** 每个功能独立：进入功能时清空上一次留下的源与结果 */
  clearSrc(): void {
    this.playing = false;
    try {
      this.vc.pause();
    } catch (e) {
      // ignore
    }
    this.srcPath = '';
    this.srcName = '';
    this.hasSrc = false;
    this.meta = new MediaMeta();
    this.thumbs = [];
    this.clipStart = 0;
    this.clipEnd = 0;
    this.curTime = 0;
    this.resultPath = '';
    this.resultSize = 0;
    this.progress = 0;
    this.message = '';
    this.pendingEditor = false;
  }

  openParams(m: string): void {
    if (this.running) {
      return;
    }
    this.clearSrc();
    this.mode = m;
    this.paramOpen = true;
  }

  async run(): Promise<void> {
    if (!this.hasSrc || this.running) {
      return;
    }
    this.running = true;
    this.progress = 0;
    this.message = '处理中…';
    this.resultPath = '';
    // 处理前先把预览停住，避免和原生转码抢解码器
    this.playing = false;
    try {
      this.vc.pause();
    } catch (e) {
      // ignore
    }

    const onProg = (p: number) => {
      this.progress = p;
    };

    try {
      let dst: string = '';
      let err: string = '';
      if (this.mode === 'clip') {
        const startMs: number = Math.floor(this.clipStart * 1000);
        const endMs: number = Math.floor(this.clipEnd * 1000);
        if (endMs - startMs < 1000) {
          throw new Error('剪辑区间至少 1 秒');
        }
        dst = this.dstFor('mp4');
        err = await NativeTool.remux(this.srcPath, dst, startMs, endMs, OutFormat.MP4, onProg);
      } else if (this.mode === 'compress') {
        dst = this.dstFor('mp4');
        const l: CompressLevel = this.levels[this.level];
        const maxH: number = (this.keepRes || l.maxHeight === 0) ? 0 : l.maxHeight;
        const abr: number = this.keepAudio ? l.audioBitrate : 0;
        const opts: TranscodeOpts = this.buildTranscode(maxH, l.bitrate, abr,
          OutFormat.MP4, 'video/avc', 'audio/aac');
        err = await NativeTool.transcode(this.srcPath, dst, opts, onProg);
      } else {
        const fi: number = this.fmtIndex;
        if (fi === 0) {
          dst = this.dstFor('mp4');
          err = await NativeTool.remux(this.srcPath, dst, 0, 0, OutFormat.MP4, onProg);
        } else if (fi === 1) {
          dst = this.dstFor('flv');
          err = await NativeTool.remux(this.srcPath, dst, 0, 0, OutFormat.FLV, onProg);
        } else {
          dst = this.dstFor('m4a');
          err = await NativeTool.remuxAudio(this.srcPath, dst, onProg);
        }
      }

      if (err.length > 0) {
        if (err === 'cancelled') {
          this.message = '已取消';
        } else {
          this.message = '处理失败：' + err;
        }
        this.running = false;
        return;
      }
      this.resultPath = dst;
      this.resultSize = NativeTool.fileSize(dst);
      this.progress = 100;
      this.message = '';
      setTimeout(() => {
        this.sc.scrollEdge(Edge.Bottom);
      }, 60);
      promptAction.showToast({ message: '已生成 · ' + Fmt.size(this.resultSize) });
    } catch (e) {
      const er = e as Error;
      this.message = '处理异常：' + er.message;
    } finally {
      this.running = false;
    }
  }

  buildTranscode(maxH: number, bitrate: number, audioBr: number, fmt: number,
                 vmime: string, amime: string): TranscodeOpts {
    let w: number = this.meta.width;
    let h: number = this.meta.height;
    if (h > maxH) {
      const scale: number = maxH / h;
      w = Math.round(w * scale);
      h = maxH;
    }
    w = w % 2 === 0 ? w : w - 1;
    h = h % 2 === 0 ? h : h - 1;
    const opts: TranscodeOpts = {
      width: w,
      height: h,
      videoBitrate: bitrate * 1000,
      audioBitrate: audioBr * 1000,
      outFormat: fmt,
      videoMime: vmime,
      audioMime: amime
    };
    return opts;
  }

  cancel(): void {
    NativeTool.cancel();
  }

  async exportResult(): Promise<void> {
    if (this.resultPath.length === 0) {
      return;
    }
    try {
      const name: string = 'shiyi_' + Date.now() + this.resultPath.substring(this.resultPath.lastIndexOf('.'));
      const uri: string = await Exporter.saveAs(this.resultPath, name);
      if (uri.length > 0) {
        promptAction.showToast({ message: '已导出' });
      }
    } catch (e) {
      promptAction.showToast({ message: '导出失败' });
    }
  }

  @Builder
  modeTab(key: string, label: string) {
    Text(label)
      .fontSize(13)
      .fontColor(this.mode === key ? Theme.onAccent : Theme.sub)
      .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      .backgroundColor(this.mode === key ? Theme.accent : Theme.card2)
      .borderRadius(9)
      .onClick(() => {
        if (!this.running) {
          this.mode = key;
        }
      })
  }

  /** 预览面：未选视频给选择入口；选了就放播放器，拖把手画面实时跟手 */
  @Builder
  previewArea() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.hasSrc) {
        Video({ src: 'file://' + this.srcPath, controller: this.vc })
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .autoPlay(false)
          .controls(false)
          .loop(false)
          .onUpdate((e?: VidTick) => {
            if (e !== undefined) {
              this.onTick(e.time);
            }
          })
          .onStart(() => {
            this.playing = true;
          })
          .onPause(() => {
            this.playing = false;
          })
          .onFinish(() => {
            this.playing = false;
          })
          .onClick(() => {
            this.togglePlay();
          })
      } else {
        Column({ space: 8 }) {
          Text('＋').fontSize(26).fontColor(Theme.sub)
          Text('选择视频开始剪辑').fontSize(12).fontColor(Theme.sub)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          this.pickVideo();
        })
      }

      // 左上时间码 / 右上画幅
      Row() {
        if (this.hasSrc) {
          Row({ space: 5 }) {
            Circle({ width: 5, height: 5 }).fill(this.playing ? Theme.green : '#55FFFFFF')
            Text(ToolView.tc(this.curTime) + ' / ' + ToolView.tc(this.dur()))
              .fontSize(10)
              .fontColor('#CCFFFFFF')
          }
        }
        Blank()
        if (this.meta.width > 0) {
          Text(this.meta.width + '×' + this.meta.height + ' · ' +
            (this.meta.width >= this.meta.height ? '16:9' : '9:16'))
            .fontSize(10)
            .fontColor('#CCFFFFFF')
        }
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 8 })
    }
    .width('100%')
    .height(240)
    .backgroundColor('#07080B')
    .borderRadius(14)
    .border({ width: 1, color: Theme.line })
    .clip(true)
  }

  /** 帧条 46：8 格等分，选中段描边高亮，点击即 seek */
  @Builder
  frameStrip() {
    Column({ space: 6 }) {
      Row() {
        Text('帧条 · 8 格等分，各 ' + ToolView.tc(this.dur() / 8))
          .fontSize(10)
          .fontColor(Theme.dim)
        Blank()
        Text('选中 ' + ToolView.tc(this.clipStart) + ' – ' + ToolView.tc(this.clipEnd))
          .fontSize(10)
          .fontColor(Theme.sub)
      }
      .width('100%')

      Stack({ alignContent: Alignment.TopStart }) {
        Row({ space: 2 }) {
          ForEach(this.thumbs, (pm: image.PixelMap, i: number) => {
            Image(pm)
              .layoutWeight(1)
              .height(46)
              .objectFit(ImageFit.Cover)
              .borderRadius(3)
          }, (pm: image.PixelMap, i: number) => 'th' + i)
        }
        .width('100%')
        .height(46)
        .backgroundColor(Theme.card2)
        .borderRadius(4)
        .clip(true)

        Row()
          .width(((this.clipEnd - this.clipStart) / this.dur() * 100).toFixed(1) + '%')
          .height(46)
          .border({ width: 2, color: Theme.accent })
          .borderRadius(4)
          .position({
            x: (this.clipStart / this.dur() * this.trackW).toFixed(1),
            y: 0
          })
      }
      .width('100%')
      .height(46)
      .onAreaChange((o: Area, n: Area) => {
        const w: number = Number(n.width);
        if (w > 0) {
          this.trackW = w;
        }
      })
      .onClick((e: ClickEvent) => {
        if (!this.hasSrc) {
          return;
        }
        const w: number = this.trackW > 0 ? this.trackW : 328;
        this.seekNow(e.x / w * this.dur());
      })
    }
    .width('100%')
  }

  /** 时间轴 40：轨道 4 + 选段着色 + 双把手（88×48 大热区）+ 游标 */
  @Builder
  rangeTrack() {
    Column({ space: 6 }) {
      Stack({ alignContent: Alignment.TopStart }) {
        Row()
          .width('100%')
          .height(4)
          .backgroundColor(Theme.line)
          .borderRadius(2)
          .position({ x: 0, y: 18 })

        Row()
          .width(((this.clipEnd - this.clipStart) / this.dur() * 100).toFixed(1) + '%')
          .height(4)
          .backgroundColor(Theme.accent)
          .borderRadius(2)
          .position({
            x: (this.clipStart / this.dur() * this.trackW).toFixed(1),
            y: 18
          })

        Row()
          .width(2)
          .height(18)
          .backgroundColor(Theme.green)
          .position({
            x: Math.max(0, this.curTime / this.dur() * this.trackW - 1).toFixed(1),
            y: 11
          })

        // 左手把
        Stack() {
          Circle({ width: 16, height: 16 }).fill(Theme.accent)
          Circle({ width: 4, height: 8 }).fill('#FFFFFF')
        }
        .width(88)
        .height(48)
        .position({
          x: Math.max(0, this.clipStart / this.dur() * (this.trackW - 44) - 16).toFixed(1),
          y: -4
        })
        .parallelGesture(
          PanGesture({ fingers: 1, distance: 1 })
            .onActionStart(() => {
              this.dragWhich = 0;
              this.dragBase = this.clipStart;
            })
            .onActionUpdate((e: GestureEvent) => {
              const w: number = this.trackW > 0 ? this.trackW : 328;
              let v: number = this.dragBase + e.offsetX / w * this.dur();
              if (v < 0) {
                v = 0;
              }
              if (v > this.clipEnd - 1) {
                v = this.clipEnd - 1;
              }
              this.clipStart = v;
              this.seekTo(v);
            })
            .onActionEnd(() => {
              this.seekNow(this.clipStart);
            })
        )

        // 右手把
        Stack() {
          Circle({ width: 16, height: 16 }).fill(Theme.accent2)
          Circle({ width: 4, height: 8 }).fill('#FFFFFF')
        }
        .width(88)
        .height(48)
        .position({
          x: Math.max(0, this.clipEnd / this.dur() * (this.trackW - 44) - 16).toFixed(1),
          y: -4
        })
        .parallelGesture(
          PanGesture({ fingers: 1, distance: 1 })
            .onActionStart(() => {
              this.dragWhich = 1;
              this.dragBase = this.clipEnd;
            })
            .onActionUpdate((e: GestureEvent) => {
              const w: number = this.trackW > 0 ? this.trackW : 328;
              let v: number = this.dragBase + e.offsetX / w * this.dur();
              if (v > this.dur()) {
                v = this.dur();
              }
              if (v < this.clipStart + 1) {
                v = this.clipStart + 1;
              }
              this.clipEnd = v;
              this.seekTo(v);
            })
            .onActionEnd(() => {
              this.seekNow(this.clipEnd);
            })
        )
      }
      .width('100%')
      .height(44)
      .onAreaChange((o: Area, n: Area) => {
        const w: number = Number(n.width);
        if (w > 0) {
          this.trackW = w;
        }
      })
      .onClick((e: ClickEvent) => {
        if (!this.hasSrc) {
          return;
        }
        const w: number = this.trackW > 0 ? this.trackW : 328;
        this.seekNow(e.x / w * this.dur());
      })

      Row() {
        Text('起点 ' + ToolView.tc(this.clipStart)).fontSize(10).fontColor(Theme.dim)
        Blank()
        Text('时长 ' + ToolView.tc(this.clipEnd - this.clipStart)).fontSize(10).fontColor(Theme.sub)
        Blank()
        Text('终点 ' + ToolView.tc(this.clipEnd)).fontSize(10).fontColor(Theme.dim)
      }
      .width('100%')
    }
    .width('100%')
  }

  recents(): string[] {
    const dir: string = AppStore.outputDir();
    const out: string[] = [];
    try {
      if (!fs.accessSync(dir)) {
        return out;
      }
      const names: string[] = fs.listFileSync(dir);
      const pairs: string[] = [];
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (n.endsWith('.mp4') || n.endsWith('.flv') || n.endsWith('.m4a')) {
          /* 导入的源片（src_ 前缀）是素材不是成品，不进列表 */
          if (n.indexOf('src_') === 0) {
            continue;
          }
          const st = fs.statSync(dir + '/' + n);
          /* 0 字节的是导出失败留下的空壳，不进列表 */
          if (st.size <= 0) {
            continue;
          }
          pairs.push(('' + st.mtime) + '|' + n);
        }
      }
      pairs.sort();
      for (let j = pairs.length - 1; j >= 0 && out.length < 5; j--) {
        out.push(pairs[j].substring(pairs[j].indexOf('|') + 1));
      }
    } catch (e) {
      // ignore
    }
    return out;
  }

  /** 工具图标资源：可着色 SVG，颜色由 fillColor 跟随主题主色 */
  iconRes(kind: string): Resource {
    if (kind === 'edit') {
      return $r('app.media.ti_edit');
    }
    if (kind === 'crop') {
      return $r('app.media.ti_crop');
    }
    if (kind === 'concat') {
      return $r('app.media.ti_concat');
    }
    if (kind === 'water') {
      return $r('app.media.ti_water');
    }
    if (kind === 'compress') {
      return $r('app.media.ti_compress');
    }
    if (kind === 'remux') {
      return $r('app.media.ti_remux');
    }
    if (kind === 'audio') {
      return $r('app.media.ti_audio');
    }
    return $r('app.media.ti_cover');
  }

  @Builder
  toolIcon(kind: string, size: number) {
    Image(this.iconRes(kind))
      .width(size)
      .height(size)
      .objectFit(ImageFit.Contain)
      .fillColor(IconColor.tool(kind))
  }

  @Builder
  grpLabel(t: string) {
    Row() {
      Text(t).fontSize(12).fontColor(Theme.dim)
      Blank()
    }
    .width('100%')
    .padding({ left: 2 })
    .margin({ top: 2 })
  }

  @Builder
  leadRow() {
    Row({ space: 10 }) {
      Row() {
        Column({ space: 0 }) {
          this.toolIcon('edit', 30)
          Text('剪辑')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .width('100%')
            .margin({ top: 22 })
          Text('导入 → 剪一刀 → 导出')
            .fontSize(10.5)
            .fontColor(Theme.dim)
            .width('100%')
            .maxLines(1)
            .margin({ top: 4 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text('›')
          .fontSize(22)
          .fontColor(IconColor.tool('edit'))
          .margin({ left: 4 })
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 14, right: 12 })
      .alignItems(VerticalAlign.Center)
      .backgroundColor(Theme.card)
      .borderRadius(12)
      .onClick(() => {
        this.clearSrc();
        router.pushUrl({ url: 'pages/Editor' });
      })

      Column({ space: 0 }) {
        this.toolIcon('crop', 24)
        Text('裁剪画幅')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
          .width('100%')
          .margin({ top: 18 })
        Text('9:16 · 1:1 直接裁')
          .fontSize(10.5)
          .fontColor(Theme.dim)
          .width('100%')
          .maxLines(1)
          .margin({ top: 4 })
      }
      .width('34%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
      .justifyContent(FlexAlign.Center)
      .padding(14)
      .backgroundColor(Theme.card)
      .borderRadius(12)
      .onClick(() => {
        this.clearSrc();
        router.pushUrl({ url: 'pages/Crop' });
      })
    }
    .width('100%')
    .height(112)
  }

  @Builder
  toolCard(icon: string, title: string, desc: string, ready: boolean, onTap: () => void) {
    Column({ space: 0 }) {
      this.toolIcon(icon, 26)

      Text(title)
        .fontSize(13)
        .fontWeight(FontWeight.Medium)
        .fontColor(ready ? Theme.text : Theme.dim2)
        .width('100%')
        .margin({ top: 15 })
      Text(desc)
        .fontSize(10.5)
        .fontColor(ready ? Theme.dim : Theme.dim2)
        .width('100%')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 4 })
    }
    .width('47.8%')
    .height(100)
    .alignItems(HorizontalAlign.Start)
    .margin({ bottom: 6 })
    .padding(10)
    .backgroundColor(Theme.card)
    .borderRadius(12)
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  navBar(title: string, back: boolean) {
    Row() {
      if (back) {
        Text('‹')
          .fontSize(26)
          .fontColor(Theme.text)
          .width(40)
          .textAlign(TextAlign.Start)
          .onClick(() => {
            this.paramOpen = false;
          })
      } else {
        Text('').width(40)
      }
      Blank()
      Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.text)
      Blank()
      Text('').width(40)
    }
    .width('100%')
    .height(44)
    .padding({ top: 6 })
  }

  @Builder
  fileCard(compact: boolean) {
    Row({ space: 12 }) {
      Stack() {
        if (this.thumbs.length > 0) {
          Image(this.thumbs[0]).width('100%').height('100%').objectFit(ImageFit.Cover)
        } else {
          Text('视').fontSize(18).fontColor(Theme.accent)
            .width('100%').height('100%').textAlign(TextAlign.Center).backgroundColor(Theme.card2)
        }
      }
      .width(compact ? 56 : 68)
      .height(compact ? 56 : 68)
      .borderRadius(8)
      .clip(true)

      Column({ space: 4 }) {
        Text(this.hasSrc ? this.srcName : '还没有选片')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        Text(this.hasSrc
          ? (Fmt.size(this.srcBytes()) + ' · ' + ToolView.tc(this.dur()) + ' · ' + this.meta.width + '×' + this.meta.height)
          : '选一段本地视频，本机处理')
          .fontSize(10.5)
          .fontColor(Theme.dim)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
        if (!compact || !this.hasSrc) {
          Text(this.hasSrc ? '更换' : '选择视频')
            .fontSize(10)
            .fontColor(Theme.accent)
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .backgroundColor(Theme.soft('33'))
            .borderRadius(9)
            .margin({ top: 2 })
            .onClick(() => {
              if (!this.running) {
                this.pickVideo();
              }
            })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(Theme.card)
    .borderRadius(12)
    .onClick(() => {
      if (!this.hasSrc && !this.running) {
        this.pickVideo();
      }
    })
  }

  build() {
    Stack() {
      Scroll(this.sc) {
        Column({ space: 12 }) {
          if (!this.paramOpen) {
            // ===== 工具首页 =====
            this.navBar('工具', false)
            Blank().height(6)

            this.grpLabel('剪辑与处理')
            this.leadRow()

            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
              this.toolCard('concat', '拼接合并', '多段首尾相接', true, () => {
                this.clearSrc();
                router.pushUrl({ url: 'pages/Concat' });
              })
              this.toolCard('water', '去水印区域', '框图覆盖，一键盖住', true, () => {
                router.pushUrl({ url: 'pages/Watermark' });
              })
            }
            .width('100%')

            this.grpLabel('转换与输出')

            Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
              this.toolCard('compress', '压缩体积', '体积减半，画质略降', true, () => {
                this.openParams('compress');
              })
              this.toolCard('remux', '转封装', '换容器，不重编码', true, () => {
                this.fmtIndex = 0;
                this.openParams('convert');
              })
              this.toolCard('audio', '提取音频', '导出 M4A 当配乐', true, () => {
                this.fmtIndex = 2;
                this.openParams('convert');
              })
              this.toolCard('cover', '导出封面', '抽帧存 PNG', true, () => {
                router.pushUrl({ url: 'pages/Cover' });
              })
            }
            .width('100%')


            Row({ space: 8 }) {
              Text('◎').fontSize(13).fontColor(Theme.dim)
              Text('全部在本机处理，不上传云端')
                .fontSize(11)
                .fontColor(Theme.sub)
                .maxLines(1)
                .layoutWeight(1)
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 10, bottom: 10 })
            .backgroundColor(Theme.dark ? Theme.bg2 : Theme.card2)
            .borderRadius(12)
            .border({ width: 1, color: Theme.dark ? Theme.bg2 : Theme.line })
            .margin({ top: 2 })

            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(11)
                .fontColor(Theme.sub)
                .width('100%')
                .padding(10)
                .backgroundColor(Theme.dark ? Theme.bg2 : Theme.card2)
                .borderRadius(10)
            }
          } else {
            // ===== 参数二级页 =====
            this.navBar(this.mode === 'compress' ? '压缩' : '转封装', true)
            this.fileCard(true)

            if (this.mode === 'compress') {
              Text('压缩档位').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.text).width('100%')

              Row({ space: 8 }) {
                ForEach(this.levels, (l: CompressLevel, i: number) => {
                  Column({ space: 4 }) {
                    Text(l.label).fontSize(13).fontColor(this.level === i ? Theme.accent : Theme.text).width('100%')
                    Text(l.desc).fontSize(10).fontColor(Theme.dim).width('100%')
                    Text(ToolView.mkPct(i)).fontSize(10).fontColor(this.level === i ? Theme.accent : Theme.sub).width('100%')
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  .padding(12)
                  .backgroundColor(this.level === i ? Theme.soft('33') : Theme.card)
                  .borderRadius(12)
                  .border({ width: 1, color: this.level === i ? Theme.tint('66') : Theme.line })
                  .onClick(() => {
                    this.level = i;
                  })
                }, (l: CompressLevel) => l.label)
              }
              .width('100%')

              Row() {
                Text('码率').fontSize(11).fontColor(Theme.sub)
                Blank()
                Text((this.levels[this.level].bitrate / 1000).toFixed(1) + ' Mbps')
                  .fontSize(12)
                  .fontColor(Theme.text)
              }
              .width('100%')

              Slider({
                value: this.levels[this.level].bitrate,
                min: 800,
                max: 8000,
                step: 100
              })
                .width('100%')
                .selectedColor(Theme.accent)
                .blockColor(Theme.accent)
                .trackColor(Theme.line)
                .onChange((v: number) => {
                  this.levels[this.level].bitrate = Math.round(v);
                  this.levels = this.levels.slice(0);
                })

              Column({ space: 10 }) {
                Text('预估输出').fontSize(10.5).fontColor(Theme.dim).width('100%')
                if (!this.hasSrc) {
                  Text('选片后显示预估体积')
                    .fontSize(10.5)
                    .fontColor(Theme.dim)
                    .width('100%')
                } else {
                  Row({ space: 8 }) {
                    Stack({ alignContent: Alignment.Start }) {
                      Row().width('100%').height(8).backgroundColor(Theme.line).borderRadius(4)
                      Row().width('100%').height(8).backgroundColor(Theme.line2).borderRadius(4)
                    }
                    .layoutWeight(1)
                    Stack({ alignContent: Alignment.Start }) {
                      Row().width('100%').height(8).backgroundColor(Theme.line).borderRadius(4)
                      Row().width(this.estRatio() + '%').height(8).backgroundColor(Theme.accent).borderRadius(4)
                    }
                    .layoutWeight(1)
                  }
                  .width('100%')
                  Row() {
                    Text('原始 ' + Fmt.size(this.srcBytes())).fontSize(10).fontColor(Theme.sub)
                    Blank()
                    Text('压缩后 ' + Fmt.size(this.estBytes())).fontSize(10).fontColor(Theme.accent)
                  }
                  .width('100%')
                }
              }
              .width('100%')
              .padding(14)
              .backgroundColor(Theme.card)
              .borderRadius(12)

              Text('选项').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.text).width('100%')

              Row() {
                Text('保持原分辨率').fontSize(13).fontColor(Theme.text)
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.keepRes })
                  .selectedColor(Theme.accent)
                  .onChange((v: boolean) => {
                    this.keepRes = v;
                  })
              }
              .width('100%')
              .height(52)
              .padding({ left: 14, right: 12 })
              .backgroundColor(Theme.card)
              .borderRadius(12)

              Row() {
                Text('保留原声').fontSize(13).fontColor(Theme.text)
                Blank()
                Toggle({ type: ToggleType.Switch, isOn: this.keepAudio })
                  .selectedColor(Theme.accent)
                  .onChange((v: boolean) => {
                    this.keepAudio = v;
                  })
              }
              .width('100%')
              .height(52)
              .padding({ left: 14, right: 12 })
              .backgroundColor(Theme.card)
              .borderRadius(12)
            }

            if (this.mode === 'convert') {
              Text('输出格式').fontSize(15).fontWeight(FontWeight.Medium).fontColor(Theme.text).width('100%')
              Row({ space: 8 }) {
                ForEach(this.formats, (f: string, i: number) => {
                  Text(f)
                    .fontSize(12)
                    .fontColor(this.fmtIndex === i ? Theme.accent : Theme.sub)
                    .layoutWeight(1)
                    .height(44)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(this.fmtIndex === i ? Theme.soft('33') : Theme.card)
                    .borderRadius(12)
                    .border({ width: 1, color: this.fmtIndex === i ? Theme.tint('66') : Theme.line })
                    .onClick(() => {
                      if (!this.running) {
                        this.fmtIndex = i;
                      }
                    })
                }, (f: string) => f)
              }
              .width('100%')
              Text(this.fmtIndex === 2 ? '只取音轨，导出 M4A，不重新编码' : '换容器不重编码，画质与时长不变')
                .fontSize(10)
                .fontColor(Theme.dim)
                .width('100%')
            }

            Row() {
              Text('输出名').fontSize(11).fontColor(Theme.sub)
              Text(this.outName())
                .fontSize(12)
                .fontColor(Theme.text)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .margin({ left: 14 })
            }
            .width('100%')
            .height(48)
            .padding({ left: 14, right: 14 })
            .backgroundColor(Theme.card)
            .borderRadius(12)

            Row() {
              Text('保存到').fontSize(11).fontColor(Theme.sub)
              Text('应用沙箱 /downloads')
                .fontSize(12)
                .fontColor(Theme.text)
                .layoutWeight(1)
                .margin({ left: 14 })
              Text('›').fontSize(15).fontColor(Theme.dim)
            }
            .width('100%')
            .height(48)
            .padding({ left: 14, right: 14 })
            .backgroundColor(Theme.card)
            .borderRadius(12)

            if (this.running) {
              Column({ space: 8 }) {
                Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .color(Theme.accent)
                Row() {
                  Text('处理中 ' + this.progress + '%').fontSize(11).fontColor(Theme.sub)
                  Blank()
                  Text('取消')
                    .fontSize(11)
                    .fontColor(Theme.red)
                    .onClick(() => {
                      this.cancel();
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(12)
              .backgroundColor(Theme.card)
              .borderRadius(12)
            } else {
              Text(this.hasSrc
                ? (this.mode === 'compress'
                  ? ('开始压缩 · ' + Fmt.size(this.estBytes()))
                  : (this.mode === 'clip'
                    ? ('导出片段 · ' + ToolView.tc(this.clipEnd - this.clipStart))
                    : '开始处理'))
                : '＋ 选择视频')
                .width('100%')
                .height(52)
                .fontSize(13.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.hasSrc ? Theme.onAccent : Theme.accent)
                .textAlign(TextAlign.Center)
                .backgroundColor(this.hasSrc ? Theme.accent : Theme.soft('33'))
                .border({ width: 1, color: this.hasSrc ? Theme.accent : Theme.tint('55') })
                .borderRadius(26)
                .onClick(() => {
                  if (!this.hasSrc) {
                    this.pickVideo();
                    return;
                  }
                  this.run();
                })
            }

            if (this.resultPath.length > 0) {
              Column({ space: 10 }) {
                Row({ space: 8 }) {
                  Text('✓').fontSize(14).fontColor(Theme.green)
                  Text('输出完成 · ' + Fmt.size(this.resultSize))
                    .fontSize(13)
                    .fontColor(Theme.text)
                  Blank()
                  Text(this.outName())
                    .fontSize(10)
                    .fontColor(Theme.dim)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width(120)
                }
                .width('100%')
                Row({ space: 10 }) {
                  Text('预览')
                    .layoutWeight(1)
                    .height(40)
                    .fontSize(12)
                    .fontColor(Theme.text)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(Theme.sunken)
                    .borderRadius(20)
                    .onClick(() => {
                      this.showPreview = true;
                    })
                  Text('导出到文件')
                    .layoutWeight(1)
                    .height(40)
                    .fontSize(12)
                    .fontColor(Theme.onAccent)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(Theme.solid)
                    .borderRadius(20)
                    .onClick(() => {
                      this.exportResult();
                    })
                }
                .width('100%')
              }
              .width('100%')
              .padding(14)
              .backgroundColor(Theme.card)
              .borderRadius(12)
            }

            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(11)
                .fontColor(Theme.sub)
                .width('100%')
                .padding(10)
                .backgroundColor(Theme.bg2)
                .borderRadius(10)
            }
          }

          Blank().height(106)
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
      }
      .align(Alignment.TopStart)
      .scrollBar(BarState.Off)
      .onDidScroll((xOffset: number, yOffset: number, scrollState: ScrollState) => {
        /* Scroll 组件的 onDidScroll 是 (xOffset, yOffset, scrollState)，纵向取 yOffset */
        this.reportScroll(yOffset);
      })
      .onScrollStop(() => {
        this.scrollAcc = 0;
      })
      .width('100%')
      .height('100%')

      if (this.showPreview) {
        Column() {
          Row() {
            Text('预览').fontSize(15).fontColor(Theme.text)
            Blank()
            Text('关闭')
              .fontSize(13)
              .fontColor(Theme.accent)
              .onClick(() => {
                this.showPreview = false;
              })
          }
          .width('100%')
          .padding(14)

          Video({ src: 'file://' + this.resultPath })
            .width('100%')
            .height(240)
            .controls(true)
            .autoPlay(false)
            .objectFit(ImageFit.Contain)
          Blank()
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#EE000000')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }

  /** 三档的预计体积百分比（按码率折算，仅用于档位卡提示） */
  static mkPct(i: number): string {
    if (i === 0) {
      return '≈ 原体积';
    }
    return i === 1 ? '≈ 52%' : '≈ 26%';
  }
}
