import { router, promptAction, componentSnapshot, window, display, curves } from '@kit.ArkUI';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { NativeTool, OutFormat, TranscodeOpts } from '../service/NativeTool';
import { Exporter } from '../service/Exporter';
import { AppStore } from '../store/AppStore';
import { MediaMeta } from '../model/Types';
import { Theme, Fmt, IconColor } from '../common/Theme';

/** 预览回调：time 单位秒 */
export interface VidTick {
  time: number;
}

/** 时间轴上的一个片段（源视频内的区间，毫秒） */
export class Seg {
  id: number = 0;
  startMs: number = 0;
  endMs: number = 0;
  /** 空隙：本片段在输出时间轴上与前面内容之间的留白（毫秒，剪映式允许留缝） */
  gapBefore: number = 0;

  constructor(id: number, s: number, e: number) {
    this.id = id;
    this.startMs = s;
    this.endMs = e;
  }

  dur(): number {
    return this.endMs - this.startMs;
  }
}

/** 文本 / 贴纸叠加层（输出时间轴上的图层） */
export class Overlay {
  id: number = 0;
  /** 1 文本 / 2 贴纸 / 3 画中画 */
  kind: number = 1;
  /** 画中画静帧（kind=3） */
  pm: image.PixelMap | undefined = undefined;
  content: string = '';
  startMs: number = 0;
  endMs: number = 1;
  /** 画面相对坐标（0~1，中心点） */
  xr: number = 0.5;
  yr: number = 0.8;
  size: number = 18;
  color: string = '#FFFFFF';
  /** 文字黑边描边 */
  outline: boolean = true;
  /** 文字半透明底衬 */
  bgOn: boolean = false;

  constructor(id: number, kind: number, content: string, st: number, en: number) {
    this.id = id;
    this.kind = kind;
    this.content = content;
    this.startMs = st;
    this.endMs = en;
  }
}

const STICKERS: string[] = ['★', '✿', '☀', '♥', '♪', '✓', '✈', '☂', '☘', '⚑', '✂', '☕'];
/** 贴纸名（底栏文案用，与 STICKERS 顺序一一对应） */
const STICKER_NAMES: string[] = ['星', '花', '日', '心', '乐', '勾', '机', '伞', '叶', '旗', '剪', '杯'];

/** 变速档位（百分比） */
const SPEEDS: number[] = [50, 75, 100, 125, 150, 200];

/** 变速标签：50→0.5× 100→1× 125→1.25× */
function fmtSpeed(pct: number): string {
  const v: number = Math.round(pct) / 100;
  return String(Math.round(v * 100) / 100) + '×';
}

/** 滤镜色卡：0 原片 / 1 暖阳 / 2 冷调 / 3 鲜明 / 4 复古 / 5 清透 / 6 日落 / 7 夜色 / 8 雾面 / 9 果冻 */
function fxSwatch(i: number): Array<[ResourceColor, number]> {
  const g: string[][] = [
    ['#8A8A8E', '#5C5C60'],
    ['#FFC078', '#F2833F'],
    ['#8FC4FF', '#3F6FB5'],
    ['#FF6E8E', '#3ED2FF'],
    ['#D3A94A', '#7C5C33'],
    ['#BFF3E6', '#7CC8FF'],
    ['#FFB05A', '#C93A6C'],
    ['#3A4A7A', '#101728'],
    ['#C7CBD2', '#8B9099'],
    ['#FF9BD8', '#8FE6FF']
  ];
  const c: string[] = (i >= 0 && i < g.length) ? g[i] : g[0];
  return [[c[0], 0], [c[1], 1]];
}

/** 剪映式深色皮肤。色值与圆角取自剪映 22.5.0 的 resources.arsc：
 *  主色 #FE2C55（54 处）、底 #0E0E11/#181818、卡片 #242424/#1C1D21、
 *  分割 #2A2A2A、次文字 #99FFFFFF、更次 #66FFFFFF；间距常用 8/12/16/24。 */
/** 一级工具坞项：剪映里这些项是运行期下发的，不是写死的 */
class DockEnt {
  kind: number;
  label: string;
  constructor(k: number, l: string) {
    this.kind = k;
    this.label = l;
  }
}


function dockName(k: number): string {
  if (k === 0) { return 'clip'; } else if (k === 1) { return 'audio'; } else if (k === 2) { return 'text'; }
  else if (k === 3) { return 'sticker'; } else if (k === 4) { return 'pip'; }
  return 'fx';
}

/** 坞项 kind → 图标名（根部胶囊用） */
function dockIcoAlt(k: number): string {
  const m: string[] = ['clip', 'audio', 'text', 'sticker', 'pip', 'fx'];
  return k >= 0 && k < m.length ? m[k] : 'dot';
}

function barName(k: number): string {
  if (k === 0) { return 'split'; } else if (k === 1) { return 'copy'; } else if (k === 2) { return 'undo'; }
  else if (k === 3) { return 'redo'; } else if (k === 4) { return 'toleft'; } else if (k === 5) { return 'toright'; }
  else if (k === 7) { return 'check'; } else if (k === 8) { return 'trash'; } else if (k === 9) { return 'plus'; }
  else if (k === 10) { return 'cover'; } else if (k === 11) { return 'text'; } else if (k === 12) { return 'fx'; }
  else if (k === 13) { return 'center'; } else if (k === 16) { return 'close'; }
  return 'speaker';
}

function segName(k: number): string {
  if (k === 0) { return 'split'; } else if (k === 1) { return 'copy'; }
  else if (k === 2) { return 'toleft'; } else if (k === 3) { return 'toright'; }
  return 'trash';
}

function audName(k: number): string {
  if (k === 0) { return 'audio'; } else if (k === 1) { return 'wave'; }
  else if (k === 2) { return 'mic'; } else if (k === 3) { return 'download'; }
  return 'speaker';
}

class Skin {
  static bg: string = '#0B0E15';
  static bg2: string = '#070910';
  static track: string = '#0A0C11';
  static dock: string = '#F2070910';
  static panel: string = '#0B0E15';
  static card: string = '#161B24';
  static card2: string = '#1E2531';
  static line: string = '#242C38';
  static text: string = '#F2F3F7';
  static sub: string = '#969CAD';
  static dim: string = '#767E8E';
  static get accent(): string {
    return Theme.accent;
  }
  static capsule: string = '#F2F2F2';
  static capsuleText: string = '#161823';
}

@Entry
@Component
struct Editor {
  @State srcPath: string = '';
  /** 添加视频来源选择面板（图库 / 文件） */
  @State pickMenu: boolean = false;
  @State srcName: string = '';
  @State ready: boolean = false;
  @State durMs: number = 1;
  /** 烧录期间：静音预览、忽略播放回调的段切换逻辑 */
  @State burnMuted: boolean = false;
  /** 烧录/导出采集期间：强制预览回到默认布局（旋转/镜像可视化关闭），保证裁剪盒与渲染一致 */
  @State burning: boolean = false;
  @State segs: Seg[] = [];
  @State sel: number = 0;
  /** 片段选中态：点中片段才为 true，底栏切二级工具条（剪映行为） */
  @State selOn: boolean = false;
  @State txtOpen: boolean = false;
  @State curMs: number = 0;
  /** 播放头落在空隙上：预览全黑、时间轴照常走 */
  @State inGap: boolean = false;
  @State gapOutMs: number = 0;
  @State playing: boolean = false;
  private vcPrepared: boolean = false;
  @State trackW: number = 320;
  @State zoom: number = 1;
  @State busy: boolean = false;
  @State prog: number = 0;
  @State msg: string = '';
  /** 最近一次导出的文件（放应用目录，可再另存） */
  @State outPath: string = '';
  /** 从任务页带过来的任务 id，导出成片后回写到任务上，删任务时一起清 */
  @State taskId: string = '';
  @State fps: number = 30;
  @State srcW: number = 0;
  @State srcH: number = 0;
  @State showDetail: boolean = false;
  /** 全屏预览 */
  @State full: boolean = false;
  /** 二级面板：0 无 / 1 剪辑 / 2 音频 / 3 封面 / 4 文本 / 5 贴纸 */
  @State panel: number = 0;
  @State dockFlash: number = -1;
  @State backFlash: boolean = false;
  /** 剪辑面板是否上滑展开（剪映：拖动把手上滑露更多按钮） */
  @State panelBig: boolean = false;
  /** 剪辑面板滚动容器 */
  private panelSc: Scroller = new Scroller();
  private expSc: Scroller = new Scroller();
  /** 已打开过的面板 id，用于红点（未浏览才显示） */
  @State seenPanels: number[] = [];
  /** 关闭原声（导出时去音轨） */
  @State muted: boolean = false;
  /** 导出分辨率档位：0 480p / 1 720p / 2 1080p / 3 2K / 4 4K（剪映式滑杆） */
  @State quality: number = 2;
  /** 导出帧率：0 = 跟随源，其余为 24/25/30/50/60 */
  @State outFps: number = 0;
  /** 已推送到的目标帧序号（固定帧率导出时按 1/fps 网格重排 PTS） */
  private qIdx: number = -1;
  /** 帧率档位：0 跟随源，其余固定值（剪映同款） */
  fpsSel: number[] = [0, 24, 25, 30, 50, 60];
  /** 原画直出：不二次转码，直接 remux，最快 */
  @State origDirect: boolean = false;
  /** 源视频码率（bps），原画直出时用于估体积 */
  @State srcVb: number = 0;
  /** 码率档位：0 较低 / 1 推荐 / 2 较高 */
  @State brLvl: number = 1;
  /** 画面滤镜：0 原片 / 1 暖阳 / 2 冷调 / 3 鲜明 / 4 复古 */
  @State fx: number = 0;
  /** 画中画视频层 */
  @State pipOn: boolean = false;
  @State pipPath: string = '';
  /** 画中画素材宽高比 w/h */
  @State pipAr: number = 0.5625;
  @State pipScale: number = 1;
  @State lastAudio: string = '';
  /** 源音轨信息（音频轨显示用） */
  @State hasAudio: boolean = false;
  @State audioBr: number = 0;
  @State audioMime: string = '';
  /** 音轨峰值包络（0..100，取整） */
  @State peaks: number[] = [];
  /** 输出画幅：0 = 跟源，其余为目标宽高比（9:16=0.5625，1:1=1，16:9=1.7778） */
  @State cropAr: number = 0;

  /** 源视频自带旋转角度（导出时与用户旋转合成绝对目标） */
  @State srcRot: number = 0;
  /** 用户旋转档位 0~3（0/90/180/270） */
  @State rot90: number = 0;
  /** 水平镜像 */
  @State mirror: boolean = false;
  /** 变速百分比（100 原速；导出时视频时间戳缩放 + 音频 WSOLA 保音调） */
  @State speedPct: number = 100;
  /** 变速档位条展开 */
  @State speedOpen: boolean = false;
  /** 剪辑二级条「更多」：展开精调类动作（入点/出点/恢复/另存） */
  @State moreClip: boolean = false;
  /** 原声音量百分比（0~200，导出时生效） */
  @State volPct: number = 100;
  /** 背景音乐（沙箱内路径，空串未添加） */
  @State bgmPath: string = '';
  @State bgmName: string = '';
  /** BGM 音量百分比 */
  @State bgmVolPct: number = 80;
  /** 拖动中的图层临时坐标（不写回 overlays，避免节点重建中断手势） */
  @State dragOvIdx: number = -1;
  @State dragPx: number = 0.5;
  @State dragPy: number = 0.5;
  dragDragX0: number = -1;
  dragDragY0: number = -1;
  @State pipXr: number = 0.78;
  @State pipYr: number = 0.26;
  /** 素材库列表 */
  @State libFiles: string[] = [];
  /** 素材库首帧缩略 */
  @State libThumbs: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  @State libVer: number = 0;
  /** 滤镜强度 0~100 */
  @State fxStrength: number = 65;
  /** 封面图路径（当前帧抽帧保存） */
  @State coverPath: string = '';
  /** 缩略图版本号，自增触发重绘 */
  @State thumbVer: number = 0;
  /** 文本 / 贴纸图层 */
  @State overlays: Overlay[] = [];
  /** 当前选中的图层下标，-1 无 */
  @State selOv: number = -1;
  /** 待添加的文字 */
  @State txtDraft: string = '';
  /** 预览区尺寸（图层定位换算） */
  @State pvW: number = 360;
  @State pvH: number = 640;
  /** 屏幕可用宽（vp），只取一次 */
  private swVp: number = 0;

  scrW(): number {
    if (this.swVp <= 0) {
      this.swVp = px2vp(display.getDefaultDisplaySync().width);
    }
    return this.swVp;
  }

  /** 预览卡片高度：与设计稿同比例（5:4，左右各 16vp 留边） */
  pvCardH(): number {
    return (this.scrW() - 32) / 1.25;
  }
  private nextOvId: number = 1;
  private ovBaseX: number = 0.5;
  private ovBaseY: number = 0.5;
  private dragOv: number = -1;
  private dragX0: number = 0;
  private dragY0: number = 0;
  private touchX0: number = 0;
  private touchY0: number = 0;
  private thumbCache: Map<string, image.PixelMap[]> = new Map();
  private thumbGen: number = 0;
  /** 轨道内容区全局左边界（vp），播放头拖动换算用 */
  @State trackLeft: number = 0;
  /** 时间轴当前横向滚动量（px），中轴播放头靠它换算时间 */
  @State tlOff: number = 0;
  private tlPan0: number = 0;
  /** 悬停/拖动时的当前帧（预览画面用，暂停态覆盖在视频上） */
  @State scrubPm: image.PixelMap | undefined = undefined;
  private playTimer: number = -1;
  private wantMs: number = -1;
  private loopOn: boolean = false;
  private frameCost: number = 30;
  private videoAlive: boolean = false;
  private framePend: number = -1;
  private frameTimer: number = -1;
  private frameBusy: boolean = false;
  private genImg: media.AVImageGenerator | undefined = undefined;
  private genFile: fs.File | undefined = undefined;
  private genFdPath: string = '';
  /** 横滑跟手：滚动量缓存 + 节流定时器 + 上次视频 seek 时间 */
  private scrubOff: number = -1;
  private scrubTimer: number = -1;
  /** 程序自身 scrollTo 的保护窗口：期间忽略 onDidScroll/onScrollStop，避免把播放位置反算回去 */
  private progScrollUntil: number = 0;
  private lastScrubMs: number = 0;
  /** 双指缩放基线 */
  private zoom0: number = 1;
  /** 时间轴滚动控制器（播放时跟随播放头） */
  private sc: Scroller = new Scroller();
  /** 音轨波形画布 */
  private waveCtx: CanvasRenderingContext2D =
    new CanvasRenderingContext2D(new RenderingContextSettings(true));
  private vc: VideoController = new VideoController();
  private vc2: VideoController = new VideoController();
  /** 撤销栈：存片段快照（@State 以便按钮可用态随栈变化刷新） */
  @State history: string[] = [];
  /** 重做栈 */
  @State redoList: string[] = [];
  private nextId: number = 1;
  // 拖拽临时状态
  private panEdge: number = -1;
  private panBaseStart: number = 0;
  private panBaseEnd: number = 0;
  private panIndex: number = 0;
  private panAccum: number = 0;
  private panOriginX: number = 0;
  private panSwapped: boolean = false;
  /** 整段拖动时的跟手位移（px，@State 触发重绘） */
  @State panDx: number = 0;
  @State panActive: boolean = false;

  @State statusH: number = 0;

  /** 取系统状态栏高度，避免顶栏被状态栏压住点不到 */
  private fetchSafeArea(): void {
    try {
      const ctx = getContext(this) as Context;
      window.getLastWindow(ctx).then((w: window.Window) => {
        const a: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(a.topRect.height)));
      }).catch(() => {
      });
    } catch (e) {
    }
  }

  aboutToAppear(): void {
    this.fetchSafeArea();
    const p: Record<string, Object> = router.getParams() as Record<string, Object>;
    if (p !== undefined && p !== null) {
      const path: string = p['path'] as string;
      const name: string = p['name'] as string;
      const tid: string = p['taskId'] as string;
      if (tid !== undefined && tid.length > 0) {
        this.taskId = tid;
      }
      if (path !== undefined && path.length > 0) {
        this.load(path, name !== undefined ? name : '');
      }
    }
  }

  load(path: string, name: string): void {
    this.srcPath = path;
    this.srcName = name.length > 0 ? name : (path.substring(path.lastIndexOf('/') + 1));
    const meta: MediaMeta | null = NativeTool.probe(path);
    if (meta === null) {
      this.msg = '无法识别的视频封装，不能进入编辑';
      return;
    }
    this.durMs = meta.duration > 0 ? Math.floor(meta.duration / 1000) : 1000;
    this.fps = meta.frameRate > 0 ? meta.frameRate : 30;
    this.srcVb = meta.videoBitrate > 0 ? meta.videoBitrate : 0;
    this.srcW = meta.width;
    this.srcH = meta.height;
    this.hasAudio = meta.hasAudio;
    this.audioBr = meta.audioBitrate;
    this.audioMime = meta.audioMime;
    this.srcRot = meta.rotation;
    this.peaks = [];
    if (meta.hasAudio) {
      const want: number = Math.max(200, Math.min(1200, Math.round(this.durMs / 60)));
      setTimeout(() => {
        const pk: number[] = NativeTool.audioPeaks(this.srcPath, want);
        if (pk.length > 0) {
          this.peaks = pk;
          this.redrawWave();
        }
      }, 300);
    }
    this.segs = [new Seg(this.nextId++, 0, this.durMs)];
    this.sel = 0;
    this.curMs = 0;
    this.history = [];
    this.redoList = [];
    this.ready = true;
    this.zoom = this.initZoom();
    this.msg = '';
    this.genThumbs();
    this.scheduleFrame(this.curMs);
    setTimeout(() => {
      try {
        this.vc.setCurrentTime(0.05);
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'first frame seek failed');
      }
    }, 400);
  }



  /* ---------------- 文本 / 贴纸图层 ---------------- */

  ovActive(ov: Overlay): boolean {
    if (this.curMs < ov.startMs) {
      return false;
    }
    if (ov.endMs >= this.totalMs() - 100) {
      return true;
    }
    return this.curMs < ov.endMs;
  }

  ovX(ov: Overlay): number {
    return ov.startMs * this.scalePx();
  }

  ovW(ov: Overlay): number {
    const w: number = (ov.endMs - ov.startMs) * this.scalePx();
    return w < 44 ? 44 : w;
  }

  /** 覆盖层分轨：1 文本 / 2 贴纸 / 3 画中画，有内容才出轨（剪映多轨） */
  /** 当前时间点活跃的叠加层下标（chip 行用） */
  ovNow(): number[] {
    const out: number[] = [];
    for (let i = 0; i < this.overlays.length; i++) {
      if (this.ovActive(this.overlays[i])) {
        out.push(i);
      }
    }
    return out;
  }

  /** chip 文案：文本显示内容摘要，贴纸/画中画显示类型 + 同类序号（多个时能分清） */
  ovChipTxt(i: number): string {
    if (i < 0 || i >= this.overlays.length) {
      return '';
    }
    const ov: Overlay = this.overlays[i];
    if (ov.kind === 1) {
      return ov.content.length > 9 ? ov.content.substring(0, 9) : ov.content;
    }
    let n: number = 0;
    for (let j = 0; j <= i; j++) {
      if (this.overlays[j].kind === ov.kind) {
        n++;
      }
    }
    return (ov.kind === 2 ? '贴纸' : '画中画') + ' ' + n;
  }

  ovChipIco(i: number): string {
    if (i < 0 || i >= this.overlays.length) {
      return 'text';
    }
    const k: number = this.overlays[i].kind;
    return k === 1 ? 'text' : (k === 2 ? 'sticker' : 'pip');
  }

  ovKinds(): number[] {
    const out: number[] = [];
    for (let k = 1; k <= 3; k++) {
      for (let i = 0; i < this.overlays.length; i++) {
        if (this.overlays[i].kind === k) {
          out.push(k);
          break;
        }
      }
    }
    return out;
  }

  ovByKind(k: number): Overlay[] {
    const out: Overlay[] = [];
    for (let i = 0; i < this.overlays.length; i++) {
      if (this.overlays[i].kind === k) {
        out.push(this.overlays[i]);
      }
    }
    return out;
  }

  /** 全局下标（选中态判断用） */
  ovIdx(ov: Overlay): number {
    for (let i = 0; i < this.overlays.length; i++) {
      if (this.overlays[i].id === ov.id) {
        return i;
      }
    }
    return -1;
  }

  /** 图层 chip 行占用的高度：有图层才留 26，否则三行整体上提 */
  chipH(): number {
    return this.ovNow().length > 0 ? 26 : 0;
  }

  /** 覆盖轨额外占用的高度：每种图层 40 + 间距 4 */
  ovTracksH(): number {
    return this.ovKinds().length * 44;
  }

  /** 覆盖轨/chip 行把时间轴撑高后，预览区同步让出的高度：面板打开二级轨收起只让 ovTracksH，关闭时还要让 chip 行 */
  tlOverH(): number {
    if (this.full) {
      return 0;
    }
    const e: number = this.panelOpen()
      ? this.ovTracksH() - 13
      : this.chipH() + this.ovTracksH() - 32;
    return e > 0 ? e : 0;
  }

  /** 文字图层（按 kind=1 过滤），供文字轨按时间区间绘制 */
  textOvs(): Overlay[] {
    return this.overlays.filter((o: Overlay) => o.kind === 1);
  }

  selText(): string {
    if (this.selOv >= 0 && this.selOv < this.overlays.length) {
      return this.overlays[this.selOv].content;
    }
    return this.txtDraft;
  }

  addText(): void {
    const t: string = this.txtDraft.trim();
    if (t.length === 0) {
      promptAction.showToast({ message: '先输入要加的文字' });
      return;
    }
    /* 插入点跟中轴（播放头）：从当前位置起 3 秒，贴片尾则收到片尾 */
    const st0: number = Math.round(this.playOutMs());
    const st: number = st0 < 0 ? 0 : (st0 > this.totalMs() - 200 ? 0 : st0);
    const en: number = Math.min(this.totalMs(), st + 3000);
    const ov: Overlay = new Overlay(this.nextOvId++, 1, t, st, en > st ? en : this.totalMs());
    ov.xr = 0.5;
    ov.yr = 0.82;
    ov.size = 18;
    const list: Overlay[] = this.overlays.slice(0);
    list.push(ov);
    this.overlays = list;
    this.selOv = list.length - 1;
    this.txtDraft = '';
    this.seekOut(ov.startMs + 200 > this.totalMs() - 200 ? 0 : ov.startMs + 200);
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'clearFocus failed');
    }
    promptAction.showToast({ message: '已添加文字，拖动可调位置' });
  }

  addSticker(sym: string): void {
    const list: Overlay[] = this.overlays.slice(0);
    if (this.selOv >= 0 && list[this.selOv].kind === 2) {
      const o: Overlay = list[this.selOv];
      list[this.selOv] = new Overlay(o.id, 2, sym, o.startMs, o.endMs);
      list[this.selOv].xr = o.xr;
      list[this.selOv].yr = o.yr;
      list[this.selOv].size = o.size;
      this.overlays = list;
      return;
    }
    const ov: Overlay = new Overlay(this.nextOvId++, 2, sym, 0, this.totalMs());
    ov.size = 44;
    ov.xr = 0.78;
    ov.yr = 0.3;
    list.push(ov);
    this.overlays = list;
    this.selOv = list.length - 1;
    this.seekOut(ov.startMs + 200 > this.totalMs() - 200 ? 0 : ov.startMs + 200);
    promptAction.showToast({ message: '已添加贴纸，拖动可调位置' });
  }

  /** 输出画幅比例：选了固定比例就用它，否则跟源 */
  effAr(): number {
    if (this.cropAr > 0) {
      return this.cropAr;
    }
    return this.srcW > 0 && this.srcH > 0 ? this.srcW / this.srcH : 0;
  }

  /** 预览视频窗口：选了固定画幅就收缩到裁切窗并居中，视觉与导出裁剪一致 */
  pvBoxW(): number {
    return (this.cropAr > 0 && !this.pvRotOn()) ? this.picW() : this.pvW;
  }

  pvBoxH(): number {
    return (this.cropAr > 0 && !this.pvRotOn()) ? this.picH() : this.pvH;
  }

  pvBoxX(): number {
    return (this.cropAr > 0 && !this.pvRotOn()) ? this.picX() : 0;
  }

  pvBoxY(): number {
    return (this.cropAr > 0 && !this.pvRotOn()) ? this.picY() : 0;
  }

  picX(): number {
    const ar: number = this.effAr();
    if (ar <= 0 || this.pvH <= 0 || this.pvW <= 0) {
      return 0;
    }
    const ph: number = this.pvH;
    const pw: number = ph * ar;
    return pw < this.pvW ? (this.pvW - pw) / 2 : 0;
  }

  picY(): number {
    const ar: number = this.effAr();
    if (ar <= 0 || this.pvH <= 0 || this.pvW <= 0) {
      return 0;
    }
    const pw: number = this.pvW;
    const ph: number = pw / ar;
    return ph < this.pvH ? (this.pvH - ph) / 2 : 0;
  }

  picW(): number {
    const ar: number = this.effAr();
    if (ar <= 0 || this.pvH <= 0 || this.pvW <= 0) {
      return this.pvW;
    }
    const pw: number = this.pvH * ar;
    return pw < this.pvW ? pw : this.pvW;
  }

  picH(): number {
    const ar: number = this.effAr();
    if (ar <= 0 || this.pvH <= 0 || this.pvW <= 0) {
      return this.pvH;
    }
    const ph: number = this.pvW / ar;
    return ph < this.pvH ? ph : this.pvH;
  }

  /** 源显示宽高比（源自带旋转已换算；probe 的宽高是编码尺寸不含旋转） */
  dispAr(): number {
    if (this.srcW <= 0 || this.srcH <= 0) {
      return 0;
    }
    const r: number = ((this.srcRot % 360) + 360) % 360;
    return (r === 90 || r === 270) ? this.srcH / this.srcW : this.srcW / this.srcH;
  }

  /** 最终显示宽高比（源旋转 + 用户旋转合成） */
  finalAr(): number {
    const base: number = this.dispAr();
    if (base <= 0) {
      return 0;
    }
    return this.rot90 % 2 === 1 ? 1 / base : base;
  }

  /** 旋转/镜像可视化是否生效（烧录期间强制关，保证烧出的帧正立且裁剪盒正确） */
  pvRotOn(): boolean {
    return !this.burning && (this.rot90 !== 0 || this.mirror);
  }

  /** 可视盒宽：最终比例在预览区 contain 的宽 */
  visW(): number {
    const fa: number = this.finalAr();
    if (fa <= 0 || this.pvW <= 0 || this.pvH <= 0) {
      return this.pvW;
    }
    const vw: number = this.pvH * fa;
    return vw < this.pvW ? vw : this.pvW;
  }

  /** 可视盒高 */
  visH(): number {
    const fa: number = this.finalAr();
    if (fa <= 0 || this.pvW <= 0 || this.pvH <= 0) {
      return this.pvH;
    }
    return this.visW() / fa;
  }

  /** 旋转预览时 Video 元素盒宽（rot90 奇数时与可视盒互换，旋转后正好铺满可视盒） */
  rotBoxW(): number {
    return this.rot90 % 2 === 1 ? this.visH() : this.visW();
  }

  /** 旋转预览时 Video 元素盒高 */
  rotBoxH(): number {
    return this.rot90 % 2 === 1 ? this.visW() : this.visH();
  }

  /** 画中画窗口宽度（按素材原始宽高比，高固定 96vp） */
  pipW(): number {
    const ar: number = this.pipAr > 0 ? this.pipAr : 0.5625;
    const w: number = 96 * ar * this.pipScale;
    return w < 42 ? 42 : (w > 232 ? 232 : w);
  }

  pipH(): number {
    return 96 * this.pipScale;
  }

  /** 当前活动的画中画图层（位置唯一真源） */
  pipOv(): Overlay | undefined {
    for (let i = 0; i < this.overlays.length; i++) {
      const ov: Overlay = this.overlays[i];
      if (ov.kind === 3 && this.ovActive(ov)) {
        return ov;
      }
    }
    return undefined;
  }

  /** 画中画层当前显示用的相对坐标（拖动中取临时值） */
  pipXS(): number {
    const ov: Overlay | undefined = this.pipOv();
    if (ov === undefined) {
      return this.pipXr;
    }
    const idx: number = this.overlays.indexOf(ov);
    return idx === this.dragOvIdx ? this.dragPx : ov.xr;
  }

  pipYS(): number {
    const ov: Overlay | undefined = this.pipOv();
    if (ov === undefined) {
      return this.pipYr;
    }
    const idx: number = this.overlays.indexOf(ov);
    return idx === this.dragOvIdx ? this.dragPy : ov.yr;
  }

  /** 画中画层当前是否应显示（跟随画中画图层区间） */
  pipLive(): boolean {
    for (let i = 0; i < this.overlays.length; i++) {
      const ov: Overlay = this.overlays[i];
      if (ov.kind === 3 && this.ovActive(ov)) {
        return true;
      }
    }
    return false;
  }

  /** 文本层按字数自适应宽度（剪映 TextWordAdaptLayout 等效），避免长句被 220 固定宽裁掉 */
  cvW(ov: Overlay): number {
    if (ov.kind !== 1) {
      return ov.kind === 3 ? this.pipW() : 96;
    }
    const maxW: number = this.picW() > 0 ? this.picW() * 0.92 : 320;
    const est: number = ov.content.length * ov.size + (ov.bgOn ? 8 : 0);
    return Math.min(maxW, Math.max(80, est));
  }

  cvH(ov: Overlay): number {
    if (ov.kind === 3) {
      return this.pipH();
    }
    if (ov.kind === 1) {
      const w: number = this.cvW(ov);
      const perLine: number = Math.max(4, Math.floor(w / Math.max(6, ov.size * 0.95)));
      const lines: number = Math.min(3, Math.ceil(ov.content.length / perLine));
      return ov.size * 1.35 * lines + (ov.bgOn ? 8 : 0);
    }
    return 60;
  }

  ovHalfW(ov: Overlay): number {
    return this.cvW(ov) / 2;
  }

  ovHalfH(ov: Overlay): number {
    return this.cvH(ov) / 2;
  }

  hitOv(vx: number, vy: number): number {
    for (let i = this.overlays.length - 1; i >= 0; i--) {
      const ov: Overlay = this.overlays[i];
      if (!this.ovActive(ov)) {
        continue;
      }
      const cx: number = this.picX() + this.picW() * ov.xr;
      const cy: number = this.picY() + this.picH() * ov.yr;
      if (Math.abs(vx - cx) <= this.ovHalfW(ov) && Math.abs(vy - cy) <= this.ovHalfH(ov)) {
        return i;
      }
    }
    return -1;
  }

  onOvTouch(e: TouchEvent): void {
    const t: TouchObject = e.touches[0];
    if (e.type === TouchType.Down) {
      this.touchX0 = t.x;
      this.touchY0 = t.y;
      this.dragOv = this.hitOv(t.x, t.y);
      if (this.dragOv >= 0) {
        this.selOv = this.dragOv;
        this.dragX0 = this.overlays[this.dragOv].xr;
        this.dragY0 = this.overlays[this.dragOv].yr;
      }
    } else if (e.type === TouchType.Move) {
      if (this.dragOv >= 0 && this.dragOv < this.overlays.length) {
        const pw: number = this.picW() > 0 ? this.picW() : 360;
        const ph: number = this.picH() > 0 ? this.picH() : 640;
        let nx: number = this.dragX0 + (t.x - this.touchX0) / pw;
        let ny: number = this.dragY0 + (t.y - this.touchY0) / ph;
        nx = nx < 0.06 ? 0.06 : (nx > 0.94 ? 0.94 : nx);
        ny = ny < 0.06 ? 0.06 : (ny > 0.94 ? 0.94 : ny);
        if (nx > 0.47 && nx < 0.53) {
          nx = 0.5;
        }
        if (ny > 0.47 && ny < 0.53) {
          ny = 0.5;
        } else if (ny > 0.86 && ny < 0.93) {
          ny = 0.9;
        }
        this.dragOvIdx = this.dragOv;
        this.dragPx = nx;
        this.dragPy = ny;
      }
    } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
      const moved: number = Math.abs(t.x - this.touchX0) + Math.abs(t.y - this.touchY0);
      if (this.dragOv >= 0 && this.dragOvIdx === this.dragOv && moved >= 4) {
        const fx: number = this.dragPx;
        const fy: number = this.dragPy;
        this.patchOv(this.dragOv, (o: Overlay) => {
          o.xr = fx;
          o.yr = fy;
        });
        if (this.overlays[this.dragOv].kind === 3) {
          this.pipXr = fx;
          this.pipYr = fy;
        }
      }
      if (e.type === TouchType.Up && this.dragOv < 0 && moved < 10) {
        this.togglePlay();
      }
      this.dragOv = -1;
      this.dragOvIdx = -1;
    }
  }

  patchOv(idx: number, f: (o: Overlay) => void): void {
    if (idx < 0 || idx >= this.overlays.length) {
      return;
    }
    const list: Overlay[] = this.overlays.slice(0);
    const o: Overlay = new Overlay(list[idx].id, list[idx].kind, list[idx].content,
      list[idx].startMs, list[idx].endMs);
    o.xr = list[idx].xr;
    o.yr = list[idx].yr;
    o.size = list[idx].size;
    o.color = list[idx].color;
    f(o);
    list[idx] = o;
    this.overlays = list;
  }

  delOverlay(): void {
    if (this.selOv < 0 || this.selOv >= this.overlays.length) {
      promptAction.showToast({ message: '先在画面里点选一个文字或贴纸' });
      return;
    }
    if (this.overlays[this.selOv].kind === 3) {
      this.pipOn = false;
      try {
        this.vc2.pause();
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'pip off fail');
      }
    }
    const list: Overlay[] = this.overlays.slice(0);
    list.splice(this.selOv, 1);
    this.overlays = list;
    this.selOv = list.length > 0 ? list.length - 1 : -1;
  }

  /* ---------------- 缩略图 / 封面 / 清晰度 ---------------- */

  segKey(s: Seg): string {
    return s.id + '_' + s.startMs + '_' + s.endMs;
  }

  /** 胶片平铺帧：每 72vp 一格，循环使用已抽的帧（剪映胶片条等效） */
  filmTiles(s: Seg): (image.PixelMap | undefined)[] {
    const arr: (image.PixelMap | undefined)[] = this.thumbsOf(s);
    const n: number = Math.max(1, Math.min(40, Math.ceil(this.segW(s) / 72)));
    const out: (image.PixelMap | undefined)[] = [];
    for (let k = 0; k < n; k++) {
      out.push(arr.length > 0 ? arr[k % arr.length] : undefined);
    }
    return out;
  }

  /** 把 from 片段已抽好的胶片帧直接挂到 to 片段上，免去重新抽帧的空窗 */
  cloneThumbs(from: Seg, to: Seg): void {
    const arr: image.PixelMap[] | undefined = this.thumbCache.get(this.segKey(from));
    if (arr === undefined) {
      return;
    }
    this.thumbCache.set(this.segKey(to), arr);
    this.thumbVer++;
  }

  thumbsOf(s: Seg): (image.PixelMap | undefined)[] {
    const arr: image.PixelMap[] | undefined = this.thumbCache.get(this.segKey(s));
    return arr === undefined ? [] : arr;
  }

  /** 给每个片段抽 4 帧做胶片条；片段改动后调用 */
  async genThumbs(): Promise<void> {
    if (!this.ready || this.srcPath.length === 0) {
      return;
    }
    const token: number = ++this.thumbGen;
    try {
      const g: media.AVImageGenerator = await media.createAVImageGenerator();
      const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
      g.fdSrc = { fd: f.fd };
      const live: Set<string> = new Set<string>();
      for (let i = 0; i < this.segs.length; i++) {
        live.add(this.segKey(this.segs[i]));
      }
      this.thumbCache.forEach((v: image.PixelMap[], k: string) => {
        if (!live.has(k)) {
          this.thumbCache.delete(k);
        }
      });
      for (let i = 0; i < this.segs.length; i++) {
        if (token !== this.thumbGen) {
          break;
        }
        const s: Seg = this.segs[i];
        if (this.thumbCache.has(this.segKey(s))) {
          continue;
        }
        const out: image.PixelMap[] = [];
        for (let k = 0; k < 8; k++) {
          let t: number = Math.round(s.startMs + s.dur() * (k / 7));
          if (t > s.endMs - 40) {
            t = Math.max(s.startMs, s.endMs - 40);
          }
          try {
            const pm: image.PixelMap = await g.fetchFrameByTime(t * 1000,
              media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, { width: 256, height: 144 });
            out.push(pm);
          } catch (e) {
            hilog.warn(0x0000, 'shiyi', 'thumb frame fail t=' + t);
          }
        }
        if (out.length > 0) {
          this.thumbCache.set(this.segKey(s), out);
          this.thumbVer++;
        }
      }
      await g.release();
      fs.closeSync(f);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'genThumbs failed');
    }
  }

  /** 沙箱路径转可用作 Video 源的文件 URI：逐段编码，避免中文/空格/#/@ 让 URI 解析失败 */
  fileUri(p: string): string {
    if (p.length === 0) {
      return '';
    }
    const parts: string[] = p.split('/');
    const enc: string[] = [];
    for (let i = 0; i < parts.length; i++) {
      enc.push(encodeURIComponent(parts[i]));
    }
    return 'file://' + enc.join('/');
  }

  /** 预览用：按时间抽一帧（复用同一个 generator，暂停态限频刷新） */
  async frameAt(ms: number): Promise<image.PixelMap | undefined> {
    try {
      if (!this.ready || this.srcPath.length === 0) {
        return undefined;
      }
      if (this.genImg === undefined || this.genFdPath !== this.srcPath) {
        if (this.genImg !== undefined) {
          await this.genImg.release();
        }
        if (this.genFile !== undefined) {
          fs.closeSync(this.genFile);
        }
        const g: media.AVImageGenerator = await media.createAVImageGenerator();
        const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
        g.fdSrc = { fd: f.fd };
        this.genImg = g;
        this.genFile = f;
        this.genFdPath = this.srcPath;
      }
      const t0: number = Date.now();
      /* 输出尺寸必须与源比例一致，否则帧会缩成中间一条 */
      const ar: number = this.srcW > 0 && this.srcH > 0 ? this.srcW / this.srcH : 16 / 9;
      const fw: number = 720;
      const fh: number = Math.max(2, Math.round(fw / ar));
      const pm: image.PixelMap = await this.genImg.fetchFrameByTime(ms * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, { width: fw, height: fh });
      this.frameCost = Math.round((this.frameCost * 0.7) + (Date.now() - t0) * 0.3);
      return pm;
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'frameAt fail ' + ms);
      return undefined;
    }
  }

  /** 暂停态刷新预览帧：最多 180ms 一次，避免拖动时反复解码卡顿 */
  scheduleFrame(ms: number): void {
    if (this.vcPrepared) {
      return;
    }
    this.framePend = ms;
    if (this.frameTimer >= 0) {
      return;
    }
    this.frameTimer = setTimeout(() => {
      this.frameTick();
    }, 160);
  }

  private async frameTick(): Promise<void> {
    this.frameTimer = -1;
    const ms: number = this.framePend;
    if (ms < 0) {
      return;
    }
    this.framePend = -1;
    if (this.frameBusy) {
      this.scheduleFrame(ms);
      return;
    }
    this.frameBusy = true;
    const pm: image.PixelMap | undefined = await this.frameAt(ms);
    this.frameBusy = false;
    if (pm === undefined) {
      return;
    }
    const old: image.PixelMap | undefined = this.scrubPm;
    this.scrubPm = pm;
    if (old !== undefined) {
      old.release();
    }
  }

  /** 取当前帧作封面，存到应用目录 */
  async makeCover(): Promise<void> {
    if (!this.ready) {
      return;
    }
    try {
      const g: media.AVImageGenerator = await media.createAVImageGenerator();
      const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
      g.fdSrc = { fd: f.fd };
      const pm: image.PixelMap = await g.fetchFrameByTime(this.curMs * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, { width: 240, height: 135 });
      const dir: string = AppStore.outputDir();
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/cover_' + Date.now() + '.jpg';
      const o: fs.File = fs.openSync(dst, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      const packer: image.ImagePacker = image.createImagePacker();
      const opt: image.PackingOption = { format: 'image/jpeg', quality: 92 };
      await packer.packToFile(pm, o.fd, opt);
      fs.closeSync(o);
      await packer.release();
      await g.release();
      fs.closeSync(f);
      this.coverPath = dst;
      promptAction.showToast({ message: '已把当前帧设为封面' });
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'makeCover fail: ' + JSON.stringify(e));
      promptAction.showToast({ message: '取封面失败' });
    }
  }

  posterPm(): image.PixelMap | undefined {
    if (this.segs.length === 0) {
      return undefined;
    }
    const arr: image.PixelMap[] | undefined = this.thumbCache.get(this.segKey(this.segs[0]));
    if (arr === undefined || arr.length === 0) {
      return undefined;
    }
    return arr[0];
  }

  /** 分辨率档位标签 */
  resLabels: string[] = ['480p', '720p', '1080p', '2K', '4K'];
  /** 各档长边 */
  resLong: number[] = [854, 1280, 1920, 2560, 3840];
  /** 各档推荐码率（Mbps） */
  resMbps: number[] = [1.5, 3, 6, 10, 20];

  /** 二级面板是否展开（9=导出设置独占时间轴，不算常规面板） */
  panelOpen(): boolean {
    return this.panel > 0;
  }

  /** 轨道内文字字号：按长度逐级缩，避免窄卡片撑破（剪映缩到 8dp） */
  ovFont(t: string): number {
    const n: number = t.length;
    if (n <= 4) {
      return 10;
    }
    if (n <= 7) {
      return 9;
    }
    return 8;
  }

  /** 面板自己声明要占的高度（系统图库三段式：内容 + 44 页脚） */
  panelNeedH(): number {
    if (!this.panelOpen()) {
      return 0;
    }
    if (this.panel === 9) {
      return 452;
    }
    if (this.panel === 1) {
      /* 剪辑：底部留出悬浮胶囊 88；点「变速」出档位+滑杆 82 */
      return 88 + (this.speedOpen ? 82 : 0);
    }
    if (this.panel === 2) {
      /* 音频：原声/配乐两行 96 + 胶囊留白 88（比胶囊 76 多 12，避免压住滑杆行） */
      return 88 + 96;
    }
    if (this.panel === 3) {
      /* 封面：提示行 34 + 胶囊留白 88 */
      return 88 + 34;
    }
    if (this.panel === 8) {
      /* 素材库：缩略条 82 + 胶囊留白 88 */
      return 88 + 82;
    }
    if (this.panel === 4) {
      /* 文本：胶囊留白 88 + 输入行（展开时 56） */
      return 88 + (this.txtOpen ? 56 : 0);
    }
    return 88;
  }

  /** 二级条内容是否横向溢出（需要右缘渐隐提示可横滑） */
  subScrollable(): boolean {
    const p: number = this.panel;
    return p === 1 || p === 2 || p === 4 || p === 5 || p === 6 || p === 7;
  }

  /** 二级页标题（显示在时间轴区域的面板顶部，剪映同位置） */
  panelTitle(): string {
    const m: string[] = ['', '剪辑', '音频', '封面', '文本', '贴纸', '画中画', '特效', '素材库', '导出设置'];
    return this.panel >= 0 && this.panel < m.length ? m[this.panel] : '';
  }

  /** 当前面板语义强调色：与底部工具坞各功能色一致 */
  panelColor(): string {
    if (this.panel === 2) {
      return IconColor.dock(1);
    }
    if (this.panel === 4) {
      return IconColor.dock(2);
    }
    if (this.panel === 5) {
      return IconColor.dock(3);
    }
    if (this.panel === 6) {
      return IconColor.dock(4);
    }
    if (this.panel === 7) {
      return IconColor.dock(5);
    }
    if (this.panel === 9) {
      return IconColor.tool('compress');
    }
    if (this.panel === 3) {
      return IconColor.tool('water');
    }
    return IconColor.dock(0);
  }

  /** 面板 id → 坞项 kind */
  panelOf(kind: number): number {
    const m: number[] = [1, 2, 4, 5, 6, 7, 0];
    return kind >= 0 && kind < m.length ? m[kind] : 0;
  }

  /** 坞项配置：按场景过滤（无片段时不出特效等），顺序即剪映底栏顺序 */
  dockEnts(): DockEnt[] {
    const out: DockEnt[] = [];
    out.push(new DockEnt(0, '剪辑'));
    out.push(new DockEnt(1, '音频'));
    out.push(new DockEnt(2, '文本'));
    out.push(new DockEnt(3, '贴纸'));
    out.push(new DockEnt(4, '画中画'));
    if (this.segs.length > 0) {
      out.push(new DockEnt(5, '特效'));
    }
    return out;
  }

  /** 红点：该轨道已有内容时显示（剪映行为：文本/贴纸/画中画/特效加了东西就挂点） */
  dockRed(kind: number): boolean {
    if (kind === 1) {
      return this.lastAudio.length > 0;
    }
    if (kind === 2 || kind === 3) {
      const want: number = kind === 2 ? 1 : 2;
      for (let i = 0; i < this.overlays.length; i++) {
        if (this.overlays[i].kind === want) {
          return true;
        }
      }
      return false;
    }
    if (kind === 4) {
      return this.pipOn;
    }
    if (kind === 5) {
      return this.fx > 0;
    }
    return false;
  }

  /** 面板/底栏切换统一入口：包一层 animateTo，让各组件的 transition 真正播放 */
  pSet(k: number): void {
    animateTo({ duration: 260, curve: curves.springCurve(0, 1, 220, 26) }, () => {
      this.panel = k;
    });
  }

  /** 点坞项：更多给提示，其余切面板并记已浏览 */
  openDock(kind: number): void {
    if (kind === 6) {
      this.openLib();
      return;
    }
    const id: number = this.panelOf(kind);
    const next: number = this.panel === id ? 0 : id;
    this.pSet(next);
    this.selOn = false;
    this.moreClip = false;
    /* 面板高度变化会让视频表面重建，等布局稳定后「抖一下」播放位置，把画面重新画出来 */
    this.panelRefresh();
    if (next !== 0 && this.seenPanels.indexOf(next) < 0) {
      const list: number[] = this.seenPanels.slice(0);
      list.push(next);
      this.seenPanels = list;
    }
  }

  /** 面板/底栏切换后刷新画面：表面会重建，微移 1ms 再回位即可重绘（否则整屏黑） */
  panelRefresh(): void {
    /* 面板/底栏切换会让视频表面重建，暂停态下不去解码 → 整屏黑。
       处理：起播 ~110ms 逼出一帧，再暂停并回落到原位置。 */
    setTimeout(() => {
      try {
        this.vc.start();
      } catch (e) {
      }
      setTimeout(() => {
        try {
          this.vc.pause();
        } catch (e) {
        }
        try {
          this.vc.setCurrentTime(this.curMs / 1000);
        } catch (e) {
        }
      }, 110);
    }, 140);
  }

  /** 轨道区高度：刻度 14 + 胶片 60 + 间距；图层轨 44；添加音频条 34（面板展开时让位） */
  trackH(): number {
    let h: number = 14 + 60 + 4;
    if (this.overlays.length > 0) {
      h += 44;
    }
    if (!this.panelOpen()) {
      h += 34;
    }
    return h;
  }

  qualityLabel(): string {
    if (this.origDirect) {
      return '原画';
    }
    const i: number = Math.max(0, Math.min(4, this.quality));
    return this.resLabels[i];
  }

  /**
   * 推送一帧到编码器。
   * outFps>0 时按 1/outFps 网格重排 PTS，并把帧补/丢到该帧率（无新画面时重复上一帧），
   * 保证 mp4 的 stts 等间隔、时长不变；outFps=0 时按真实时间直推（跟随源）。
   * 返回非空字符串表示编码器报错。
   */
  private async pushFrameGrid(buf: ArrayBuffer, tMs: number): Promise<string> {
    const f: number = this.outFps;
    if (f <= 0) {
      let e: string = NativeTool.encPush(buf, Math.round(tMs * 1000));
      if (e.length > 0) {
        await this.uiSleep(24);
        e = NativeTool.encPush(buf, Math.round(tMs * 1000));
      }
      return e;
    }
    const tgt: number = Math.floor(tMs * f / 1000);
    let guard: number = 0;
    while (this.qIdx < tgt && guard < 3) {
      this.qIdx++;
      const pts: number = Math.round(this.qIdx * 1000000 / f);
      let e: string = NativeTool.encPush(buf, pts);
      if (e.length > 0) {
        await this.uiSleep(24);
        e = NativeTool.encPush(buf, pts);
        if (e.length > 0) {
          return e;
        }
      }
      guard++;
    }
    if (this.qIdx < tgt) {
      this.qIdx = tgt;
    }
    return '';
  }

  /** 当前目标分辨率文本，如 1920×1068 */
  resText(): string {
    const t: number[] = this.targetSize();
    return t[0] + '×' + t[1];
  }

  /** 是否走逐帧合成导出（有叠加/滤镜/空隙），只有这时才能按所选帧率重采样 */
  hasOv(): boolean {
    return this.overlays.length > 0 || this.fx > 0 || this.hasGap();
  }

  /** 当前生效的导出帧率（跟随源时取源帧率） */
  outFpsVal(): number {
    if (this.outFps > 0) {
      return this.outFps;
    }
    return this.fps > 0 ? Math.round(this.fps) : 30;
  }

  /** 帧率档位标签 */
  fpsLabel(v: number): string {
    if (v === 0) {
      return '源';
    }
    return '' + v;
  }

  /** 当前实际视频码率（bps） */
  outBitrate(): number {
    const i: number = Math.max(0, Math.min(4, this.quality));
    const k: number = this.brLvl === 0 ? 0.5 : (this.brLvl === 2 ? 2 : 1);
    /* 帧率联动：以 30fps 为基准，60fps 上浮、24fps 略降（与剪映推荐码率同向） */
    const f: number = Math.max(0.7, Math.min(1.5, 0.7 + 0.3 * this.outFpsVal() / 30));
    return Math.round(this.resMbps[i] * k * f * 1000000);
  }

  /** 推荐码率（Mbps，用于「推荐」标注） */
  recMbps(): number {
    const i: number = Math.max(0, Math.min(4, this.quality));
    return this.resMbps[i];
  }

  /** 预估导出体积（MB） */
  estSize(): number {
    const sec: number = this.totalMs() / 1000;
    const mbps: number = this.origDirect
      ? (this.srcVb > 0 ? this.srcVb / 1000000 : 6)
      : this.outBitrate() / 1000000;
    return Math.max(1, Math.round(sec * mbps / 8));
  }

  /** 导出尺寸文案（如 1920×1080，已按画幅折算） */
  outSizeLabel(): string {
    const s: number[] = this.targetSize();
    return s[0] + '×' + s[1];
  }

  /** 目标分辨率（长边 1080/720，按画幅比例） */
  targetSize(): number[] {
    const srcAr: number = this.srcW > 0 && this.srcH > 0 ? this.srcW / this.srcH : 16 / 9;
    const ar: number = this.effAr() > 0 ? this.effAr() : srcAr;
    const long: number = this.resLong[Math.max(0, Math.min(4, this.quality))];
    if (ar >= 1) {
      return [long, Math.max(2, Math.round(long / ar / 2) * 2)];
    }
    return [Math.max(2, Math.round(long * ar / 2) * 2), long];
  }

  /* ---------------- 时间换算 ---------------- */

  /** 刻度间隔：保证相邻标签至少 34vp，避免拥挤重叠 */
  tickStep(): number {
    const t: number = Math.max(1, this.totalMs());
    const pps: number = this.contentW() / t;
    const cand: number[] = [2000, 5000, 10000, 15000, 30000, 60000, 120000, 300000, 600000];
    for (let i = 0; i < cand.length; i++) {
      if (cand[i] * pps >= 54) {
        return cand[i];
      }
    }
    return 600000;
  }

  rulerTicks(): number[] {
    const out: number[] = [];
    const step: number = this.tickStep();
    const t: number = this.totalMs();
    let m: number = 0;
    while (m <= t) {
      out.push(m);
      m += step;
    }
    return out;
  }

  tickX(ms: number): number {
    return ms / this.totalMs() * this.contentW();
  }

  tickLabel(ms: number): string {
    return Editor.tcShort(ms);
  }

  /** 剪映式时间码：mm:ss */
  static fpsIdx(fps: number): number {
    const arr: number[] = [24, 25, 30, 50, 60];
    const r: number = Math.round(fps);
    let best: number = 0;
    let dif: number = 999;
    for (let i = 0; i < arr.length; i++) {
      const d: number = Math.abs(arr[i] - r);
      if (d < dif) {
        dif = d;
        best = i;
      }
    }
    return best;
  }

  static tcShort(ms: number): string {
    const s: number = Math.max(0, Math.floor(ms / 1000));
    const mm: number = Math.floor(s / 60);
    const ss: number = s % 60;
    return (mm < 10 ? '0' + mm : '' + mm) + ':' + (ss < 10 ? '0' + ss : '' + ss);
  }

  fxColor(): string {
    const cols: string[] = ['#000000', '#FFA43A', '#4C7DFF', '#FFFFFF', '#B5793E',
      '#3FBFA8', '#FF5A3C', '#5B47D6', '#9E9E9E', '#FF6FA8'];
    return this.fx >= 0 && this.fx < cols.length ? cols[this.fx] : '#000000';
  }

  fxLabel(): string {
    const names: string[] = ['原片', '暖阳', '冷调', '鲜明', '复古',
      '清透', '日落', '夜色', '雾面', '果冻'];
    return this.fx >= 0 && this.fx < names.length ? names[this.fx] : '原片';
  }

  /** 画中画：独立视频层，随主轨播放/暂停 */
  addPip(): void {
    if (!this.ready || this.srcPath.length === 0) {
      return;
    }
    const ov: Overlay = new Overlay(this.nextOvId++, 3, '画中画', 0, this.totalMs());
    ov.xr = 0.78;
    ov.yr = 0.26;
    const list: Overlay[] = this.overlays.slice(0);
    list.push(ov);
    this.overlays = list;
    this.selOv = list.length - 1;
    this.pipXr = ov.xr;
    this.pipYr = ov.yr;
    this.pipPath = this.srcPath;
    const meta: MediaMeta | null = NativeTool.probe(this.srcPath);
    if (meta !== null && meta.width > 0 && meta.height > 0) {
      this.pipAr = meta.width / meta.height;
    }
    this.pipOn = true;
    setTimeout(() => {
      try {
        this.vc2.setCurrentTime(this.curMs / 1000);
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'pip seek fail');
      }
    }, 500);
    promptAction.showToast({ message: '已加入画中画视频层，拖动可调位置' });
  }

  /** 打开素材库（列应用目录下的视频） */
  async openLib(): Promise<void> {
    const dir: string = AppStore.outputDir();
    try {
      const all: string[] = await fs.listFile(dir);
      const vids: string[] = [];
      for (let i = 0; i < all.length; i++) {
        const n: string = all[i];
        if (n.endsWith('.mp4') || n.endsWith('.mov') || n.endsWith('.m4v')) {
          vids.push(n);
        }
      }
      const bn: string = this.srcName;
      const isVid: boolean = bn.endsWith('.mp4') || bn.endsWith('.mov') || bn.endsWith('.m4v');
      const rest: string[] = [];
      for (let i = 0; i < vids.length; i++) {
        if (vids[i] !== bn) {
          rest.push(vids[i]);
        }
      }
      if (isVid && bn.length > 0) {
        rest.unshift(bn);
      }
      this.libFiles = rest;
    } catch (e) {
      this.libFiles = [];
    }
    this.pSet(8);
    this.genLibThumbs();
  }

  /** 素材库首帧缩略（只在缺图时取，最多 12 个） */
  async genLibThumbs(): Promise<void> {
    const names: string[] = this.libFiles;
    let got: number = 0;
    for (let i = 0; i < names.length && i < 12; i++) {
      const n: string = names[i];
      if (this.libThumbs.has(n)) {
        continue;
      }
      try {
        const g: media.AVImageGenerator = await media.createAVImageGenerator();
        const f: fs.File = fs.openSync(AppStore.outputDir() + '/' + n, fs.OpenMode.READ_ONLY);
        g.fdSrc = { fd: f.fd };
        const pm: image.PixelMap = await g.fetchFrameByTime(200000,
          media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, { width: 180, height: 100 });
        this.libThumbs.set(n, pm);
        this.libVer++;
        await g.release();
        fs.closeSync(f);
        got++;
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'lib thumb fail');
      }
    }
    if (got > 0) {
      this.libVer++;
    }
  }

  /** 从素材库换入素材 */
  switchSrc(name: string): void {
    const dir: string = AppStore.outputDir();
    this.load(dir + '/' + name, name);
    this.pSet(0);
    promptAction.showToast({ message: '已换入素材：' + name });
  }

  totalMs(): number {
    let t: number = 0;
    for (let i = 0; i < this.segs.length; i++) {
      t += this.segs[i].gapBefore + this.segs[i].dur();
    }
    return t < 1 ? 1 : t;
  }

  /** 是否存在空隙（剪映式留缝） */
  hasGap(): boolean {
    for (let i = 0; i < this.segs.length; i++) {
      if (this.segs[i].gapBefore > 0) {
        return true;
      }
    }
    return false;
  }

  /** 初始缩放：整片一屏铺满（剪映默认全览），双指放大后才进入秒级 */
  initZoom(): number {
    return 1;
  }

  /** 左侧两枚方砖占的宽（随时间轴一起滑走，滑走后这段宽度归轨道用） */
  tileW(): number {
    return 112;
  }

  /** 覆盖行的左边界：跟着方砖滑走，滑走后从 0 起 */
  ovL(): number {
    const x: number = this.tileW() + this.padL() - this.tlOff;
    return x > 0 ? x : 0;
  }

  /** 覆盖行宽度：右缘保持不动 */
  ovWspan(): number {
    const cut: number = this.tileW() + this.padL() - this.tlOff;
    return this.contentW() + (cut < 0 ? -cut : 0);
  }

  /** 中轴到右缘的半屏宽：时间轴内容按它排布，播放头恒钉屏幕正中 */
  useW(): number {
    const w: number = this.trackW / 2;
    return w > 80 ? w : 80;
  }

  contentW(): number {
    /* 末尾预留 36vp 给轨道内「＋」，与设计稿一致（加号压在轨内右端） */
    const w: number = this.useW() * this.zoom - 36;
    return w > 80 ? w : 80;
  }

  /** 整片在半屏内铺满（没放大）：只有缩放档位区分，播放头始终在中轴 */
  tlFit(): boolean {
    return this.contentW() + 8 < this.useW();
  }

  /** 内容左内边距：让 0 秒落在屏幕正中（方砖贴在 0 秒左侧，不占中间空隙） */
  padL(): number {
    const p: number = this.trackW / 2 - this.tileW();
    return p > 0 ? p : 0;
  }

  /** 播放头中心 x：恒钉屏幕正中（剪映同款），内容在它下面滚动 */
  phC(): number {
    return this.trackW / 2;
  }

  /** 帧指纹：抽样 128 个字节做哈希，用于判断预览画面是否已换帧 */
  static frameSig(buf: ArrayBuffer): number {
    const u: Uint8Array = new Uint8Array(buf);
    const len: number = u.length;
    if (len <= 0) {
      return 0;
    }
    const step: number = Math.max(1, Math.floor(len / 128));
    let h: number = 2166136261;
    for (let i = 0; i < len; i += step) {
      h = (h ^ u[i]) * 16777619;
      h = h >>> 0;
    }
    return h;
  }

  /** 画音轨波形：把峰值包络铺满给定宽高 */
  drawWave(w: number, h: number): void {
    if (w <= 0 || h <= 0) {
      return;
    }
    const c: CanvasRenderingContext2D = this.waveCtx;
    c.clearRect(0, 0, w, h);
    const pk: number[] = this.peaks;
    if (pk.length === 0) {
      return;
    }
    c.fillStyle = this.muted ? '#55FFFFFF' : Theme.accent;
    const n: number = pk.length;
    const step: number = w / n;
    const bw: number = step >= 2.5 ? step * 0.72 : 1;
    for (let i = 0; i < n; i++) {
      const v: number = pk[i] / 100;
      const bh: number = Math.max(2, v * (h - 6));
      c.fillRect(i * step, (h - bh) / 2, Math.max(1, bw), bh);
    }
  }

  redrawWave(): void {
    this.drawWave(this.waveW, this.waveH);
  }

  private waveW: number = 0;
  private waveH: number = 0;

  /** 输出时间轴的比例：毫秒 → 像素 */
  scalePx(): number {
    return this.contentW() / this.totalMs();
  }

  /** 某片段起点在输出时间轴上的位置 */
  segOutStart(idx: number): number {
    let t: number = 0;
    for (let i = 0; i < idx && i < this.segs.length; i++) {
      t += this.segs[i].gapBefore + this.segs[i].dur();
    }
    return t;
  }

  /** 当前播放头在输出时间轴上的位置（毫秒） */
  playOutMs(): number {
    if (this.inGap) {
      return this.gapOutMs;
    }
    const s: Seg = this.segs[this.sel];
    if (s === undefined) {
      return 0;
    }
    const inside: number = this.curMs - s.startMs;
    const v: number = this.segOutStart(this.sel) + (inside < 0 ? 0 : inside);
    return v;
  }

  playX(): number {
    const x: number = this.playOutMs() * this.scalePx();
    return x < 0 ? 0 : x;
  }

  /** 中轴播放头：把时间轴滚到 playX，让当前时间落在正中 */
  syncScroll(): void {
    /* 全屏时时间轴 Scroll 不在树上，控制器未绑定，调用 currentOffset/scrollTo 会抛异常导致闪退 */
    if (this.full) {
      return;
    }
    try {
      const target: number = Math.max(0, this.playX() + this.tileW() + this.padL() - this.trackW / 2);
      const cur: number = this.sc.currentOffset().xOffset;
      if (Math.abs(cur - target) < 1.5) {
        return;
      }
      this.progScrollUntil = Date.now() + 160;
      this.sc.scrollTo({ xOffset: target, yOffset: 0 });
      this.tlOff = target;
    } catch (e) {
      // 时间轴尚未完成挂载/卸载时忽略这次滚动同步
    }
  }

  /** 手动滑动/拖动停下后：把中轴对准的时间同步到播放器 */
  onTlSettle(): void {
    const off: number = this.sc.currentOffset().xOffset;
    this.tlOff = off;
    /* 铺满：播放头跟时间走，按左缘换算；放大：播放头钉在中轴，按中轴换算，
       否则松手后 seekOut→syncScroll 会按中轴重算偏移，时间轴被拉回前面 */
    const anchor: number = this.trackW / 2;
    const raw: number = (off + anchor - this.tileW() - this.padL()) / this.scalePx();
    const t0: number = Math.round(raw < 0 ? 0 : raw);
    const t: number = t0 > this.totalMs() ? Math.round(this.totalMs()) : t0;
    if (Math.abs(t - this.playOutMs()) < 40) {
      return;
    }
    this.stopPlay();
    this.seekOut(t);
    /* 回写一次滚动位置，避免 seek 期间的重排把视口挪走 */
    this.sc.scrollTo({ xOffset: off, yOffset: 0 });
  }

  segW(s: Seg): number {
    const w: number = s.dur() * this.scalePx();
    return w < 10 ? 10 : w;
  }

  static tc(ms: number): string {
    const s: number = ms / 1000;
    const m: number = Math.floor(s / 60);
    const r: number = s - m * 60;
    const rs: string = r < 10 ? '0' + r.toFixed(1) : r.toFixed(1);
    const mm: string = m < 10 ? '0' + m : '' + m;
    return mm + ':' + rs;
  }

  /** 输出时间 → 落在哪个片段、源内多少毫秒（空隙处画面全黑） */
  seekOut(outMs: number, noScroll: boolean = false, doSeek: boolean = true): void {
    const n: number = this.segs.length;
    if (n === 0) {
      return;
    }
    let rest: number = outMs < 0 ? 0 : outMs;
    for (let i = 0; i < n; i++) {
      const s: Seg = this.segs[i];
      const g: number = s.gapBefore;
      if (g > 0 && rest < g) {
        this.inGap = true;
        this.gapOutMs = this.segOutStart(i) + rest;
        this.sel = i;
        this.curMs = Math.floor(s.startMs);
        if (doSeek) {
          this.seekVideo(this.curMs);
        }
        if (!noScroll) {
          this.syncScroll();
        }
        return;
      }
      rest -= g;
      if (rest <= s.dur() || i === n - 1) {
        const inside: number = rest > s.dur() ? s.dur() : rest;
        this.inGap = false;
        this.sel = i;
        this.curMs = Math.floor(s.startMs + inside);
        if (doSeek) {
          this.seekVideo(this.curMs);
        }
        if (!noScroll) {
          this.syncScroll();
        }
        return;
      }
      rest -= s.dur();
    }
  }

  /** 横滑过程中的跟手定位：只更新播放头时间与预览，不反向滚屏；视频 seek 限频 */
  scrubTick(): void {
    this.scrubTimer = -1;
    const off: number = this.sc.currentOffset().xOffset;
    this.scrubOff = off;
    const anchor: number = this.trackW / 2;
    const raw: number = (off + anchor - this.tileW() - this.padL()) / this.scalePx();
    let t: number = Math.round(raw < 0 ? 0 : raw);
    if (t > this.totalMs()) {
      t = Math.round(this.totalMs());
    }
    const now: number = Date.now();
    const doSeek: boolean = now - this.lastScrubMs > 80;
    if (doSeek) {
      this.lastScrubMs = now;
    }
    this.seekOut(t, true, doSeek);
  }

  private seekVideo(ms: number): void {
    if (!this.playing && !this.vcPrepared) {
      this.scheduleFrame(ms);
    }
    try {
      this.vc.setCurrentTime(ms / 1000);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'seek failed');
    }
    if (this.pipOn) {
      try {
        this.vc2.setCurrentTime(ms / 1000);
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'pip seek failed');
      }
    }
  }

  seek(ms: number): void {
    this.seekOut(ms);
  }

  /** 单帧步进（按探测到的帧率算） */
  frameStep(dir: number): void {
    const s: Seg = this.segs[this.sel];
    if (s === undefined) {
      return;
    }
    const step: number = Math.round(1000 / this.fps);
    const v: number = this.curMs + dir * step;
    if (v < s.startMs) {
      this.seekOut(this.segOutStart(this.sel));
      return;
    }
    if (v > s.endMs) {
      if (this.sel < this.segs.length - 1) {
        this.seekOut(this.segOutStart(this.sel + 1));
      } else {
        this.seekOut(this.totalMs());
      }
      return;
    }
    this.curMs = Math.floor(v);
    try {
      this.vc.setCurrentTime(this.curMs / 1000);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'frame step failed');
    }
  }

  /* ---------------- 播放 ---------------- */

  private gapTimer: number = -1;

  private clearGapTimer(): void {
    if (this.gapTimer >= 0) {
      clearInterval(this.gapTimer);
      this.gapTimer = -1;
    }
    this.inGap = false;
  }

  /** 播到空隙：暂停视频，播放头按 40ms 步进走过黑场，到点再续播 */
  private enterGap(outStart: number, gapMs: number, nextSrc: number): void {
    this.inGap = true;
    this.gapOutMs = outStart;
    try {
      this.vc.pause();
    } catch (e) {
    }
    this.clearGapTimerKeepState();
    this.gapTimer = setInterval(() => {
      this.gapOutMs += 40;
      if (this.gapOutMs >= outStart + gapMs) {
        this.clearGapTimerKeepState();
        this.inGap = false;
        this.curMs = Math.floor(nextSrc);
        try {
          this.vc.setCurrentTime(nextSrc / 1000);
          if (this.playing) {
            this.vc.start();
          }
        } catch (e) {
          this.playing = false;
        }
      }
    }, 40);
  }

  private clearGapTimerKeepState(): void {
    if (this.gapTimer >= 0) {
      clearInterval(this.gapTimer);
      this.gapTimer = -1;
    }
  }

  togglePlay(): void {
    if (!this.ready) {
      return;
    }
    if (this.playing) {
      this.stopPlay();
      return;
    }
    this.playing = true;
    this.videoAlive = false;
    try {
      this.vc.setCurrentTime(this.curMs / 1000);
      if (this.vcPrepared) {
        this.vc.start();
      }
      if (this.pipOn) {
        this.vc2.start();
      }
    } catch (e) {
      this.playing = true;
    }
    this.startPlayClock();
  }

  /** 播放墙钟：视频层能回调时只靠它刷画面，回调不来（真机不出画）时自己推进时间 */
  private startPlayClock(): void {
    if (this.playTimer >= 0) {
      clearInterval(this.playTimer);
    }
    this.loopOn = true;
    this.runFrameLoop();
    this.playTimer = setInterval(() => {
      if (!this.playing) {
        return;
      }
      if (!this.videoAlive) {
        const next: number = this.curMs + 40;
        if (next >= this.durMs) {
          this.curMs = this.durMs;
          this.onTick(this.durMs);
          this.stopPlay();
          return;
        }
        this.onTick(next);
      }
      /* 只丢最新的目标时间，取帧跟不上时自动丢帧，保证时间不拖慢 */
      if (!this.videoAlive) {
        this.wantMs = this.curMs;
      }
    }, 40);
  }

  private sleep(ms: number): Promise<void> {
    return new Promise<void>((r: () => void) => {
      setTimeout(() => {
        r();
      }, ms);
    });
  }

  /** 播放取帧循环：串行取帧，永远追最新时间点（丢帧不拖时间） */
  private async runFrameLoop(): Promise<void> {
    let cnt: number = 0;
    let t0: number = Date.now();
    while (this.loopOn) {
      const ms: number = this.wantMs;
      if (ms < 0) {
        await this.sleep(6);
        continue;
      }
      this.wantMs = -1;
      if (!this.playing) {
        continue;
      }
      const pm: image.PixelMap | undefined = await this.frameAt(ms);
      if (pm === undefined || !this.loopOn) {
        if (pm !== undefined) {
          pm.release();
        }
        continue;
      }
      const old: image.PixelMap | undefined = this.scrubPm;
      this.scrubPm = pm;
      if (old !== undefined) {
        old.release();
      }
      cnt++;
      if (cnt < 0) {
        hilog.debug(0x0000, 'shiyi', 'frameloop cost=' + this.frameCost);
        t0 = Date.now();
      }
    }
  }

  stopPlay(): void {
    this.playing = false;
    if (this.playTimer >= 0) {
      clearInterval(this.playTimer);
      this.playTimer = -1;
    }
    this.loopOn = false;
    this.wantMs = -1;
    this.clearGapTimer();
    try {
      this.vc.pause();
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'pause failed');
    }
    if (this.pipOn) {
      try {
        this.vc2.pause();
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'pip pause failed');
      }
    }
  }

  /** 播放时到段尾：自动跳到下一段；最后一段播完就停 */
  onTick(ms: number): void {
    if (this.burning) {
      return;
    }
    this.curMs = ms;
    if (!this.playing) {
      return;
    }
    /* 播放：时间轴从固定中轴下滑过 */
    this.syncScroll();
    const s: Seg = this.segs[this.sel];
    if (s === undefined) {
      return;
    }
    if (ms >= s.endMs - 30) {
      const ni: number = this.sel + 1;
      if (ni < this.segs.length) {
        const nxt: Seg = this.segs[ni];
        this.sel = ni;
        this.curMs = Math.floor(nxt.startMs);
        if (nxt.gapBefore > 0) {
          this.enterGap(this.segOutStart(ni), nxt.gapBefore, nxt.startMs);
        } else {
          this.inGap = false;
          try {
            this.vc.setCurrentTime(nxt.startMs / 1000);
            this.vc.start();
          } catch (e) {
            this.playing = false;
          }
        }
      } else {
        this.stopPlay();
        this.seekOut(this.totalMs());
      }
    }
  }

  /* ---------------- 撤销 / 重做 ---------------- */

  serialize(): string {
    const arr: string[] = [];
    for (let i = 0; i < this.segs.length; i++) {
      const s: Seg = this.segs[i];
      arr.push(s.id + ',' + s.startMs + ',' + s.endMs + ',' + s.gapBefore);
    }
    return arr.join('|') + '#s' + Math.round(this.speedPct);
  }

  restore(raw: string): void {
    const list: Seg[] = [];
    let body: string = raw;
    const hp: number = body.indexOf('#s');
    if (hp >= 0) {
      const sp: number = Number(body.substring(hp + 2));
      if (sp > 0) {
        this.speedPct = sp;
      }
      body = body.substring(0, hp);
    }
    const parts: string[] = body.split('|');
    for (let i = 0; i < parts.length; i++) {
      const f: string[] = parts[i].split(',');
      if (f.length >= 3) {
        const sg: Seg = new Seg(Number(f[0]), Number(f[1]), Number(f[2]));
        if (f.length >= 4) {
          sg.gapBefore = Number(f[3]);
        }
        list.push(sg);
      }
    }
    this.segs = list;
    if (this.sel >= this.segs.length) {
      this.sel = this.segs.length - 1;
    }
    if (this.sel < 0) {
      this.sel = 0;
    }
    const s: Seg = this.segs[this.sel];
    if (s !== undefined) {
      this.curMs = s.startMs;
      try {
        this.vc.setCurrentTime(this.curMs / 1000);
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'restore seek failed');
      }
    }
    this.genThumbs();
  }

  /** 记一次可撤销的状态（改片段之前调） */
  snapshot(): void {
    this.history.push(this.serialize());
    if (this.history.length > 30) {
      this.history.splice(0, 1);
    }
    this.redoList = [];
  }

  undo(): void {
    if (this.history.length === 0) {
      promptAction.showToast({ message: '没有可撤销的操作' });
      return;
    }
    this.redoList.push(this.serialize());
    const raw: string = this.history.pop() as string;
    this.restore(raw);
    promptAction.showToast({ message: '已撤销' });
  }

  redo(): void {
    if (this.redoList.length === 0) {
      promptAction.showToast({ message: '没有可重做的操作' });
      return;
    }
    this.history.push(this.serialize());
    const raw: string = this.redoList.pop() as string;
    this.restore(raw);
    promptAction.showToast({ message: '已重做' });
  }

  /* ---------------- 片段操作 ---------------- */

  /** 在播放头处一分为二 */
  split(): void {
    if (this.segs.length === 0) {
      return;
    }
    const at: number = this.curMs;
    // 按播放头所在的那一段来切，不依赖当前选中项
    let idx: number = -1;
    for (let i = 0; i < this.segs.length; i++) {
      const x: Seg = this.segs[i];
      if (at >= x.startMs && at < x.endMs) {
        idx = i;
        break;
      }
    }
    if (idx < 0) {
      promptAction.showToast({ message: '播放头不在任何片段里' });
      return;
    }
    const s: Seg = this.segs[idx];
    if (at - s.startMs < 150 || s.endMs - at < 150) {
      promptAction.showToast({ message: '分割点太靠近片段边缘（至少 0.15 秒）' });
      return;
    }
    this.snapshot();
    const a: Seg = new Seg(this.nextId++, s.startMs, at);
    const b: Seg = new Seg(this.nextId++, at, s.endMs);
    const list: Seg[] = this.segs.slice(0);
    list.splice(idx, 1, a, b);
    this.segs = list;
    this.sel = idx + 1;
    this.genThumbs();
    promptAction.showToast({ message: '已分割' });
  }

  removeSel(): void {
    if (this.segs.length === 0) {
      return;
    }
    if (this.segs.length === 1) {
      promptAction.showToast({ message: '只有一段，不能再删（可只改导出范围）' });
      return;
    }
    this.snapshot();
    const list: Seg[] = this.segs.slice(0);
    list.splice(this.sel, 1);
    this.segs = list;
    this.sel = this.sel >= list.length ? list.length - 1 : this.sel;
    const s: Seg = this.segs[this.sel];
    if (s !== undefined) {
      this.curMs = s.startMs;
    }
    this.genThumbs();
    promptAction.showToast({ message: '已删除该片段' });
  }

  /** 复制当前片段（插到其后） */
  dupSel(): void {
    const s: Seg = this.segs[this.sel];
    if (s === undefined) {
      return;
    }
    this.snapshot();
    const dup: Seg = new Seg(this.nextId++, s.startMs, s.endMs);
    dup.gapBefore = s.gapBefore;
    const list: Seg[] = this.segs.slice(0);
    list.splice(this.sel + 1, 0, dup);
    this.segs = list;
    this.sel = this.sel + 1;
    this.cloneThumbs(s, dup);
    this.genThumbs();
    promptAction.showToast({ message: '已复制片段' });
  }

  /** 只保留当前片段 */
  keepOnlySel(): void {
    const s: Seg = this.segs[this.sel];
    if (s === undefined) {
      return;
    }
    if (this.segs.length === 1) {
      promptAction.showToast({ message: '本来就只有一段' });
      return;
    }
    this.snapshot();
    const only: Seg = new Seg(this.nextId++, s.startMs, s.endMs);
    only.gapBefore = s.gapBefore;
    this.cloneThumbs(s, only);
    this.segs = [only];
    this.sel = 0;
    this.curMs = s.startMs;
    this.genThumbs();
    promptAction.showToast({ message: '已只保留本段' });
  }

  /** 片段前移/后移（dir=-1 前移，1 后移） */
  moveSel(dir: number): void {
    const to: number = this.sel + dir;
    if (to < 0 || to >= this.segs.length) {
      promptAction.showToast({ message: dir < 0 ? '已经是第一段' : '已经是最后一段' });
      return;
    }
    this.snapshot();
    const list: Seg[] = this.segs.slice(0);
    const tmp: Seg = list[this.sel];
    list[this.sel] = list[to];
    list[to] = tmp;
    this.segs = list;
    this.sel = to;
    this.genThumbs();
  }

  /** 恢复成整段原片 */
  resetAll(): void {
    if (!this.ready) {
      return;
    }
    AlertDialog.show({
      title: '恢复整段原片？',
      message: '当前所有分割与裁剪会清空（可以撤销）。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '恢复',
        fontColor: this.panelColor(),
        action: () => {
          this.snapshot();
          this.segs = [new Seg(this.nextId++, 0, this.durMs)];
          this.sel = 0;
          this.curMs = 0;
          this.zoom = 1;
          this.genThumbs();
          promptAction.showToast({ message: '已恢复整段' });
        }
      }
    });
  }

  /** 边界微调；改完把播放头夹回片段内 */
  nudge(edge: number, deltaMs: number): void {
    if (this.segs.length === 0) {
      return;
    }
    const s: Seg = this.segs[this.sel];
    this.snapshot();
    this.applyEdge(s, edge, edge === 0 ? s.startMs + deltaMs : s.endMs + deltaMs);
    this.segs = this.segs.slice(0);
  }

  applyEdge(s: Seg, edge: number, value: number): void {
    if (edge === 0) {
      const v: number = value < 0 ? 0 : (value > s.endMs - 120 ? s.endMs - 120 : value);
      s.startMs = Math.floor(v);
      if (this.curMs < s.startMs) {
        this.curMs = s.startMs;
      }
    } else {
      const v: number = value > this.durMs ? this.durMs : (value < s.startMs + 120 ? s.startMs + 120 : value);
      s.endMs = Math.floor(v);
      if (this.curMs > s.endMs) {
        this.curMs = s.endMs;
      }
    }
  }

  /** 拖动片段改变顺序 */
  moveSeg(from: number, to: number): void {
    if (from === to || from < 0 || to < 0 || from >= this.segs.length || to >= this.segs.length) {
      return;
    }
    const list: Seg[] = this.segs.slice(0);
    const item: Seg = list.splice(from, 1)[0];
    list.splice(to, 0, item);
    this.segs = list;
    this.sel = to;
    this.curMs = this.segs[to].startMs;
  }

  /* ---------------- 拖拽手势 ---------------- */

  private panScale: number = 0;

  panBegin(idx: number, edge: number, x: number): void {
    if (this.busy) {
      return;
    }
    if (edge >= 0) {
      this.snapshot();
    }
    this.panScale = this.scalePx();
    this.panEdge = edge;
    this.panIndex = idx;
    this.sel = idx;
    this.panAccum = 0;
    this.panOriginX = x;
    this.panSwapped = false;
    this.panDx = 0;
    this.panActive = true;
    const s: Seg = this.segs[idx];
    this.panBaseStart = s.startMs;
    this.panBaseEnd = s.endMs;
    hilog.info(0x0000, 'shiyi', 'panBegin idx=%{public}d edge=%{public}d', idx, edge);
  }

  panMove(dx: number): void {
    const s: Seg = this.segs[this.panIndex];
    if (s === undefined) {
      return;
    }
    const sp: number = this.panScale > 0 ? this.panScale : this.scalePx();
    const dMs: number = Math.round(dx / sp);
    if (this.panEdge === 0) {
      this.applyEdge(s, 0, this.panBaseStart + dMs);
      this.segs = this.segs.slice(0);
    } else if (this.panEdge === 1) {
      this.applyEdge(s, 1, this.panBaseEnd + dMs);
      this.segs = this.segs.slice(0);
    } else {
      /* 整段拖动（剪映手感）：完全跟手，松手按落点重新排布，原位置留出空隙 */
      this.panDx = dx;
      this.panAccum = dx;
      this.segs = this.segs.slice(0);
      return;
    }
  }

  /** 用总长算出的相邻片段宽度（拖动换位阈值用） */
  segWRef(idx: number): number {
    if (idx < 0 || idx >= this.segs.length) {
      return 60;
    }
    return this.segW(this.segs[idx]);
  }

  panEnd(): void {
    if (this.panEdge === 2 && this.panActive) {
      this.dropSeg(this.panIndex, this.panDx);
    }
    if (this.panEdge >= 0) {
      this.genThumbs();
    }
    this.panEdge = -1;
    this.panIndex = 0;
    this.panDx = 0;
    this.panActive = false;
  }

  /** 清单里前/后移一位：等价于把片段拖过相邻片段（时间轴横滑不再挂换序手势） */
  moveSegBy(idx: number, dir: number): void {
    const j: number = idx + dir;
    if (this.busy || this.panActive || idx < 0 || j < 0 || j >= this.segs.length) {
      return;
    }
    this.snapshot();
    this.panScale = this.scalePx();
    const from: number = this.segOutStart(idx) + this.segs[idx].gapBefore;
    const target: number = this.segOutStart(j) + this.segs[j].dur() + 2;
    this.dropSeg(idx, (target - from) * this.scalePx());
    this.genThumbs();
  }

  /** 松手落位：拖到哪就放到哪，原位置留成空隙（剪映行为）；落点会被吸到相邻片段边缘 */
  dropSeg(idx: number, dxPx: number): void {
    if (idx < 0 || idx >= this.segs.length || Math.abs(dxPx) < 6) {
      return;
    }
    const scale: number = this.panScale > 0 ? this.panScale : this.scalePx();
    const from: number = this.segOutStart(idx) + this.segs[idx].gapBefore;
    let t: number = from + Math.round(dxPx / scale);
    if (t < 0) {
      t = 0;
    }
    const list: Seg[] = this.segs.slice(0);
    const moved: Seg = list.splice(idx, 1)[0];
    const gMove: number = moved.gapBefore;
    moved.gapBefore = 0;
    if (idx < list.length) {
      list[idx].gapBefore += moved.dur() + gMove;
    }
    let k: number = 0;
    let acc: number = 0;
    while (k < list.length) {
      const s0: Seg = list[k];
      const startK: number = acc + s0.gapBefore;
      if (t <= startK + s0.dur() / 2) {
        break;
      }
      acc = startK + s0.dur();
      k++;
    }
    let gap: number = t - acc;
    if (gap < 0) {
      gap = 0;
    }
    moved.gapBefore = gap;
    if (k < list.length) {
      const startK2: number = acc + list[k].gapBefore;
      list[k].gapBefore = Math.max(0, startK2 - (t + moved.dur()));
    }
    list.splice(k, 0, moved);
    if (moved.gapBefore > 0) {
      /* 落在空隙里：播放头停在空隙、预览按黑场显示 */
      this.inGap = true;
      this.gapOutMs = this.segOutStart(k) + moved.gapBefore;
    }
    hilog.info(0x0000, 'shiyi', 'drop idx=%{public}d dx=%{public}d t=%{public}d k=%{public}d gap=%{public}d dur=%{public}d total=%{public}d', idx, dxPx, t, k, gap, moved.dur(), this.totalMs());
    this.segs = list;
    this.sel = k;
    this.inGap = false;
    this.curMs = Math.floor(moved.startMs);
    this.seekVideo(this.curMs);
  }

  /* ---------------- 导出 ---------------- */

  /** 清本次导出的中间文件：keep 为空表示失败全清，否则保留成品 */
  cleanTemp(dir: string, stamp: number, keep: string): void {
    const pre: string = 'edit_' + stamp;
    try {
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (n.indexOf(pre) !== 0) {
          continue;
        }
        const p: string = dir + '/' + n;
        if (keep.length > 0 && p === keep) {
          continue;
        }
        try {
          fs.unlinkSync(p);
        } catch (e) {
          // ignore
        }
      }
    } catch (e) {
      // ignore
    }
  }

  async doExport(): Promise<void> {
    if (this.srcPath.length === 0) {
      promptAction.showToast({ message: '先在画面中间添加一段视频' });
      return;
    }
    if (this.busy) {
      promptAction.showToast({ message: '正在导出，别急' });
      return;
    }
    if (this.segs.length === 0) {
      promptAction.showToast({ message: '时间轴上还没有片段，拖一段进来' });
      return;
    }
    if (!this.ready) {
      promptAction.showToast({ message: '画面还在加载，稍等一下再导出' });
      return;
    }
    this.stopPlay();
    this.pSet(0);
    this.full = false;
    this.busy = true;
    this.prog = 0;
    this.msg = '准备导出…';
    const dir: string = AppStore.outputDir();
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
    const stamp: number = Date.now();
    let cur: string = '';
    try {
      /* 第一步：粗剪（单段 remux / 多段 concat） */
      const raw: string = dir + '/edit_' + stamp + '.mp4';
      if (this.segs.length === 1) {
        const s: Seg = this.segs[0];
        const r: string = await NativeTool.remux(this.srcPath, raw, s.startMs, s.endMs,
          OutFormat.MP4, (p: number) => {
            this.prog = p * 0.45;
            this.msg = '剪辑中 ' + Math.round(p) + '%';
          });
        if (r.length > 0) {
          throw new Error(r);
        }
      } else {
        let ranges: string = '';
        for (let i = 0; i < this.segs.length; i++) {
          const s: Seg = this.segs[i];
          ranges += (i > 0 ? ';' : '') + Math.round(s.startMs) + ',' + Math.round(s.endMs);
        }
        this.msg = '正在拼接 ' + this.segs.length + ' 段…';
        const r: string = await NativeTool.concat(this.srcPath, raw, ranges, (p: number) => {
          this.prog = p * 0.45;
          if (p < 99) {
            this.msg = '拼接中 ' + Math.round(p) + '%';
          }
        });
        hilog.info(0x0000, 'shiyi', 'concat returned r=' + r);
        if (r === 'cancelled') {
          this.msg = '已取消导出';
          this.busy = false;
          return;
        }
        if (r.length > 0) {
          throw new Error(r);
        }
      }
      cur = raw;

      /* 第二步：清晰度转码（原画直出跳过；选了固定画幅也跳过，末尾按画幅解码裁剪） */
      if (!this.origDirect && this.cropAr === 0) {
        const sz: number[] = this.targetSize();
        const q: string = dir + '/edit_' + stamp + '_' + this.qualityLabel() + '.mp4';
        const opts: TranscodeOpts = {
          width: sz[0],
          height: sz[1],
          videoBitrate: this.outBitrate(),
          audioBitrate: 128000,
          outFormat: OutFormat.MP4,
          videoMime: 'video/avc',
          audioMime: 'audio/mp4a-latm'
        };
        const r2: string = await NativeTool.transcode(cur, q, opts, (p: number) => {
          this.prog = 45 + p * 0.45;
          this.msg = '转码 ' + this.qualityLabel() + ' ' + Math.round(p) + '%';
        });
        if (r2.length > 0) {
          throw new Error(r2);
        }
        cur = q;
      }

      /* 第三步：关闭原声（去音轨） */
      if (this.muted) {
        const meta: MediaMeta | null = NativeTool.probe(cur);
        if (meta !== null && meta.hasAudio) {
          this.msg = '去除音轨…';
          const m: string = dir + '/edit_' + stamp + '_静音.mp4';
          const r3: string = await NativeTool.remuxMode(cur, m, 0, 0, OutFormat.MP4, 1,
            (p: number) => {
              this.prog = 90 + p * 0.1;
            });
          if (r3.length > 0) {
            throw new Error(r3);
          }
          cur = m;
        }
      }

      /* 第四步：叠加层烧录（文本 / 贴纸 / 画中画 / 滤镜）；
         时间轴有空隙时也走这条路：逐帧采集能把空隙渲染成黑场 */
      if (this.overlays.length > 0 || this.fx > 0 || this.hasGap()) {
        this.msg = '烧录叠加层…';
        await this.keepScreenOn(true);
        let bur: string = '';
        try {
          bur = await this.burnOverlays(stamp);
        } finally {
          this.burning = false;
          this.burnMuted = false;
          await this.keepScreenOn(false);
        }
        const meta2: MediaMeta | null = NativeTool.probe(cur);
        /* 含空隙时音轨无法对齐（原生层不能生成静音段），导出为纯画面 */
        const hasA: boolean = meta2 !== null && meta2.hasAudio && !this.muted && !this.hasGap();
        if (hasA) {
          this.msg = '合回原音…';
          const aac: string = dir + '/edit_' + stamp + '_a.m4a';
          const ra: string = await NativeTool.remuxAudio(cur, aac, (p: number) => {
            this.prog = 82 + p * 0.06;
          });
          if (ra.length > 0) {
            throw new Error('提取音轨失败：' + ra);
          }
          const mix: string = dir + '/edit_' + stamp + '_mix.mp4';
          const rm: string = await NativeTool.merge(bur, aac, mix, (p: number) => {
            this.prog = 88 + p * 0.11;
          });
          if (rm.length > 0) {
            throw new Error('音画合流失败：' + rm);
          }
          cur = mix;
        } else {
          cur = bur;
        }
      }

      /* 第五步：变速 / 原声音量 / BGM —— 音频重建（WSOLA 保音调，避免「花栗鼠声」） */
      const wantSpeed: boolean = Math.abs(this.speedPct - 100) > 0.01;
      const volWork: boolean = Math.abs(this.volPct - 100) > 0.01;
      const bgmOn: boolean = this.bgmPath.length > 0;
      if (wantSpeed || volWork || bgmOn) {
        const metaA: MediaMeta | null = NativeTool.probe(cur);
        const curHasAudio: boolean = metaA !== null && metaA.hasAudio;
        /* 含空隙时原声无法对齐（原生层不生成静音段），只能挂 BGM；muted 时原声音量记 0 */
        const mainOk: boolean = curHasAudio && !this.muted && !this.hasGap();
        const audioWork: boolean = bgmOn || (mainOk && (wantSpeed || volWork));
        if (audioWork) {
          this.msg = bgmOn ? '混音处理中…' : '重建音轨…';
          const aOut: string = dir + '/edit_' + stamp + '_aud.m4a';
          const effVol: number = this.muted ? 0 : this.volPct;
          const bgmIn: string = bgmOn ? this.bgmPath : '';
          const ra: string = await NativeTool.mixAudio(cur, bgmIn, aOut, effVol, this.bgmVolPct,
            this.speedPct, (p: number) => {
              this.prog = 82 + p * 0.06;
              this.msg = (bgmOn ? '混音 ' : '音轨 ') + Math.round(p) + '%';
            });
          if (ra === 'cancelled') {
            this.msg = '已取消导出';
            this.busy = false;
            return;
          }
          if (ra.length > 0) {
            throw new Error('音频处理失败：' + ra);
          }
          /* 视频轨：变速缩放时间戳；不变速也要拆出纯视频轨用于合流 */
          const vOut: string = dir + '/edit_' + stamp + '_v.mp4';
          const rv: string = wantSpeed
            ? await NativeTool.remuxSpeed(cur, vOut, this.speedPct, (p: number) => {
              this.prog = 88 + p * 0.03;
            })
            : await NativeTool.remuxMode(cur, vOut, 0, 0, OutFormat.MP4, 1, (p: number) => {
              this.prog = 91 + p * 0.02;
            });
          if (rv.length > 0) {
            throw new Error('视频轨处理失败：' + rv);
          }
          const merged: string = dir + '/edit_' + stamp + '_av.mp4';
          const rm: string = await NativeTool.merge(vOut, aOut, merged, (p: number) => {
            this.prog = 93 + p * 0.04;
          });
          if (rm.length > 0) {
            throw new Error('音画合流失败：' + rm);
          }
          cur = merged;
        } else if (wantSpeed) {
          /* 无法重建音频（无音轨/静音/空隙）：只缩放视频时间戳 */
          this.msg = '变速处理中…';
          const vOut: string = dir + '/edit_' + stamp + '_v.mp4';
          const rv: string = await NativeTool.remuxSpeed(cur, vOut, this.speedPct, (p: number) => {
            this.prog = 82 + p * 0.12;
          });
          if (rv.length > 0) {
            throw new Error('变速失败：' + rv);
          }
          cur = vOut;
        }
      }

      /* 第五步半：画幅裁剪（解码 + 自研编码，不依赖系统转码器；音轨单独并回） */
      if (this.cropAr > 0) {
        const metaC: MediaMeta | null = NativeTool.probe(cur);
        const sw: number = metaC !== null && metaC.width > 0 ? metaC.width : this.srcW;
        const sh: number = metaC !== null && metaC.height > 0 ? metaC.height : this.srcH;
        const rotC: number = metaC !== null ? (((metaC.rotation % 360) + 360) % 360) : 0;
        /* 存储方向与显示方向成 90° 时比例要取倒数，才能得到画面上的目标画幅 */
        const arStore: number = (rotC === 90 || rotC === 270) ? 1 / this.cropAr : this.cropAr;
        let cw: number = sw;
        let ch: number = sh;
        if (sw / sh > arStore) {
          ch = sh;
          cw = Math.round(sh * arStore);
        } else {
          cw = sw;
          ch = Math.round(sw / arStore);
        }
        cw = Math.min(sw - (sw % 16), Math.max(16, Math.round(cw / 16) * 16));
        ch = Math.min(sh - (sh % 16), Math.max(16, Math.round(ch / 16) * 16));
        const cx: number = Math.max(0, Math.round((sw - cw) / 2 / 2) * 2);
        const cy: number = Math.max(0, Math.round((sh - ch) / 2 / 2) * 2);
        const sz: number[] = this.targetSize();
        const cOut: string = dir + '/edit_' + stamp + '_crop.mp4';
        this.msg = '裁剪画幅 ' + this.qualityLabel() + '…';
        const rc: string = await NativeTool.cropVideo(cur, cOut, cx, cy, cw, ch, sz[0], sz[1],
          this.outBitrate(), (p: number) => {
            this.prog = 95 + p * 0.02;
            this.msg = '裁剪画幅 ' + Math.round(p) + '%';
          });
        if (rc === 'cancelled') {
          this.msg = '已取消导出';
          this.busy = false;
          return;
        }
        if (rc.length > 0) {
          throw new Error('裁剪画幅失败：' + rc);
        }
        const keepAudio: boolean = metaC !== null && metaC.hasAudio && !this.muted;
        if (keepAudio) {
          this.msg = '合回原音…';
          const aac: string = dir + '/edit_' + stamp + '_caa.m4a';
          const raa: string = await NativeTool.remuxAudio(cur, aac, (p: number) => {
          });
          if (raa.length === 0) {
            const cmix: string = dir + '/edit_' + stamp + '_cav.mp4';
            const rcm: string = await NativeTool.merge(cOut, aac, cmix, (p: number) => {
              this.prog = 97 + p * 0.01;
            });
            if (rcm.length > 0) {
              throw new Error('音画合流失败：' + rcm);
            }
            cur = cmix;
          } else {
            cur = cOut;
          }
        } else {
          cur = cOut;
        }
      }

      /* 第六步：旋转 / 镜像（改写 tkhd 显示矩阵，无重编码，放最后） */
      if (this.rot90 !== 0 || this.mirror) {
        this.msg = '旋转镜像处理中…';
        const metaR: MediaMeta | null = NativeTool.probe(cur);
        const curRot: number = metaR !== null ? metaR.rotation : 0;
        const target: number = ((((curRot % 360) + 360) % 360) + this.rot90 * 90) % 360;
        const tOut: string = dir + '/edit_' + stamp + '_rot.mp4';
        const rt: string = await NativeTool.transform(cur, tOut, target, this.mirror, (p: number) => {
          this.prog = 94 + p * 0.05;
        });
        if (rt === 'cancelled') {
          this.msg = '已取消导出';
          this.busy = false;
          return;
        }
        if (rt.length > 0) {
          throw new Error('旋转/镜像失败：' + rt);
        }
        cur = tOut;
      }

      /* 终检：产物必须能解析出视频轨，防止静默产出坏文件 */
      const fin: MediaMeta | null = NativeTool.probe(cur);
      if (fin === null || !fin.hasVideo) {
        throw new Error('导出校验失败：产物无法解析');
      }

      this.prog = 100;
      this.outPath = cur;
      this.recordTaskOutput(cur);
      /* 中间文件不留，只留成品 */
      this.cleanTemp(dir, stamp, cur);
      this.msg = '导出完成：' + Fmt.size(NativeTool.fileSize(cur))
        + '（' + this.qualityLabel() + (this.muted ? ' · 已静音' : '') + '）';
      if (this.overlays.length > 0 || this.fx > 0) {
        this.msg = this.msg + '\n叠加层已烧进画面';
      }
      if (this.cropAr > 0) {
        this.msg = this.msg + '\n画幅已裁为 ' + this.rowVal(4);
      }
      if (this.speedPct !== 100) {
        this.msg = this.msg + '\n已变速 ' + fmtSpeed(this.speedPct);
      }
      if (this.rot90 !== 0 || this.mirror) {
        const rotNote: string = this.rot90 !== 0 ? '已旋转 ' + this.rot90 * 90 + '°' : '';
        const mirNote: string = this.mirror ? '已镜像' : '';
        this.msg = this.msg + '\n' + (rotNote.length > 0 && mirNote.length > 0
          ? rotNote + '，' + mirNote : rotNote + mirNote);
      }
      if (this.bgmPath.length > 0) {
        this.msg = this.msg + '\n已混入背景音乐';
      }
      if (this.hasGap()) {
        this.msg = this.msg + '\n空隙已导出为黑场（含空隙时成片无音轨）';
      }
      promptAction.showToast({ message: '已导出，可点「另存为」放入手机' });
    } catch (e) {
      let em: string = '';
      if (e instanceof Error) {
        em = (e as Error).message;
      } else {
        em = '' + e;
      }
      hilog.error(0x0000, 'shiyi', 'export fail raw: ' + em);
      if (em.indexOf('create encoder') >= 0 || em.indexOf('编码器启动失败') >= 0) {
        em = '当前设备没有可用的 H.264 编码器，无法导出视频';
      }
      this.msg = '导出失败：' + em;
      /* 失败时删掉本次留下的空壳/半成品，避免污染「最近成品」 */
      this.cleanTemp(dir, stamp, '');
      hilog.error(0x0000, 'shiyi', 'export fail: ' + em);
    } finally {
      this.busy = false;
    }
  }

  /** 把本次导出的成片记到来源任务上，删除任务时一并清理 */
  recordTaskOutput(path: string): void {
    if (this.taskId.length === 0 || path.length === 0) {
      return;
    }
    for (let i = 0; i < AppStore.tasks.length; i++) {
      const t = AppStore.tasks[i];
      if (t.id === this.taskId) {
        if (t.outPaths === undefined || t.outPaths === null) {
          t.outPaths = [];
        }
        if (t.outPaths.indexOf(path) < 0) {
          t.outPaths.push(path);
          AppStore.save();
        }
        return;
      }
    }
  }

  /** 提取音轨为 m4a：segIdx<0 提取整轨，否则只提取该片段 */
  async extractAudio(segIdx: number): Promise<void> {
    if (!this.ready) {
      return;
    }
    const dir: string = AppStore.outputDir();
    const out: string = dir + '/audio_' + Date.now() + '.m4a';
    try {
      let r: string = '';
      if (segIdx >= 0 && segIdx < this.segs.length) {
        const s0: Seg = this.segs[segIdx];
        r = await NativeTool.remuxMode(this.srcPath, out, s0.startMs, s0.endMs, OutFormat.M4A, 2,
          (p: number) => {
            this.prog = p;
          });
      } else {
        r = await NativeTool.remuxAudio(this.srcPath, out, (p: number) => {
          this.prog = p;
        });
      }
      if (r.length > 0) {
        throw new Error(r);
      }
      this.lastAudio = out;
      promptAction.showToast({ message: '已提取：' + Fmt.size(NativeTool.fileSize(out)) });
    } catch (e) {
      promptAction.showToast({ message: '提取失败（源可能无音轨）' });
    }
  }

  async saveAudio(): Promise<void> {
    if (this.lastAudio.length === 0) {
      promptAction.showToast({ message: '先提取一次音轨' });
      return;
    }
    try {
      const uri: string = await Exporter.saveAs(this.lastAudio, '映刻_音频_' + this.srcName.replace(/\.\w+$/, '') + '.m4a');
      if (uri.length > 0) {
        promptAction.showToast({ message: '音轨已另存' });
      }
    } catch (e) {
      promptAction.showToast({ message: '另存失败' });
    }
  }

  showAudioInfo(): void {
    const meta: MediaMeta | null = NativeTool.probe(this.srcPath);
    if (meta === null || !meta.hasAudio) {
      promptAction.showToast({ message: '当前素材没有音轨' });
      return;
    }
    promptAction.showToast({
      message: '音轨 ' + Math.round(meta.audioBitrate / 1000) + 'kbps · ' + meta.audioMime
    });
  }

  /** 素材库：从相册/文件里挑一个视频导入沙箱并切过去（kind 0=相册 1=文件） */
  async pickClip(kind: number): Promise<void> {
    try {
      let uri: string = '';
      if (kind === 0) {
        const pv: picker.PhotoViewPicker = new picker.PhotoViewPicker();
        const opt: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
        opt.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
        opt.maxSelectNumber = 1;
        const res: picker.PhotoSelectResult = await pv.select(opt);
        if (res.photoUris.length === 0) {
          return;
        }
        uri = res.photoUris[0];
      } else {
        const dv: picker.DocumentViewPicker = new picker.DocumentViewPicker();
        const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
        opt.maxSelectNumber = 1;
        opt.fileSuffixFilters = ['视频|.mp4,.mov,.m4v'];
        const uris: string[] = await dv.select(opt);
        if (uris.length === 0) {
          return;
        }
        uri = uris[0];
      }
      const nm: string = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dst: string = AppStore.outputDir() + '/lib_' + Date.now() + '_' + nm;
      const r: string = await Exporter.importTo(uri, dst);
      if (r.length > 0) {
        await this.load(r, nm);
        await this.openLib();
        promptAction.showToast({ message: '已导入 ' + nm });
      }
    } catch (e) {
      promptAction.showToast({ message: '选择视频失败或已取消' });
    }
  }

  /** 选择本地音乐导入沙箱作为 BGM（导出时混入） */
  async pickBgm(): Promise<void> {
    try {
      const pv: picker.DocumentViewPicker = new picker.DocumentViewPicker();
      const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['音乐|.mp3,.m4a,.aac,.flac'];
      const uris: string[] = await pv.select(opt);
      if (uris.length === 0) {
        return;
      }
      const uri: string = uris[0];
      const name: string = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dst: string = AppStore.outputDir() + '/bgm_' + Date.now() + '_' + name;
      const r: string = await Exporter.importTo(uri, dst);
      if (r.length > 0) {
        this.bgmPath = dst;
        this.bgmName = name;
        promptAction.showToast({ message: '已添加音乐，导出时混入' });
      }
    } catch (e) {
      promptAction.showToast({ message: '选择音乐失败或已取消' });
    }
  }

  async keepScreenOn(on: boolean): Promise<void> {
    try {
      const ctx = getContext(this) as Context;
      const w: window.Window = await window.getLastWindow(ctx);
      w.setWindowKeepScreenOn(on);
    } catch (e) {
    }
  }

  uiSleep(ms: number): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      setTimeout(resolve, ms);
    });
  }

  /** 抓一次预览区快照，偶发失败自动重试 */
  async snapBox(): Promise<image.PixelMap> {
    let last: string = '';
    for (let k = 0; k < 5; k++) {
      try {
        return await componentSnapshot.get('pvBox');
      } catch (e) {
        last = (e instanceof Error) ? (e as Error).message : '' + e;
        await this.uiSleep(150);
      }
    }
    throw new Error('快照失败：' + last);
  }

  /** 只抓一次快照并读进 full，返回该帧指纹（用于判断预览是否已换帧）；失败抛错 */
  async grabSig(full: ArrayBuffer): Promise<number> {
    let last: string = '';
    for (let k = 0; k < 2; k++) {
      try {
        const p: image.PixelMap = await this.snapBox();
        await p.readPixelsToBuffer(full);
        try {
          await p.release();
        } catch (e) {
        }
        return Editor.frameSig(full);
      } catch (e) {
        last = (e instanceof Error) ? (e as Error).message : '' + e;
        await this.uiSleep(80);
      }
    }
    throw new Error('取帧失败：' + last);
  }

  /** 从整屏缓冲区裁出画幅 RGBA（宽高取偶数） */
  cropFrame(dst: ArrayBuffer, full: ArrayBuffer, cw: number, ch: number,
            cx: number, cy: number, rowFull: number): void {
    const src: Uint8Array = new Uint8Array(full);
    const out: Uint8Array = new Uint8Array(dst);
    const rowBytes: number = cw * 4;
    const pitch: number = rowFull > 0 ? rowFull : cw * 4;
    for (let r = 0; r < ch; r++) {
      const so: number = (cy + r) * pitch + cx * 4;
      out.set(src.subarray(so, so + rowBytes), r * rowBytes);
    }
  }

  /** 快照预览区并按画幅裁出 RGBA 帧（宽高取偶数）；快照偶发失败自动重试 */
  async snapPicFrame(dst: ArrayBuffer, full: ArrayBuffer, cw: number, ch: number,
                     cx: number, cy: number, rowFull: number): Promise<void> {
    await this.grabSig(full);
    this.cropFrame(dst, full, cw, ch, cx, cy, rowFull);
  }

  /**
   * 叠加层烧录：逐帧 seek 预览 → 快照 → 裁剪 RGBA → 原生 NV12 编码
   * 返回无声中间视频路径；失败抛错
   */
  async burnOverlays(stamp: number): Promise<string> {
    const dir: string = AppStore.outputDir();
    const out: string = dir + '/edit_' + stamp + '_burn.mp4';
    const fps: number = 15;
    const total: number = this.totalMs();
    this.stopPlay();
    /* 烧录前先关旋转/镜像可视化（burning 强制默认布局），保证首帧裁剪盒与实际渲染一致 */
    this.burning = true;
    /* 先定位首帧，量出画幅与裁剪矩形 */
    this.seekOut(0);
    await this.uiSleep(150);
    const pm0: image.PixelMap = await this.snapBox();
    const info: image.ImageInfo = await pm0.getImageInfo();
    const fullW: number = info.size.width;
    const fullH: number = info.size.height;
    const scale: number = this.pvW > 0 ? fullW / this.pvW : 1;
    let cwRaw: number = Math.round(this.picW() * scale);
    let chRaw: number = Math.round(this.picH() * scale);
    if (this.cropAr > 0) {
      /* 固定画幅：直接从源中心裁一条，不受预览窄条分辨率限制 */
      if (fullW / fullH > this.cropAr) {
        chRaw = fullH;
        cwRaw = Math.round(fullH * this.cropAr);
      } else {
        cwRaw = fullW;
        chRaw = Math.round(fullW / this.cropAr);
      }
    }
    let cw: number = cwRaw - (cwRaw % 16);
    let ch: number = chRaw - (chRaw % 16);
    if (cw < 2 || ch < 2) {
      cw = fullW - (fullW % 2);
      ch = fullH - (fullH % 2);
    }
    const cx: number = this.cropAr > 0
      ? Math.max(0, Math.round((fullW - cw) / 2))
      : Math.max(0, Math.min(fullW - cw, Math.round(this.picX() * scale)));
    const cy: number = this.cropAr > 0
      ? Math.max(0, Math.round((fullH - ch) / 2))
      : Math.max(0, Math.min(fullH - ch, Math.round(this.picY() * scale)));
    pm0.release();

    const frame: ArrayBuffer = new ArrayBuffer(cw * ch * 4);
    /* 空隙用纯黑 RGBA 帧（A=255）填，不依赖预览是否被 Video 表面盖住 */
    const blackBuf: ArrayBuffer = new ArrayBuffer(cw * ch * 4);
    {
      const bu: Uint8Array = new Uint8Array(blackBuf);
      for (let i = 3; i < bu.length; i += 4) {
        bu[i] = 255;
      }
    }
    const stride: number = info.stride > 0 ? info.stride : fullW * 4;
    const fullBuf: ArrayBuffer = new ArrayBuffer(stride * fullH);
    const r0: string = NativeTool.encStart(cw, ch, fps, Math.round(cw * ch * fps * 0.10), out);
    if (r0.length > 0) {
      throw new Error('编码器启动失败：' + r0);
    }
    try {
      /* 时间轴（单段/多段统一）：走「连续播放采集」——按段连续 1x 播放，边播边抓，
         抓多少帧就用实际采样率作为输出帧率，画面顺、总耗时≈素材时长 */
      {
        const segN: number = this.segs.length;
        const prevSel: number = this.selOv;
        this.burnMuted = true;
        /* 采集前取消图层选中，避免选中框（红色描边）被烧进画面 */
        this.selOv = -1;
        try {
          this.getUIContext().getFocusController().clearFocus();
        } catch (e) {
        }
        await this.uiSleep(150);
        const t0: number = Date.now();
        this.qIdx = -1;
        let cnt: number = 0;
        let dSnap: number = 0;
        let dPush: number = 0;
        let stop: boolean = false;
        let acc: number = 0;
        const loops: number = segN === 0 ? 1 : segN;
        for (let si = 0; si < loops && !stop; si++) {
          const segDur: number = segN === 0 ? total : this.segs[si].dur();
          const gapB: number = segN === 0 ? 0 : this.segs[si].gapBefore;
          if (gapB > 0) {
            /* 空隙：预览已切成黑场，按 15fps 抓黑帧灌进去（走与正常帧同一条路径，避免编码器被突发灌爆） */
            /* 空隙黑场按真实时间走：pts 用墙钟偏移，掉帧也不会把空隙时长算短 */
            this.inGap = true;
            const g0: number = Date.now();
            let qn: number = 0;
            while (Date.now() - g0 < gapB) {
              const gt: number = Math.min(total, acc + (Date.now() - g0));
              this.gapOutMs = gt;
              const pg: string = await this.pushFrameGrid(blackBuf, gt);
              if (pg.length > 0) {
                stop = true;
                break;
              }
              cnt++;
              qn++;
              if (qn % 15 === 14) {
                this.msg = '烧录黑场 ' + Math.min(100, Math.round(gt / total * 100)) + '%';
              }
              await this.uiSleep(Math.round(1000 / fps));
            }
            this.inGap = false;
            acc += gapB;
          }
          if (segDur <= 0) {
            acc += segDur;
            continue;
          }
          this.seekOut(acc);
          await this.uiSleep(220);
          try {
            /* 烧录按墙钟推进；playing 速率由 Video 的 currentProgressRate 联动 burning 强制 1× */
            this.vc.start();
          } catch (e) {
            this.burning = false;
            this.burnMuted = false;
            this.selOv = prevSel;
            throw new Error('预览起播失败');
          }
          const ts: number = Date.now();
          while (!stop) {
            const el: number = Date.now() - ts;
            if (el >= segDur - 30) {
              break;
            }
            const segStart: number = segN === 0 ? 0 : this.segs[si].startMs;
            this.curMs = Math.floor(segStart + el);
            const tsn: number = Date.now();
            await this.snapPicFrame(frame, fullBuf, cw, ch, cx, cy, stride);
            dSnap += Date.now() - tsn;
            const tpu: number = Date.now();
            const g: number = Math.min(total, acc + el);
            const pr: string = await this.pushFrameGrid(frame, g);
            if (pr.length > 0) {
              stop = true;
            }
            cnt++;
            dPush += Date.now() - tpu;
            if (cnt % 12 === 0) {
              const pct: number = Math.min(100, Math.round(g / total * 100));
              this.msg = '烧录叠加 ' + pct + '%';
              this.prog = 45 + pct * 0.35;
              await this.uiSleep(0);
            }
          }
          try {
            this.vc.pause();
          } catch (e) {
          }
          acc += segDur;
          if (acc >= total - 30) {
            break;
          }
        }
        this.burning = false;
        this.burnMuted = false;
        this.selOv = prevSel;
        if (cnt < 2) {
          throw new Error('采集帧过少：' + cnt);
        }
        const played: number = Math.max(1000, Math.min(total, Date.now() - t0));
        const realFps: number = cnt * 1000 / played;
        this.prog = 80;
        try {
          const tp: string = dir + '/edit_' + stamp + '_timing.txt';
          const tf: fs.File = fs.openSync(tp, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
          fs.writeSync(tf.fd, 'frames=' + cnt + ' snapAvg=' + (dSnap / cnt).toFixed(1) +
            ' pushAvg=' + (dPush / cnt).toFixed(1) + ' wall=' + (Date.now() - t0));
          fs.closeSync(tf);
        } catch (e) {
        }
        /* 目标帧率：选择固定档位就按该帧率写时基（采集帧按真实 PTS 排，时长不变） */
        const tfFps: number = this.outFps > 0 ? this.outFps : realFps;
        const rf: string = NativeTool.encFinish(tfFps);
        if (rf.length === 0 || rf.indexOf('/') < 0) {
          throw new Error('编码收尾失败：' + rf);
        }
        return out;
      }
    } catch (e) {
      NativeTool.encAbort();
      throw e as Error;
    }
  }

  async saveOut(): Promise<void> {
    if (this.outPath.length === 0) {
      return;
    }
    try {
      const base: string = this.srcName.replace(/\.\w+$/, '');
      const uri: string = await Exporter.saveAs(this.outPath, base + '_剪辑.mp4');
      if (uri.length > 0) {
        promptAction.showToast({ message: '已另存' });
      }
    } catch (e) {
      promptAction.showToast({ message: '另存失败：' + JSON.stringify(e) });
    }
  }

  /* ---------------- 界面 ---------------- */

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
    Column() {
      /* 状态栏占位：沉浸全屏下顶栏会被系统状态栏压住，导出按钮点不到 */
      if (!this.full) {
        Row().width('100%').height(this.statusH > 0 ? this.statusH : 36)
      }
      /* 顶栏：关闭 / 名称 / 清晰度 / 导出 */
      if (!this.full) {
        Row({ space: 6 }) {
          /* 关闭：图形 26，热区 46，与清晰度文字等高 */
          Stack({ alignContent: Alignment.Center }) {
            this.ic('close', 26, false)
          }
          .width(46)
          .height(46)
          .borderRadius(12)
          .onClick(() => {
            this.stopPlay();
            router.back();
          })

          Blank()

          /* 清晰度：中性胶囊，不抢导出的注意力 */
          Text(this.qualityLabel() + ' ⌄')
            .fontSize(12)
            .fontColor('#D6DAE2')
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor('#1AFFFFFF')
            .onClick(() => {
              this.pSet(this.panel === 9 ? 0 : 9);
            })

          /* 导出：主行动，胶囊化 + 主色实底 */
          Text(this.busy ? '导出中' : '导出')
            .fontSize(13.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.onAccent)
            .textAlign(TextAlign.Center)
            .height(34)
            .padding({ left: 19, right: 19 })
            .borderRadius(17)
            .backgroundColor(this.busy ? '#4A4A4A' : Theme.solid)
            .margin({ left: 2 })
            .onClick(() => {
              this.doExport();
            })
        }
        .width('100%')
        .height(52)
        .padding({ left: 8, right: 12 })
        .alignItems(VerticalAlign.Center)
      }

      /* 预览：设计稿的 5:4 白边圆角卡片（1204×963 / 1316 屏，左右各 16vp） */
      Column() {
      Stack({ alignContent: Alignment.TopEnd }) {
        /* 画布卡片：圆角 + 细边，把整块黑底收成一张"监视器" */
        Stack({ alignContent: Alignment.BottomEnd }) {
          if (this.ready) {
            if (this.posterPm() !== undefined) {
              Image(this.posterPm())
                .width(this.pvRotOn() ? this.rotBoxW() : this.pvBoxW())
                .height(this.pvRotOn() ? this.rotBoxH() : this.pvBoxH())
                .objectFit(this.pvRotOn() ? ImageFit.Fill : (this.cropAr > 0 ? ImageFit.Cover : ImageFit.Contain))
                .position({
                  x: this.pvRotOn() ? (this.pvW - this.rotBoxW()) / 2 : this.pvBoxX(),
                  y: this.pvRotOn() ? (this.pvH - this.rotBoxH()) / 2 : this.pvBoxY()
                })
                .rotate({
                  angle: this.pvRotOn() ? this.rot90 * 90 : 0,
                  centerX: '50%',
                  centerY: '50%'
                })
                .scale({
                  x: this.pvRotOn() && this.mirror ? -1 : 1,
                  y: 1,
                  centerX: '50%',
                  centerY: '50%'
                })
                .draggable(false)
            }
            Video({
              src: this.fileUri(this.srcPath),
              controller: this.vc,
              /* 变速预览：@State 联动动态更新；烧录期间强制 1×（按墙钟采帧） */
              currentProgressRate: this.burning ? 1 : this.speedPct / 100
            })
              .width(this.pvRotOn() ? this.rotBoxW() : this.pvBoxW())
              .height(this.pvRotOn() ? this.rotBoxH() : this.pvBoxH())
              .objectFit(this.pvRotOn() ? ImageFit.Fill : (this.cropAr > 0 ? ImageFit.Cover : ImageFit.Contain))
              .position({
                x: this.pvRotOn() ? (this.pvW - this.rotBoxW()) / 2 : this.pvBoxX(),
                y: this.pvRotOn() ? (this.pvH - this.rotBoxH()) / 2 : this.pvBoxY()
              })
              .rotate({
                angle: this.pvRotOn() ? this.rot90 * 90 : 0,
                centerX: '50%',
                centerY: '50%'
              })
              .scale({
                x: this.pvRotOn() && this.mirror ? -1 : 1,
                y: 1,
                centerX: '50%',
                centerY: '50%'
              })
              .controls(false)
              .autoPlay(false)
              .muted(this.burnMuted)
              .onUpdate((e?: VidTick) => {
                if (e !== undefined) {
                  const ms: number = Math.round(e.time * 1000);
                  if (ms >= 0) {
                    this.videoAlive = true;
                    this.onTick(ms);
                  }
                }
              })
              .onPrepared((e?: PreparedInfo) => {
                this.vcPrepared = true;
                hilog.info(0x0000, 'shiyi', 'video prepared dur=' + (e === undefined ? -1 : e.duration));
                try {
                  this.vc.setCurrentTime(this.curMs / 1000);
                } catch (err) {
                  hilog.warn(0x0000, 'shiyi', 'prepared seek fail');
                }
                if (this.playing) {
                  try {
                    this.vc.start();
                  } catch (err) {
                    hilog.warn(0x0000, 'shiyi', 'prepared start fail');
                  }
                }
              })
              .onError((e?: BusinessError) => {
                hilog.error(0x0000, 'shiyi', 'video onError code=' + (e === undefined ? -1 : e.code) +
                  ' msg=' + (e === undefined ? '' : e.message) + ' src=' + this.srcPath);
              })
              .onFinish(() => {
                this.onTick(this.durMs);
              })
            /* 暂停/拖动时的当前帧：视频层本身不出画时用它顶上，保证预览跟手 */
            if (this.scrubPm !== undefined && !this.inGap && !this.vcPrepared) {
              Image(this.scrubPm)
                .width(this.pvRotOn() ? this.rotBoxW() : '100%')
                .height(this.pvRotOn() ? this.rotBoxH() : '100%')
                .objectFit(this.pvRotOn() ? ImageFit.Fill : ImageFit.Contain)
                .position({
                  x: this.pvRotOn() ? (this.pvW - this.rotBoxW()) / 2 : 0,
                  y: this.pvRotOn() ? (this.pvH - this.rotBoxH()) / 2 : 0
                })
                .rotate({
                  angle: this.pvRotOn() ? this.rot90 * 90 : 0,
                  centerX: '50%',
                  centerY: '50%'
                })
                .scale({
                  x: this.pvRotOn() && this.mirror ? -1 : 1,
                  y: 1,
                  centerX: '50%',
                  centerY: '50%'
                })
                .draggable(false)
            }
            if (this.inGap) {
              Row()
                .width('100%')
                .height('100%')
                .backgroundColor('#000000')
            }
          } else if (this.srcPath.length === 0) {
            /* 空编辑器：先进来，再在画布里添加视频 */
            Column({ space: 12 }) {
              Stack({ alignContent: Alignment.Center }) {
                Circle({ width: 54, height: 54 }).fill('#1AFFFFFF')
                Line().width(20).height(2).stroke('#FFFFFF').strokeWidth(2)
                Line().width(2).height(20).stroke('#FFFFFF').strokeWidth(2)
              }
              .width(54)
              .height(54)
              Text('添加视频开始剪辑')
                .fontSize(13)
                .fontColor(Skin.sub)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .zIndex(9)
            .onClick(() => {
              this.pickMenu = true;
            })
          } else {
            Text('载入中…').fontSize(12).fontColor(Skin.dim)
          }
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .borderRadius(this.full ? 0 : 12)
        .border({ width: this.full ? 0 : 1, color: '#16FFFFFF' })

        /* 画中画视频层 */
        if (this.pipOn && this.pipLive() && this.pipPath.length > 0) {
          Stack({ alignContent: Alignment.Center }) {
            Video({ src: this.fileUri(this.pipPath), controller: this.vc2 })
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Cover)
              .controls(false)
              .autoPlay(false)
              .muted(true)
          }
          .width(this.pipW())
          .height(this.pipH())
          .borderRadius(3)
          .clip(true)
          .border({ width: 1, color: '#CCFFFFFF' })
          .position({
            x: this.picX() + this.picW() * this.pipXS() - this.pipW() / 2,
            y: this.picY() + this.picH() * this.pipYS() - this.pipH() / 2
          })
          .hitTestBehavior(HitTestMode.None)
        }

        /* 画面滤镜色层（特效面板） */
        if (this.fx > 0) {
          Row()
            .width(this.picW())
            .height(this.picH())
            .position({ x: this.picX(), y: this.picY() })
            .backgroundColor(this.fxColor())
            .opacity(this.fxStrength / 100 * 0.5)
            .hitTestBehavior(HitTestMode.None)
        }

        /* 文本 / 贴纸 / 画中画 叠加层 */
        Stack({ alignContent: Alignment.TopStart }) {
          ForEach(this.overlays, (ov: Overlay, i: number) => {
            if (this.ovActive(ov)) {
              Stack({ alignContent: Alignment.Center }) {
                if (ov.kind === 1) {
                  Text(ov.content)
                    .fontSize(ov.size)
                    .fontColor(ov.color)
                    .fontWeight(FontWeight.Medium)
                    .textShadow(ov.outline
                      ? { radius: 4, color: '#E6000000', offsetX: 0, offsetY: 0 }
                      : { radius: 3, color: '#66000000', offsetX: 0, offsetY: 2 })
                    .padding(ov.bgOn ? 4 : 0)
                    .backgroundColor(ov.bgOn ? '#73000000' : '#00000000')
                    .borderRadius(ov.bgOn ? 4 : 0)
                    .maxLines(3)
                    .textAlign(TextAlign.Center)
                } else if (ov.kind === 2) {
                  Text(ov.content)
                    .fontSize(ov.size)
                    .textShadow({ radius: 3, color: '#99000000', offsetX: 0, offsetY: 2 })
                } else {
                  Stack({ alignContent: Alignment.TopStart }) {
                    Row()
                      .width('100%')
                      .height('100%')
                      .border({ width: 1, color: '#B3FFFFFF' })
                      .borderRadius(4)
                    Text('画中画')
                      .fontSize(8)
                      .fontColor('#FFFFFF')
                      .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                      .backgroundColor('#66000000')
                      .borderRadius(3)
                      .margin({ left: 3, top: 3 })
                  }
                  .width('100%')
                  .height('100%')
                }
              }
              .width(this.cvW(ov))
              .height(this.cvH(ov))
              .border({ width: (i === this.selOv && ov.kind !== 3) ? 1 : 0, color: Theme.tint('66') })
              .borderRadius(6)
              .backgroundColor((i === this.selOv && ov.kind !== 3) ? '#11FE2C55' : '#00000000')
              .position({
                x: this.picX() + this.picW() * (i === this.dragOvIdx ? this.dragPx : ov.xr) - this.ovHalfW(ov),
                y: this.picY() + this.picH() * (i === this.dragOvIdx ? this.dragPy : ov.yr) - this.ovHalfH(ov)
              })
            }
          }, (ov: Overlay) => 'o' + ov.id + '_' + ov.content + '_' + ov.startMs + '_' + ov.endMs +
            '_' + ov.size + '_' + ov.color + '_' + ov.xr + '_' + ov.yr +
            '_' + ov.outline + '_' + ov.bgOn + '_' + (ov.pm !== undefined ? 1 : 0))
        }
        .width('100%')
        .height('100%')
        .gesture(
          GestureGroup(GestureMode.Parallel,
            PanGesture({ fingers: 1, distance: 4 })
              .onActionStart((e: GestureEvent) => {
                const lx: number = e.fingerList[0].localX as number;
                const ly: number = e.fingerList[0].localY as number;
                this.dragOv = this.hitOv(lx, ly);
                if (this.dragOv >= 0) {
                  this.selOv = this.dragOv;
                  this.dragPx = this.overlays[this.dragOv].xr;
                  this.dragPy = this.overlays[this.dragOv].yr;
                  this.dragDragX0 = this.overlays[this.dragOv].xr;
                  this.dragDragY0 = this.overlays[this.dragOv].yr;
                  this.dragOvIdx = this.dragOv;
                }
              })
              .onActionUpdate((e: GestureEvent) => {
                if (this.dragOv < 0 || this.dragOv >= this.overlays.length) {
                  return;
                }
                const pw: number = this.picW() > 0 ? this.picW() : 360;
                const ph: number = this.picH() > 0 ? this.picH() : 640;
                const b0x: number = this.overlays[this.dragOv].xr;
                const b0y: number = this.overlays[this.dragOv].yr;
                let nx: number = this.dragDragX0 >= 0 ? this.dragDragX0 + e.offsetX / pw : b0x;
                let ny: number = this.dragDragY0 >= 0 ? this.dragDragY0 + e.offsetY / ph : b0y;
                nx = nx < 0.06 ? 0.06 : (nx > 0.94 ? 0.94 : nx);
                ny = ny < 0.06 ? 0.06 : (ny > 0.94 ? 0.94 : ny);
                this.dragPx = nx;
                this.dragPy = ny;
              })
              .onActionEnd(() => {
                if (this.dragOv >= 0 && this.dragOv < this.overlays.length) {
                  const fx: number = this.dragPx;
                  const fy: number = this.dragPy;
                  this.patchOv(this.dragOv, (o: Overlay) => {
                    o.xr = fx;
                    o.yr = fy;
                  });
                }
                this.dragOv = -1;
                this.dragOvIdx = -1;
              }),
            TapGesture({ count: 1 })
              .onAction((e: GestureEvent) => {
                /* 空编辑器：点画面即添加视频 */
                if (this.srcPath.length === 0) {
                  this.pickMenu = true;
                  return;
                }
                if (this.panel === 0) {
                  this.togglePlay();
                }
              })
          )
        )

        
        /* 选中片段：画布品红描边（剪映选中态） */
        if (this.selOn && this.segs.length > 0) {
          Row()
            .width(this.picW())
            .height(this.picH())
            .border({ width: 2, color: Theme.accent })
            .position({ x: this.picX(), y: this.picY() })
            .hitTestBehavior(HitTestMode.None)
        }

        if (this.full) {
          Text('退出全屏')
            .fontSize(11)
            .fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 6, bottom: 6 })
            .margin({ right: 12, top: 12 })
            .borderRadius(14)
            .backgroundColor('#44000000')
            .onClick(() => {
              this.full = false;
              /* 退出全屏瞬间时间轴刚重新挂载，不做滚动同步，避免控制器未绑定抛错 */
              this.seekOut(this.playOutMs(), true);
            })
        }

        /* 预览左下时间胶囊 + 右下全屏（设计稿 35） */
        if (!this.full && this.pvH > 80) {
          Row({ space: 8 }) {
            Row({ space: 6 }) {
              Stack({ alignContent: Alignment.Center }) {
                this.ic(this.playing ? 'pause' : 'play', 10, false)
              }
              .width(12)
              .height(12)
              Text(Editor.tcShort(this.playOutMs()) + ' / ' + Editor.tcShort(this.totalMs()))
                .fontSize(12)
                .fontColor('#FFFFFF')
                .fontFeature("'tnum' 1")
            }
            .height(28)
            .padding({ left: 10, right: 12 })
            .borderRadius(14)
            .backgroundColor('#73000000')
            .onClick(() => {
              this.togglePlay();
            })

            Blank()

            Stack({ alignContent: Alignment.Center }) {
              this.fsGlyph(16)
            }
            .width(30)
            .height(30)
            .borderRadius(8)
            .backgroundColor('#73000000')
            .onClick(() => {
              this.full = true;
              /* 先切全屏会卸载时间轴 Scroll，同步滚动必须跳过 */
              this.seekOut(this.playOutMs(), true);
            })
          }
          .width('100%')
          .padding({ left: 12, right: 12 })
          .position({ x: 0, y: this.pvH - 42 })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .clip(true)
      .id('pvBox')
      .onAreaChange((o: Area, n: Area) => {
        const w: number = Number(n.width);
        const h: number = Number(n.height);
        if (w > 0 && Math.abs(w - this.pvW) > 0.5) {
          this.pvW = w;
        }
        if (h > 0 && Math.abs(h - this.pvH) > 0.5) {
          this.pvH = h;
        }
      })
      }
      .width('100%')
      .height(this.full ? '100%' : this.scrW() * 1.02 - this.tlOverH())
      .animation({ duration: 220, curve: Curve.FastOutSlowIn })
      .padding(this.full ? 0 : { left: 10, right: 10 })
      .justifyContent(FlexAlign.Start)

      /* 控制行（剪映真机同序）：▶ 原声ON ↶ ↷ …… ⛶ */
      if (!this.full) {
        Row({ space: 0 }) {
          /* 播放：圆底主控 */
          Stack({ alignContent: Alignment.Center }) {
            this.ic(this.playing ? 'pause' : 'play', 15, false)
          }
          .width(34)
          .height(34)
          .borderRadius(17)
          .backgroundColor('#16FFFFFF')
          .onClick(() => {
            this.togglePlay();
          })

          /* 原声：去掉 7px 的 ON/OFF 小字，靠底色与图标表达 */
          Stack({ alignContent: Alignment.Center }) {
            this.ic(this.muted ? 'mute' : 'speaker', 22, false)
          }
          .width(44)
          .height(44)
          .borderRadius(22)
          .backgroundColor(this.muted ? '#26FF6B6B' : '#00000000')
          .margin({ left: 4 })
          .onClick(() => {
            this.muted = !this.muted;
            promptAction.showToast({ message: this.muted ? '导出时关闭原声' : '导出保留原声' });
          })

          this.histIco(false, this.history.length > 0, () => {
            this.undo();
          })
          this.histIco(true, this.redoList.length > 0, () => {
            this.redo();
          })

          Blank()

          /* 缩放：一个胶囊包住一对，不再是两个裸符号 */
          Row({ space: 0 }) {
            Stack({ alignContent: Alignment.Center }) {
              Text('－')
                .fontSize(15)
                .fontColor('#A8AEBA')
            }
            .width(32)
            .height(30)
            .onClick(() => {
              const z: number = this.zoom / 1.6;
              this.zoom = z < 0.5 ? 0.5 : z;
            })

            Column()
              .width(1)
              .height(13)
              .backgroundColor('#16FFFFFF')

            Stack({ alignContent: Alignment.Center }) {
              Text('＋')
                .fontSize(15)
                .fontColor('#A8AEBA')
            }
            .width(32)
            .height(30)
            .onClick(() => {
              const z: number = this.zoom * 1.6;
              this.zoom = z > 20 ? 20 : z;
            })
          }
          .height(30)
          .borderRadius(15)
          .backgroundColor('#0EFFFFFF')
        }
        .width('100%')
        .height(46)
        .padding({ left: 12, right: 12 })
        .alignItems(VerticalAlign.Center)
      }

      /* 时间轴：左侧小瓷砖 + 刻度/胶片轨/播放头 */
      if (!this.full) {
        Column({ space: 4 }) {
          Row() {
            Stack({ alignContent: Alignment.TopEnd }) {
            Stack({ alignContent: Alignment.TopStart }) {
              /* 轨道底槽已移除：轨道区回归页面底色，片段块自己成行 */

              Scroll(this.sc) {
              Row() {
              /* 左留白：把 0 秒顶到屏幕正中，方砖紧贴中轴左侧 */
              Column().width(this.padL())
              /* 两枚方砖：放进滚动内容里，向左滑时间轴时一起滑走，不常占位置 */
              this.tlTiles()
              Column({ space: 0 }) {
                /* 刻度：2 秒一格，短灰刻度 + 8.5pt 数字（系统图库同款） */
                Stack({ alignContent: Alignment.TopStart }) {
                  ForEach(this.rulerTicks(), (ms: number) => {
                    Column({ space: 1 }) {
                      Text(this.tickLabel(ms))
                        .fontSize(8.5)
                        .fontColor('#8E8E94')
                        .width(26)
                        .textAlign(TextAlign.Center)
                        .translate({ x: 0 })
                        .fontFeature("'tnum' 1")
                      Row()
                        .width(1)
                        .height(6)
                        .backgroundColor('#46464C')
                    }
                    .position({ x: this.tickX(ms) - 16 })
                    .width(32)
                    .alignItems(HorizontalAlign.Center)
                  }, (ms: number) => 'r' + ms + '_' + Math.round(this.contentW()))
                }
                .width(this.contentW())
                .height(24)

                /* 覆盖轨：文本 / 贴纸 / 画中画 各自独立 50dp 轨（剪映多轨） */
                ForEach(this.ovKinds(), (k: number) => {
                  Stack({ alignContent: Alignment.TopStart }) {
                    Row()
                      .width('100%')
                      .height(44)
                      .backgroundColor('#15171D')
                      .borderRadius(2)
                    ForEach(this.ovByKind(k), (ov: Overlay) => {
                      Row({ space: 4 }) {
                        Text(ov.kind === 1 ? '文' : (ov.kind === 2 ? '贴' : '画'))
                          .fontSize(8)
                          .fontColor(this.ovIdx(ov) === this.selOv ? this.panelColor() : Skin.dim)
                        Text(ov.content)
                          .fontSize(this.ovFont(ov.content))
                          .fontColor(this.ovIdx(ov) === this.selOv ? this.panelColor() : Skin.sub)
                          .maxLines(1)
                          .layoutWeight(1)
                      }
                      .width(this.ovW(ov))
                      .height(34)
                      .padding({ left: 5, right: 5 })
                      /* 左留 4vp：贴住轨道左缘时圆角/首字会被 Scroll 裁掉 */
                      .position({ x: this.ovX(ov) + 4, y: 8 })
                      .backgroundColor(this.ovIdx(ov) === this.selOv ? Theme.tint('33') : Skin.card2)
                      .borderRadius(4)
                      .border({ width: 1, color: this.ovIdx(ov) === this.selOv ? Theme.tint('66') : Skin.line })
                      .onClick(() => {
                        this.selOv = this.ovIdx(ov);
                        this.seekOut(ov.startMs);
                      })
                    }, (ov: Overlay) => 'ov' + ov.id + '_' + ov.content + '_' + ov.startMs + '_' + ov.endMs)
                  }
                  .width(this.contentW())
                  .height(40)
                  .margin({ top: 4 })
                }, (k: number) => 'tk' + k)

                /* 轨道：胶片条 + 把手 + 播放头（剪映：距轨道顶 40dp） */
                Stack({ alignContent: Alignment.Start }) {
                  /* 轨道槽底板去掉：片段块自己成块，不再上下各露一条灰边 */
                  Row()
                    .width('100%')
                    .height(74)
                    .backgroundColor('#00000000')
                    .borderRadius(4)

                  Stack({ alignContent: Alignment.Start }) {
                    ForEach(this.segs, (s: Seg, i: number) => {
                      Stack({ alignContent: Alignment.Start }) {
                        /* 胶片条：抽帧平铺 */
                        Row() {
                          ForEach(this.filmTiles(s), (pm: image.PixelMap | undefined, k: number) => {
                            if (pm !== undefined) {
                              Image(pm)
                                .layoutWeight(1)
                                .height('100%')
                                .objectFit(ImageFit.Cover)
                                .draggable(false)
                            }
                          }, (pm: image.PixelMap | undefined, k: number) => this.segKey(s) + '_' + k)
                        }
                        .width('100%')
                        .height(52)
                        .backgroundColor(i === this.sel ? '#FFFFFF' : '#262A34')
                        .borderRadius(6)
                        .border({ width: i === this.sel ? 0 : 1, color: '#3A4150' })
                        .padding(i === this.sel ? 2 : 0)
                        .clip(true)


                        /* 时长角标：仅选中片段显示（剪映：白底黑字浮在片段左上方） */

                        /* 触摸层：点击定位 / 拖动换序 */
                        Row()
                          .width('100%')
                          .height(52)
                          .backgroundColor('#01000000')
                          .onClick((e: ClickEvent) => {
                            /* 面板开着时点胶片只定位，不收起面板（剪映行为） */
                            const dockOpen: boolean = this.panel !== 0;
                            this.sel = i;
                            this.selOn = true;
                            if (!dockOpen) {
                              this.pSet(0);
                            }
                            const out: number = this.segOutStart(i) + s.gapBefore + Math.round(e.x / this.scalePx());
                            this.seekOut(out);
                          })
                          /* 横滑一律交给时间轴滚动，胶片上不再挂拖动换序手势，避免抢手势导致卡顿 */
                        /* 左右把手：仅选中片段显示（剪映行为） */
                        if (i === this.sel) {
                          Row()
                            .width(10)
                            .height(44)
                            .backgroundColor('#FFFFFF')
                            .borderRadius({ topLeft: 4, bottomLeft: 4 })
                            .margin({ left: 2, top: 2 })
                            .priorityGesture(PanGesture({ fingers: 1, distance: 4 })
                              .onActionStart(() => {
                                this.panBegin(i, 0, 0);
                              })
                              .onActionUpdate((e: GestureEvent) => {
                                this.panMove(e.offsetX);
                              })
                              .onActionEnd(() => {
                                this.panEnd();
                              }))
                          Row() {
                            Row()
                              .width(10)
                              .height(44)
                              .backgroundColor('#FFFFFF')
                              .borderRadius({ topRight: 4, bottomRight: 4 })
                              .margin({ right: 2, top: 2 })
                              .priorityGesture(PanGesture({ fingers: 1, distance: 4 })
                                .onActionStart(() => {
                                  this.panBegin(i, 1, 0);
                                })
                                .onActionUpdate((e: GestureEvent) => {
                                  this.panMove(e.offsetX);
                                })
                                .onActionEnd(() => {
                                  this.panEnd();
                                }))
                          }
                          .width('100%')
                          .height(48)
                          .justifyContent(FlexAlign.End)
                          .hitTestBehavior(HitTestMode.Transparent)
                        }

                      }
                      .width(this.segW(s))
                      .height(52)
                      .padding({ right: i === this.segs.length - 1 ? 0 : 3 })
                      .position({ x: (this.segOutStart(i) + s.gapBefore) * this.scalePx(), y: 0 })
                      .translate({ x: (this.panActive && this.panEdge === 2 && this.panIndex === i) ? this.panDx : 0 })
                      .opacity(this.panActive && this.panEdge === 2 && this.panIndex === i ? 0.85 : 1)
                      .zIndex(this.panActive && this.panEdge === 2 && this.panIndex === i ? 2 : 0)
                    }, (s: Seg) => '' + s.id + '_' + s.startMs + '_' + s.endMs + '_' + this.thumbVer)
                  }
                  .width('100%')
                  .layoutWeight(1)

                  /* 选中片段的时长角标（剪映形态：白底黑字 21.3s，浮在片段上方左端） */
                  if (this.selOn && this.segs.length > 0 && this.sel >= 0 && this.sel < this.segs.length) {
                    Text(Editor.tc(this.segs[this.sel].dur()))
                      .fontSize(9.5)
                      .fontWeight(FontWeight.Medium)
                      .fontColor('#111111')
                      .fontFeature("'tnum' 1")
                      .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
                      .borderRadius(3)
                      .backgroundColor('#FFFFFF')
                      .position({
                        x: Math.max(0, (this.segOutStart(this.sel) + this.segs[this.sel].gapBefore) * this.scalePx() + 6),
                        y: 4
                      })
                      .zIndex(6)
                  }

                }
                .width(this.contentW())
                .height(52)
                .margin({ top: 6 })
                .onClick((e: ClickEvent) => {
                  /* 空隙处点一下也能定位（落在空隙上就是黑场）；不抢段上的选中态 */
                  this.stopPlay();
                  this.seekOut(Math.round(e.x / this.scalePx()));
                })
                .gesture(PinchGesture({ fingers: 2, distance: 2 })
                  .onActionStart(() => {
                    this.zoom0 = this.zoom;
                  })
                  .onActionUpdate((e: GestureEvent) => {
                    const z: number = this.zoom0 * e.scale;
                    this.zoom = z < 0.5 ? 0.5 : (z > 20 ? 20 : z);
                  })
                  .onActionEnd(() => {
                    this.syncScroll();
                  }))
                .onAreaChange((o: Area, n: Area) => {
                  const gx: number = Number(n.globalPosition.x);
                  if (Math.abs(gx - this.trackLeft) > 0.5) {
                    this.trackLeft = gx;
                  }
                })

            /* 配乐轨：与中轴同一时间坐标（0 秒贴胶片左缘），有音乐画块，空态给入口 */
            if (!this.panelOpen()) {
            Stack({ alignContent: Alignment.TopStart }) {
              Row()
                .width(this.contentW())
                .height(23)
                .borderRadius(6)
                .backgroundColor('#1B1B1F')
              if (this.bgmPath.length > 0) {
                Row({ space: 4 }) {
                  Text('♪')
                    .fontSize(9)
                    .fontColor(Theme.onAccent)
                  Text(this.bgmName)
                    .fontSize(9)
                    .fontColor('#12100C')
                    .maxLines(1)
                    .layoutWeight(1)
                }
                .width(this.contentW())
                .height(23)
                .padding({ left: 8, right: 8 })
                .borderRadius(6)
                .backgroundColor(Theme.accent)
                .onClick(() => {
                  this.pSet(2);
                  this.selOn = false;
                  this.panelRefresh();
                })
              } else {
                Text('添加配乐')
                  .fontSize(10)
                  .fontColor('#C9C9CE')
                  .height(23)
                  .padding({ left: 14 })
                  .onClick(() => {
                    this.pSet(2);
                    this.selOn = false;
                    this.panelRefresh();
                  })
              }
            }
            .width(this.contentW())
            .height(23)
            .position({ x: 0, y: 114 + this.chipH() + this.ovTracksH() })
            }

            /* 文字轨：按图层时间区间画块，块的位置由中轴坐标决定 */
            if (!this.panelOpen()) {
            Stack({ alignContent: Alignment.TopStart }) {
              Row()
                .width(this.contentW())
                .height(23)
                .borderRadius(6)
                .backgroundColor('#1B1B1F')
              ForEach(this.textOvs(), (ov: Overlay) => {
                Row() {
                  Text(ov.content)
                    .fontSize(9)
                    .fontColor(this.ovIdx(ov) === this.selOv ? this.panelColor() : '#C9C9CE')
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .layoutWeight(1)
                }
                .width(this.ovW(ov))
                .height(23)
                .padding({ left: 8, right: 8 })
                .borderRadius(6)
                .backgroundColor(this.ovIdx(ov) === this.selOv ? Theme.tint('33') : '#2A2A2E')
                .border({ width: 1, color: this.ovIdx(ov) === this.selOv ? Theme.tint('66') : '#2A2A32' })
                .position({ x: this.ovX(ov) + 1, y: 0 })
                .onClick(() => {
                  this.selOv = this.ovIdx(ov);
                  this.selOn = false;
                  this.seekOut(ov.startMs);
                  this.pSet(4);
                  this.panelRefresh();
                })
              }, (ov: Overlay) => 'tx' + ov.id + '_' + ov.content + '_' + ov.startMs + '_' + ov.endMs)
              if (this.textOvs().length === 0) {
                Text('添加文字')
                  .fontSize(10)
                  .fontColor('#C9C9CE')
                  .height(23)
                  .padding({ left: 14 })
                  .onClick(() => {
                    this.pSet(4);
                    this.selOn = false;
                    this.panelRefresh();
                  })
              }
            }
            .width(this.contentW())
            .height(23)
            .position({ x: 0, y: 138 + this.chipH() + this.ovTracksH() })
            }

            /* 图层 chip 行（设计稿）：当前时间点有文本/贴纸/画中画时每层一颗；空态给一个添加入口 */
            Scroll() {
                Row({ space: 6 }) {
                  ForEach(this.ovNow(), (i: number) => {
                    Row({ space: 4 }) {
                      this.ic(this.ovChipIco(i), 12, false)
                      Text(this.ovChipTxt(i))
                        .fontSize(9.5)
                        .fontColor(i === this.selOv ? this.panelColor() : Skin.sub)
                        .maxLines(1)
                    }
                    .height(24)
                    .padding({ left: 8, right: 10 })
                    .borderRadius(6)
                    .backgroundColor(i === this.selOv ? Theme.tint('33') : '#1B1B1F')
                    .border({ width: 1, color: i === this.selOv ? Theme.tint('66') : Skin.line })
                    .onClick(() => {
                      this.selOv = i;
                      this.pSet(this.overlays[i].kind === 1 ? 4 : (this.overlays[i].kind === 2 ? 5 : 6));
                      this.panelRefresh();
                    })
                  }, (i: number) => 'ovc' + this.overlays[i].id)
                }
                .constraintSize({ minWidth: '100%' })
                .height(24)
                .alignItems(VerticalAlign.Center)
                .justifyContent(FlexAlign.Start)
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width(this.contentW())
              .height(24)
              .position({ x: 0, y: 84 + this.ovTracksH() })

            /* 音轨：满屏一条，波形从行首起排（0 秒贴左），标签压在上层当轨道名 */
            if (this.hasAudio && this.segs.length > 0 && !this.panelOpen()) {
              Row() {
                Row() {
                  Stack({ alignContent: Alignment.TopStart }) {
                    Canvas(this.waveCtx)
                      .width(this.contentW())
                      .height(15)
                      .position({ x: 0, y: 4 })
                      .onReady(() => {
                        if (this.waveW > 0) {
                          this.drawWave(this.waveW, this.waveH);
                        }
                      })
                      .onAreaChange((o: Area, n: Area) => {
                        const w: number = Number(n.width);
                        const h: number = Number(n.height);
                        if (w > 0 && h > 0 && (Math.abs(w - this.waveW) > 1 || Math.abs(h - this.waveH) > 1)) {
                          this.waveW = w;
                          this.waveH = h;
                          this.drawWave(w, h);
                        }
                      })

                    Row({ space: 6 }) {
                      this.ic(this.muted ? 'mute' : 'speaker', 14, false)
                      Text(this.muted ? '原声 · 已关' : '原声')
                        .fontSize(9.5)
                        .fontColor(this.muted ? '#66FFFFFF' : Skin.sub)
                    }
                    .height(23)
                    .padding({ left: 14, right: 10 })
                    .backgroundColor('#1B1B1F')
                  }
                  .layoutWeight(1)
                  .height(23)
                  .clip(true)
                }
                .width('100%')
                .height(23)
                .backgroundColor('#1B1B1F')
                .borderRadius(6)
              }
              .width(this.contentW())
              .borderRadius(6)
              .clip(true)
              .position({ x: 0, y: 90 + this.chipH() + this.ovTracksH() })
              .onClick(() => {
                this.pSet(2);
                this.panelRefresh();
              })
            }

              }
              .width(this.contentW() + this.trackW / 2)
              .height('100%')
              .padding({ top: 14, right: this.trackW / 2 })
              .justifyContent(FlexAlign.Start)
              }
              .height('100%')
              .alignItems(VerticalAlign.Top)
            }
            .align(Alignment.TopStart)
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .enableScrollInteraction(true)
            .width('100%')
            .height('100%')
            /* 横滑跟手：滚动量先存缓存，按 60ms 节流更新播放头/预览，不逐帧写状态 */
            .onDidScroll((x: number, y: number) => {
              /* 程序滚动（播放跟随 / seek 回写）不当作手势：偏移仍贴着播放目标就忽略 */
              if (Date.now() < this.progScrollUntil) {
                const off0: number = this.sc.currentOffset().xOffset;
                const tgt0: number = Math.max(0,
                  this.playX() + this.tileW() + this.padL() - this.trackW / 2);
                if (Math.abs(off0 - tgt0) < 4) {
                  return;
                }
              }
              /* 播放中手动滑时间轴：先停播，再按手势跟手 */
              if (this.playing) {
                this.stopPlay();
              }
              if (this.scrubTimer < 0) {
                this.scrubTimer = setTimeout(() => {
                  this.scrubTick();
                }, 60);
              }
            })
            .onScrollStop(() => {
              if (Date.now() < this.progScrollUntil) {
                return;
              }
              this.onTlSettle();
            })

            /* 中轴播放头：只留竖线，去掉顶部 T 形横条 */
            Row()
              .width(36)
              .height(44)
              .backgroundColor('#00000000')
              .position({ x: Math.max(0, Math.min(this.phC() - 18, this.trackW - 36)), y: 24 + this.ovTracksH() })
              .gesture(PanGesture({ fingers: 1, distance: 1 })
                .onActionStart(() => {
                  this.stopPlay();
                  this.tlPan0 = this.sc.currentOffset().xOffset;
                })
                .onActionUpdate((e: GestureEvent) => {
                  const nx: number = this.tlPan0 - e.offsetX;
                  this.sc.scrollTo({ xOffset: nx < 0 ? 0 : nx, yOffset: 0 });
                  this.tlOff = nx < 0 ? 0 : nx;
                })
                .onActionEnd(() => {
                  this.onTlSettle();
                }))
            }
            .width('100%')
            .height('100%')
            .onAreaChange((o: Area, n: Area) => {
              const w: number = Number(n.width);
              if (w > 0 && Math.abs(w - this.trackW) > 0.5) {
                this.trackW = w;
              }
            })

            /* 轨道末尾「＋」：钉在轨道区右缘（剪映 AddTrack 位），不随内容裁切 */
            Column() {
              Column({ space: 6 }) {
                Stack({ alignContent: Alignment.Center }) {
                  Row()
                    .width(32)
                    .height(32)
                    .backgroundColor('#F2FFFFFF')
                    .borderRadius(8)
                  Column()
                    .width(13)
                    .height(2)
                    .borderRadius(1)
                    .backgroundColor('#141418')
                  Column()
                    .width(2)
                    .height(13)
                    .borderRadius(1)
                    .backgroundColor('#141418')
                }
                .width(32)
                .height(32)
                .onClick(() => {
                  this.openLib();
                })

              }
            }
            .height('100%')
            .justifyContent(FlexAlign.Start)
            .padding({ top: 51 + this.ovTracksH(), right: 4 })

            /* 中轴白线：最后绘制，贯穿胶片与下方三行（系统图库同款） */
            Column()
              .width(2)
              .height((this.panelOpen() ? 84 : 138) + this.chipH() + this.ovTracksH())
              .backgroundColor('#FFFFFF')
              .shadow({ radius: 3, color: '#66000000', offsetX: 0, offsetY: 0 })
              .position({ x: this.phC() - 1, y: 37 + this.ovTracksH() })
              .zIndex(9)
              .hitTestBehavior(HitTestMode.Transparent)
            }
            .layoutWeight(1)
            .height((this.panelOpen() ? 96 : 196) + this.ovTracksH())
            .backgroundColor(Skin.track)
          }
          .width('100%')
          .padding({ left: 6, right: 6 })
        }

          if (!this.panelOpen() && this.showDetail) {
            Column({ space: 5 }) {
              Scroll() {
                Column({ space: 5 }) {
                  ForEach(this.segs, (s: Seg, i: number) => {
                    Row({ space: 8 }) {
                      Text('#' + (i + 1))
                        .fontSize(11)
                        .fontColor(i === this.sel ? this.panelColor() : Skin.dim)
                        .width(30)
                      Text(Editor.tc(s.startMs) + ' – ' + Editor.tc(s.endMs))
                        .fontSize(11)
                        .fontColor(i === this.sel ? Skin.text : Skin.sub)
                        .layoutWeight(1)
                      Text(Editor.tc(s.dur()))
                        .fontSize(10)
                        .fontColor(Skin.dim)
                      Text('‹')
                        .fontSize(13)
                        .fontColor(i > 0 ? Skin.sub : '#3A3A3F')
                        .width(20)
                        .height(20)
                        .textAlign(TextAlign.Center)
                        .onClick(() => {
                          this.moveSegBy(i, -1);
                        })
                      Text('›')
                        .fontSize(13)
                        .fontColor(i < this.segs.length - 1 ? Skin.sub : '#3A3A3F')
                        .width(20)
                        .height(20)
                        .textAlign(TextAlign.Center)
                        .onClick(() => {
                          this.moveSegBy(i, 1);
                        })
                    }
                    .width('100%')
                    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                    .backgroundColor(i === this.sel ? Skin.card2 : Skin.panel)
                    .borderRadius(8)
                    .border({ width: 1, color: i === this.sel ? Theme.tint('66') : Skin.line })
                    .onClick(() => {
                      this.sel = i;
                      this.seekOut(this.segOutStart(i));
                    })
                  }, (s: Seg) => '' + s.id + '_' + s.startMs + '_' + s.endMs)
                }
                .width('100%')
              }
              .scrollable(ScrollDirection.Vertical)
              .scrollBar(BarState.Off)
              .constraintSize({ maxHeight: 120 })
              .width('100%')
            }
            .width('100%')
          }
      }

      /* 进度与结果 */
      if (!this.full && (this.busy || this.msg.length > 0)) {
        Column({ space: 4 }) {
          if (this.busy) {
            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(3)
                .backgroundColor(Skin.card2)
                .borderRadius(2)
              Row()
                .width(this.prog + '%')
                .height(3)
                .backgroundColor(this.panelColor())
                .borderRadius(2)
            }
            .width('100%')
            .height(3)
          }
          Row({ space: 8 }) {
            Text(this.msg)
              .fontSize(11)
              .fontColor(Skin.sub)
              .layoutWeight(1)
          }
          .width('100%')
        }
        .width('100%')
        .padding({ left: 0, right: 0, bottom: 4 })
      }

      /* 余量集中在时间轴与底部之间：面板与工具条都贴底 */
      if (!this.full) {
        Blank()
      }

      /* ===== 底部三段式（系统图库形态）：面板体 → 二级条 → 页脚（整块贴底） ===== */
      if (!this.full && this.panelOpen() && this.panel !== 9 && this.panel !== 8) {
        Column({ space: 0 }) {
          if (this.panel === 1 && this.speedOpen) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(SPEEDS, (s: number) => {
                  Text(fmtSpeed(s))
                    .fontSize(12)
                    .fontColor(this.speedPct === s ? '#0E0E11' : '#E8E8EC')
                    .height(32)
                    .padding({ left: 14, right: 14 })
                    .borderRadius(16)
                    .backgroundColor(this.speedPct === s ? '#FFFFFF' : '#2A2A2E')
                    .textAlign(TextAlign.Center)
                    .onClick(() => {
                      if (this.speedPct !== s) {
                        this.snapshot();
                        this.speedPct = s;
                      }
                    })
                }, (s: number) => 'spd' + s)
              }
              .height(40)
              .alignItems(VerticalAlign.Center)
              .padding({ left: 14, right: 14 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
            .height(40)

            Row({ space: 10 }) {
              Text('变速')
                .fontSize(11)
                .fontColor(Skin.sub)
                .width(28)
              Slider({ value: this.speedPct, min: 50, max: 200, step: 5 })
                .layoutWeight(1)
                .selectedColor(this.panelColor())
                .trackColor('#2A2A2A')
                .onChange((v: number, mode: SliderChangeMode) => {
                  if (mode === SliderChangeMode.Begin) {
                    this.snapshot();
                  }
                  this.speedPct = Math.round(v);
                })
              Text(fmtSpeed(this.speedPct))
                .fontSize(11)
                .fontColor(Skin.text)
                .width(this.speedPct === 100 ? 44 : 34)
                .textAlign(TextAlign.End)
              if (this.speedPct !== 100) {
                Text('→ ' + Editor.tcShort(this.totalMs() * 100 / this.speedPct))
                  .fontSize(10)
                  .fontColor(Skin.sub)
                  .width(52)
              }
            }
            .width('100%')
            .height(42)
            .padding({ left: 14, right: 14 })
          } else if (this.panel === 2) {
            Column({ space: 6 }) {
              Row({ space: 8 }) {
                Text('原声音量').fontSize(11).fontColor(Skin.sub).width(58)
                Slider({ value: this.volPct, min: 0, max: 200, step: 5 })
                  .layoutWeight(1)
                  .selectedColor(this.panelColor())
                  .trackColor('#2A2A2A')
                  .onChange((v: number) => {
                    this.volPct = Math.round(v);
                  })
                Text(this.volPct + '%').fontSize(11).fontColor(Skin.text).width(40).textAlign(TextAlign.End)
              }
              .width('100%')
              .height(40)

              Row({ space: 8 }) {
                Text('背景音乐').fontSize(11).fontColor(Skin.sub).width(58)
                if (this.bgmPath.length > 0) {
                  Text(this.bgmName)
                    .fontSize(11)
                    .fontColor(this.panelColor())
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .constraintSize({ maxWidth: 96 })
                  Slider({ value: this.bgmVolPct, min: 0, max: 200, step: 5 })
                    .layoutWeight(1)
                    .selectedColor(this.panelColor())
                    .trackColor('#2A2A2A')
                    .onChange((v: number) => {
                      this.bgmVolPct = Math.round(v);
                    })
                  Text(this.bgmVolPct + '%').fontSize(11).fontColor(Skin.text).width(40).textAlign(TextAlign.End)
                  Text('✕')
                    .fontSize(13)
                    .fontColor(Skin.sub)
                    .width(24)
                    .height(28)
                    .textAlign(TextAlign.Center)
                    .onClick(() => {
                      this.bgmPath = '';
                      this.bgmName = '';
                    })
                } else {
                  Text('＋ 添加音乐')
                    .fontSize(11)
                    .fontColor(Skin.text)
                    .height(30)
                    .padding({ left: 12, right: 12 })
                    .textAlign(TextAlign.Center)
                    .borderRadius(15)
                    .backgroundColor('#2A2A2E')
                    .onClick(() => {
                      this.pickBgm();
                    })
                  Text('mp3/m4a · 导出时混入')
                    .fontSize(9)
                    .fontColor(Skin.dim)
                    .layoutWeight(1)
                    .maxLines(1)
                }
              }
              .width('100%')
              .height(40)
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 6 })
          } else if (this.panel === 3) {
            Row() {
              Text('在播放头位置取当前帧作为封面')
                .fontSize(11)
                .fontColor(Skin.sub)
            }
            .width('100%')
            .height(34)
            .padding({ left: 14 })
          } else if (this.panel === 4 && this.txtOpen) {
            Row({ space: 8 }) {
              TextInput({ placeholder: '输入字幕文字…', text: this.selText() })
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(Skin.text)
                .backgroundColor('#2A2A2E')
                .borderRadius(8)
                .enterKeyType(EnterKeyType.Done)
                .onSubmit(() => {
                  this.addText();
                  this.txtOpen = false;
                })
                .onChange((v: string) => {
                  if (this.selOv >= 0 && this.selOv < this.overlays.length &&
                    this.overlays[this.selOv].kind === 1) {
                    this.patchOv(this.selOv, (o: Overlay) => {
                      o.content = v;
                    });
                  } else {
                    this.txtDraft = v;
                  }
                })
              Text('加上')
                .fontSize(12)
                .fontColor('#12100C')
                .height(40)
                .padding({ left: 14, right: 14 })
                .borderRadius(20)
                .backgroundColor(this.panelColor())
                .onClick(() => {
                  this.addText();
                  this.txtOpen = false;
                })
            }
            .width('100%')
            .height(56)
            .padding({ left: 14, right: 14 })
          }
          /* 二级工具条已改为根层悬浮胶囊（见 build 末尾），这里不再占位 */
        }
        .width('100%')
        .height(this.panelNeedH() + 6)
        .flexShrink(0)
        .backgroundColor(Skin.bg)
        .transition(TransitionEffect.OPACITY.animation({ duration: 170, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 46 }).animation({ duration: 260, curve: curves.springCurve(0, 1, 220, 26) })))
      }

      /* 素材库：横滑缩略条，点一下把该片换成本次编辑的源 */
      if (!this.full && this.panel === 8) {
        Column({ space: 0 }) {
          Scroll() {
            Row({ space: 8 }) {
              ForEach(this.libFiles, (n: string) => {
                Column({ space: 4 }) {
                  Stack({ alignContent: Alignment.Center }) {
                    if (this.libThumbs.has(n)) {
                      Image(this.libThumbs.get(n))
                        .width(56)
                        .height(36)
                        .objectFit(ImageFit.Cover)
                        .borderRadius(5)
                    } else {
                      Row()
                        .width(56)
                        .height(36)
                        .borderRadius(5)
                        .backgroundColor('#2A2A2E')
                    }
                  }
                  .width(56)
                  .height(36)
                  Text(n)
                    .fontSize(9)
                    .fontColor(n === this.srcName ? this.panelColor() : Skin.sub)
                    .width(56)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .textAlign(TextAlign.Center)
                }
                .width(56)
                .onClick(() => {
                  if (n === this.srcName) {
                    return;
                  }
                  this.load(AppStore.outputDir() + '/' + n, n);
                  this.pSet(0);
                  this.panelRefresh();
                })
              }, (n: string) => 'lib_' + n)
            }
            .padding({ left: 14, right: 14, top: 6 })
            .alignItems(VerticalAlign.Top)
          }
          .scrollable(ScrollDirection.Horizontal)
          .scrollBar(BarState.Off)
          .width('100%')
          .height(74)

          /* 二级工具条已改为根层悬浮胶囊（见 build 末尾），这里不再占位 */
        }
        .width('100%')
        .height(this.panelNeedH() + 8)
        .flexShrink(0)
        /* 底部让出悬浮二级胶囊的高度，面板内容不再被胶囊压住 */
        .padding({ bottom: 88 })
        .backgroundColor(Skin.bg)
        .transition(TransitionEffect.OPACITY.animation({ duration: 170, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 46 }).animation({ duration: 260, curve: curves.springCurve(0, 1, 220, 26) })))
      }

    }
    .width('100%')
    .height('100%')
    .backgroundColor(Skin.bg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

    /* 悬空底栏：脱离内容流，浮在时间轴/面板之上，左右留边、底部留白 */
    if (!this.full && this.panel === 0) {
      if (this.selOn && this.segs.length > 0) {
        Row() {
          this.segBar()
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 20 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 40 }).animation({ duration: 240, curve: curves.springCurve(0, 1, 220, 26) })))
      } else {
        Row() {
          this.capsuleBar()
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 20 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 40 }).animation({ duration: 240, curve: curves.springCurve(0, 1, 220, 26) })))
      }
    } else if (!this.full && this.panel !== 0 && this.panel !== 9 && this.panelOpen()) {
      /* 二级工具条：与一级胶囊同一套悬空样式与位置 */
      Stack({ alignContent: Alignment.End }) {
        this.subBar()
        /* 右缘渐隐：提示还有内容可横滑，末项不再被圆角硬切半个字 */
        if (this.subScrollable()) {
          Row()
            .width(54)
            .height(56)
            .linearGradient({
              angle: 90,
              colors: [['#001E1E22', 0.0], ['#991E1E22', 0.38], ['#F21E1E22', 0.78], ['#FF1B1C20', 1.0]]
            })
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('92%')
      .height(56)
      .clip(true)
      .borderRadius(28)
      .backgroundColor('#C41E1E22')
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.DARK })
      .border({ width: 1, color: '#1FFFFFFF' })
      .shadow({ radius: 22, color: '#73000000', offsetX: 0, offsetY: 10 })
      .margin({ bottom: 20 })
      .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
        .combine(TransitionEffect.translate({ y: 40 }).animation({ duration: 240, curve: curves.springCurve(0, 1, 220, 26) })))
    }

    /* 导出设置：点 1080p 从底部升起半屏面板（仿剪映） */
    if (!this.full && this.panel === 9) {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#73000000')
        .onClick(() => {
          this.pSet(0);
        })
        .transition(TransitionEffect.OPACITY.animation({ duration: 180, curve: Curve.FastOutSlowIn }))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      this.qualityPop()
    }

    /* 添加视频：先选来源（图库 / 文件） */
    if (this.pickMenu) {
      Column({ space: 10 }) {
        Column({ space: 0 }) {
          Text('添加视频')
            .fontSize(13)
            .fontColor(Skin.sub)
            .width('100%')
            .height(46)
            .textAlign(TextAlign.Center)
          Row()
            .width('100%')
            .height(0.5)
            .backgroundColor('#1FFFFFFF')
          Row({ space: 10 }) {
            Row({ space: 8 }) {
              Text('🖼')
                .fontSize(17)
              Text('从图库选择')
                .fontSize(15)
                .fontColor('#FFFFFF')
            }
            .layoutWeight(1)
            .height(56)
            .justifyContent(FlexAlign.Center)
            .borderRadius(14)
            .backgroundColor('#2A2A2E')
            .onClick(() => {
              this.pickMenu = false;
              this.pickClip(0);
            })
            Row({ space: 8 }) {
              Text('📁')
                .fontSize(17)
              Text('从文件选择')
                .fontSize(15)
                .fontColor('#FFFFFF')
            }
            .layoutWeight(1)
            .height(56)
            .justifyContent(FlexAlign.Center)
            .borderRadius(14)
            .backgroundColor('#2A2A2E')
            .onClick(() => {
              this.pickMenu = false;
              this.pickClip(1);
            })
          }
          .width('100%')
          .padding({ left: 12, right: 12, bottom: 12 })
        }
        .width('92%')
        .backgroundColor('#1E1E22')
        .borderRadius(18)
        .clip(true)

        Text('取消')
          .fontSize(15)
          .fontColor(Skin.sub)
          .width('92%')
          .height(52)
          .textAlign(TextAlign.Center)
          .borderRadius(18)
          .backgroundColor('#1E1E22')
          .onClick(() => {
            this.pickMenu = false;
          })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.End)
      .padding({ bottom: 24 })
      .backgroundColor('#80000000')
      .zIndex(20)
      .onClick(() => {
        this.pickMenu = false;
      })
      .transition(TransitionEffect.OPACITY.animation({ duration: 150, curve: Curve.FastOutSlowIn }))
    }
    }
  }

  /** 导出设置：展开的档位行（-1 全收起 / 0 分辨率 / 1 帧率 / 2 码率） */
  @State expRow: number = -1;

  /** 码率档位文案 */
  brLabel(): string {
    if (this.brLvl === 0) {
      return '较低';
    }
    if (this.brLvl === 2) {
      return '较高';
    }
    return '推荐';
  }

  /** 恢复导出默认值 */
  resetOut(): void {
    this.quality = 2;
    this.outFps = 0;
    this.brLvl = 1;
    this.origDirect = false;
    this.expRow = -1;
  }

  /** 档位格：分辨率 5 档 */
  @Builder
  qCell(i: number) {
    Text(this.resLabels[i])
      .fontSize(13)
      .fontWeight(i === this.quality ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(i === this.quality ? '#111114' : '#DCDCE2')
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(i === this.quality ? '#F4F4F6' : '#26262B')
      .onClick(() => {
        this.quality = i;
      })
  }

  /** 档位格：帧率 6 档（0 = 跟随源） */
  @Builder
  fCell(v: number) {
    Text(this.fpsLabel(v))
      .opacity(this.origDirect ? 0.4 : 1)
      .fontSize(13)
      .fontWeight(this.outFps === v ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.outFps === v ? '#111114' : '#DCDCE2')
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(this.outFps === v ? '#F4F4F6' : '#26262B')
      .onClick(() => {
        if (!this.origDirect) {
          this.outFps = v;
        }
      })
  }

  /** 档位格：码率 3 档 */
  @Builder
  bCell(l: number) {
    Text(l === 0 ? '较低' : (l === 2 ? '较高' : '推荐'))
      .opacity(this.origDirect ? 0.4 : 1)
      .fontSize(13)
      .fontWeight(this.brLvl === l ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.brLvl === l ? '#111114' : '#DCDCE2')
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(this.brLvl === l ? '#F4F4F6' : '#26262B')
      .onClick(() => {
        if (!this.origDirect) {
          this.brLvl = l;
        }
      })
  }

  /** 面板标题行：左标题居中 + 右侧重置 */
  @Builder
  sheetHead() {
    Stack({ alignContent: Alignment.Center }) {
      Text('导出设置')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor('#F2F2F6')
      Row() {
        Blank()
        Text('重置')
          .fontSize(13)
          .fontColor('#8A8A94')
          .onClick(() => {
            this.resetOut();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
    }
    .width('100%')
    .height(46)
  }

  /** 当前行的值文案（在 builder 内部取，保证状态变化后能刷新） */
  rowVal(idx: number): string {
    if (idx === 0) {
      return this.qualityLabel();
    }
    if (idx === 1) {
      return this.outFpsVal() + ' fps';
    }
    if (idx === 2) {
      return this.brLabel();
    }
    if (idx === 4) {
      if (this.cropAr === 0.5625) {
        return '9:16';
      }
      if (this.cropAr === 1) {
        return '1:1';
      }
      if (this.cropAr > 1.7) {
        return '16:9';
      }
      return '原画幅';
    }
    return 'MP4';
  }

  /** 设置行：左标签 + 右当前值 + 箭头，点行内展开档位 */
  @Builder
  optRow(k: string, idx: number, can: boolean) {
    Row() {
      Text(k).fontSize(15).fontColor('#EDEDF2')
      Blank()
      Text(this.rowVal(idx))
        .fontSize(15)
        .fontColor(can && this.expRow === idx ? this.panelColor() : '#A8A8B2')
      if (can) {
        Text(this.expRow === idx ? '\u2303' : '\u203A')
          .fontSize(15)
          .fontColor(this.expRow === idx ? this.panelColor() : '#6C6C78')
          .margin({ left: 8 })
      }
    }
    .width('100%')
    .height(54)
    .padding({ left: 20, right: 20 })
    .onClick(() => {
      if (!can) {
        return;
      }
      this.expRow = this.expRow === idx ? -1 : idx;
    })
  }

  /** 细分隔线（左右各留 20） */
  @Builder
  hair() {
    Row() {
      Row()
        .width('100%')
        .height(0.5)
        .backgroundColor('#12FFFFFF')
    }
    .width('100%')
    .padding({ left: 20, right: 20 })
  }

  /** 分辨率档位条（行内展开） */
  @Builder
  resStrip() {
    Row() {
      Column() {
        Row() {
          Text('输出尺寸').fontSize(11).fontColor('#68687A')
          Blank()
          Text(this.resText()).fontSize(11).fontColor('#8A8A94')
        }
        .width('100%')
        .height(18)

        Row({ space: 6 }) {
          ForEach([0, 1, 2, 3, 4], (i: number) => {
            this.qCell(i)
          }, (i: number) => 'qs_' + i)
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 10, bottom: 12 })
      .borderRadius(14)
      .backgroundColor('#222226')
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  /** 画幅示意：在正方形取景框内按比例等比缩放（0 = 跟随源） */
  arFitW(v: number): number {
    const ar: number = v > 0 ? v : (this.effAr() > 0 ? this.effAr() : 16 / 9);
    return Math.max(6, Math.round(Math.min(50, 50 * ar)));
  }

  arFitH(v: number): number {
    const ar: number = v > 0 ? v : (this.effAr() > 0 ? this.effAr() : 16 / 9);
    return Math.max(6, Math.round(this.arFitW(v) / ar));
  }

  /** 该画幅下的成片像素尺寸（如 1080×1920） */
  arSizeText(v: number): string {
    if (v <= 0) {
      return '跟随源';
    }
    const long: number = this.resLong[Math.max(0, Math.min(4, this.quality))];
    const srcAr: number = this.srcW > 0 && this.srcH > 0 ? this.srcW / this.srcH : 16 / 9;
    const ar: number = v > 0 ? v : srcAr;
    if (ar >= 1) {
      return long + '×' + Math.max(2, Math.round(long / ar / 2) * 2);
    }
    return Math.max(2, Math.round(long * ar / 2) * 2) + '×' + long;
  }

  /** 画幅选择：四张可视化画框卡（比例示意 + 成片尺寸） */
  @Builder
  arStrip() {
    Row() {
      Column() {
        Row() {
          Text('画幅').fontSize(11).fontColor('#68687A')
          Blank()
          Text('从画面中心裁切，框外不留').fontSize(11).fontColor('#8A8A94')
        }
        .width('100%')
        .height(18)

        Row({ space: 8 }) {
          this.arCard(0, '原画')
          this.arCard(0.5625, '9:16')
          this.arCard(1, '1:1')
          this.arCard(1.7778, '16:9')
        }
        .width('100%')
        .margin({ top: 10 })

        Row() {
          Text('当前成片 ' + this.arSizeText(this.cropAr))
            .fontSize(10.5)
            .fontColor('#8A8A94')
          Blank()
          if (this.cropAr > 0) {
            Text('还原原画幅')
              .fontSize(10.5)
              .fontColor(this.panelColor())
              .onClick(() => {
                this.cropAr = 0;
              })
          }
        }
        .width('100%')
        .margin({ top: 10 })
      }
      .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 10, bottom: 12 })
      .borderRadius(14)
      .backgroundColor('#222226')
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  @Builder
  arCard(v: number, label: string) {
    Stack({ alignContent: Alignment.TopEnd }) {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        Column()
          .width(56)
          .height(56)
          .borderRadius(5)
          .backgroundColor('#171A20')
          .border({ width: 1, color: '#2A2E37' })
        Column()
          .width(this.arFitW(v))
          .height(this.arFitH(v))
          .borderRadius(2)
          .backgroundColor(this.cropAr === v ? Theme.tint('6B') : '#33363F')
          .border({
            width: this.cropAr === v ? 1.5 : 1,
            color: this.cropAr === v ? this.panelColor() : '#4B5058'
          })
      }
      .width(56)
      .height(56)
      .margin({ top: 6 })

      Text(label)
        .fontSize(12)
        .fontWeight(this.cropAr === v ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.cropAr === v ? this.panelColor() : '#DCDCE2')
        .margin({ top: 9 })

      Text(this.arSizeText(v))
        .fontSize(9.5)
        .fontColor(this.cropAr === v ? this.panelColor() : '#6E6E78')
        .margin({ top: 3 })
        .maxLines(1)
    }
    .width('100%')
    .height(126)
    .justifyContent(FlexAlign.Center)
    .borderRadius(12)
    .backgroundColor(this.cropAr === v ? Theme.tint('17') : '#1D1D22')
    .border({
      width: 1,
      color: this.cropAr === v ? this.panelColor() : '#2A2A31'
    })
      if (this.cropAr === v) {
        Stack({ alignContent: Alignment.Center }) {
          Circle().width(15).height(15).fill(this.panelColor())
          Text('✓')
            .fontSize(9)
            .fontWeight(FontWeight.Bold)
            .fontColor('#111114')
        }
        .width(15)
        .height(15)
        .margin({ top: 5, right: 5 })
      }
    }
    .layoutWeight(1)
    .height(126)
    .onClick(() => {
      this.cropAr = v;
    })
  }

  /** 帧率档位条（行内展开） */
  @Builder
  fpsStrip() {
    Row() {
      Column() {
        Row() {
          Text(this.hasOv() ? '按所选帧率合成' : '仅合成导出生效').fontSize(11).fontColor('#68687A')
          Blank()
          Text('跟随源 ' + (this.fps > 0 ? Math.round(this.fps) : 30) + ' fps')
            .fontSize(11)
            .fontColor('#8A8A94')
        }
        .width('100%')
        .height(18)

        Row({ space: 6 }) {
          ForEach(this.fpsSel, (v: number) => {
            this.fCell(v)
          }, (v: number) => 'fs_' + v)
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 10, bottom: 12 })
      .borderRadius(14)
      .backgroundColor('#222226')
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  /** 码率档位条（行内展开） */
  @Builder
  brStrip() {
    Row() {
      Column() {
        Row() {
          Text('推荐 ' + this.recMbps() + ' Mbps').fontSize(11).fontColor('#68687A')
          Blank()
          Text('当前 ' + (this.outBitrate() / 1000000).toFixed(1) + ' Mbps')
            .fontSize(11)
            .fontColor('#8A8A94')
        }
        .width('100%')
        .height(18)

        Row({ space: 6 }) {
          ForEach([0, 1, 2], (l: number) => {
            this.bCell(l)
          }, (l: number) => 'bs_' + l)
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .layoutWeight(1)
      .padding({ left: 12, right: 12, top: 10, bottom: 12 })
      .borderRadius(14)
      .backgroundColor('#222226')
    }
    .width('100%')
    .padding({ left: 20, right: 20, bottom: 10 })
  }

  /** 导出设置：底部半屏面板（仿剪映：行式列表 + 行内档位） */
  @Builder
  qualityPop() {
    Column() {
      Row()
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor('#3C3C42')
        .margin({ top: 8 })

      this.sheetHead()

      Row() {
        Text('视频').fontSize(12).fontColor('#7C7C86')
        Blank()
      }
      .width('100%')
      .height(26)
      .padding({ left: 20 })

      this.optRow('分辨率', 0, true)
      if (this.expRow === 0) {
        this.resStrip()
      }
      this.hair()
      this.optRow('帧率', 1, true)
      if (this.expRow === 1) {
        this.fpsStrip()
      }
      this.hair()
      this.optRow('码率', 2, true)
      if (this.expRow === 2) {
        this.brStrip()
      }
      this.hair()
      this.optRow('格式', 3, false)
      this.hair()
      this.optRow('画幅', 4, true)
      if (this.expRow === 4) {
        this.arStrip()
      }
      this.hair()

      Row() {
        Text('原画直出').fontSize(15).fontColor('#EDEDF2')
        Blank()
        Toggle({ type: ToggleType.Switch, isOn: this.origDirect })
          .selectedColor(this.panelColor())
          .onChange((on: boolean) => {
            this.origDirect = on;
            if (on) {
              this.expRow = -1;
            }
          })
      }
      .width('100%')
      .height(54)
      .padding({ left: 20, right: 20 })

      Row() {
        Text(this.outSizeLabel() + ' · '
          + this.outFpsVal() + ' fps · 约 ' + (this.outBitrate() / 1000000).toFixed(1) + ' Mbps')
          .fontSize(11)
          .fontColor('#6E6E78')
          .maxLines(1)
        Blank()
        Text('预计 ' + this.estSize() + ' MB')
          .fontSize(11)
          .fontColor('#8A8A94')
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
      .margin({ top: 8 })

      Row() {
        Text(this.busy ? '导出中' : '导出')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .textAlign(TextAlign.Center)
          .width('100%')
          .height(52)
          .borderRadius(26)
          .backgroundColor(this.busy ? '#4A4A4A' : this.panelColor())
          .onClick(() => {
            if (this.busy) {
              return;
            }
            this.pSet(0);
            this.doExport();
          })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
      .margin({ top: 12 })

    }
    .width('100%')
    .padding({ bottom: 30 })
    .borderRadius({ topLeft: 26, topRight: 26 })
    .backgroundColor('#F21C1C22')
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.DARK })
    .border({ width: { top: 1 }, color: '#1FFFFFFF' })
    .shadow({ radius: 30, color: '#99000000', offsetX: 0, offsetY: -12 })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
      .combine(TransitionEffect.translate({ y: 320 }).animation({ duration: 280, curve: curves.springCurve(0, 1, 220, 26) })))
    .onClick(() => {
      /* 吞掉面板内的空白点击，避免落到下方遮罩把面板关掉 */
      this.expRow = Math.min(2, Math.max(-1, this.expRow));
    })
  }

  /** 图标资源：可着色 SVG，编辑器固定深色工作台，颜色由 fillColor 决定 */
  icRes(n: string): Resource {
    if (n === 'clip') { return $r('app.media.ei_clip'); }
    if (n === 'audio') { return $r('app.media.ei_audio'); }
    if (n === 'text') { return $r('app.media.ei_text'); }
    if (n === 'sticker') { return $r('app.media.ei_sticker'); }
    if (n === 'pip') { return $r('app.media.ei_pip'); }
    if (n === 'fx') { return $r('app.media.ei_fx'); }
    if (n === 'close') { return $r('app.media.ei_close'); }
    if (n === 'search') { return $r('app.media.ei_search'); }
    if (n === 'play') { return $r('app.media.ei_play'); }
    if (n === 'pause') { return $r('app.media.ei_pause'); }
    if (n === 'undo') { return $r('app.media.ei_undo'); }
    if (n === 'redo') { return $r('app.media.ei_redo'); }
    if (n === 'split') { return $r('app.media.ei_split'); }
    if (n === 'trash') { return $r('app.media.ei_trash'); }
    if (n === 'copy') { return $r('app.media.ei_copy'); }
    if (n === 'plus') { return $r('app.media.ei_plus'); }
    if (n === 'cover') { return $r('app.media.ei_cover'); }
    if (n === 'speaker') { return $r('app.media.ei_speaker'); }
    if (n === 'mute') { return $r('app.media.ei_mute'); }
    if (n === 'mirror') { return $r('app.media.ei_mirror'); }
    if (n === 'center') { return $r('app.media.ei_center'); }
    if (n === 'color') { return $r('app.media.ei_color'); }
    if (n === 'stroke') { return $r('app.media.ei_stroke'); }
    if (n === 'chevron') { return $r('app.media.ei_chevron'); }
    if (n === 'check') { return $r('app.media.ei_check'); }
    if (n === 'wave') { return $r('app.media.ei_wave'); }
    if (n === 'mic') { return $r('app.media.ei_mic'); }
    if (n === 'download') { return $r('app.media.ei_download'); }
    if (n === 'toleft') { return $r('app.media.ei_toleft'); }
    if (n === 'toright') { return $r('app.media.ei_toright'); }
    return $r('app.media.ei_dot');
  }

  /** 图标：on=true 用主题强调色，否则纯白（深色工作台上的常态色） */
  @Builder
  ic(n: string, s: number, on: boolean) {
    Image(this.icRes(n))
      .width(s)
      .height(s)
      .objectFit(ImageFit.Contain)
      .fillColor(on ? Theme.accent : '#FFFFFF')
  }

  /** 指定颜色的图标：用于按功能区分工具坞配色 */
  @Builder
  icColor(n: string, s: number, color: string) {
    Image(this.icRes(n))
      .width(s)
      .height(s)
      .objectFit(ImageFit.Contain)
      .fillColor(color)
  }

  /** 图标 + 文字网格单元（剪映剪辑面板形态） */
  @Builder
  panelIcoCell(k: number, label: string, sign: string, action: () => void) {
    Column({ space: 2 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.miniIco(k)
        if (sign.length > 0) {
          Text(sign)
            .fontSize(8)
            .fontColor(Skin.sub)
            .position({ x: 14, y: 12 })
        }
      }
      .width(24)
      .height(24)
      Text(label)
        .fontSize(9)
        .fontColor(this.panelCellOn(label) ? Skin.text : Skin.sub)
        .maxLines(1)
    }
    .width('100%')
    .height(46)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(Skin.card)
    .borderRadius(8)
    .onClick(action)
    .layoutWeight(1)
  }

  panelCellOn(label: string): boolean {
    return true;
  }

  /** 22×22 矢量小图标（剪映剪辑面板语义） */
  @Builder
  miniIco(k: number) {
    Stack({ alignContent: Alignment.Center }) {
      if (k === 0) {
        Line().width(15).height(15).startPoint([0, 0]).endPoint([15, 15]).stroke('#FFFFFF').strokeWidth(1.6)
        Line().width(15).height(15).startPoint([15, 0]).endPoint([0, 15]).stroke('#FFFFFF').strokeWidth(1.6)
        Circle().width(5).height(5).fill('#00000000').border({ width: 1.6, color: '#FFFFFF' }).position({ x: 0, y: 13 })
        Circle().width(5).height(5).fill('#00000000').border({ width: 1.6, color: '#FFFFFF' }).position({ x: 15, y: 13 })
      } else if (k === 1) {
        Row().width(14).height(1.6).backgroundColor('#FFFFFF').position({ x: 0, y: 6 })
        Row().width(4).height(1.6).backgroundColor('#FFFFFF').position({ x: 5, y: 3 })
        Row()
          .width(11)
          .height(11)
          .border({ width: 1.4, color: '#FFFFFF' })
          .borderRadius(2)
          .position({ x: 1.5, y: 9 })
      } else if (k === 2) {
        Text('↺').fontSize(17).fontColor('#FFFFFF')
      } else if (k === 3) {
        Text('↻').fontSize(17).fontColor('#FFFFFF')
      } else if (k === 4 || k === 5) {
        Line().width(12).height(0).startPoint([0, 0]).endPoint([12, 0]).stroke('#FFFFFF').strokeWidth(1.4)
        if (k === 4) {
          Polygon({ width: 7, height: 9 }).points([[7, 0], [0, 4.5], [7, 9]]).fill('#FFFFFF').strokeWidth(0).position({ x: -2, y: 4 })
        } else {
          Polygon({ width: 7, height: 9 }).points([[0, 0], [7, 4.5], [0, 9]]).fill('#FFFFFF').strokeWidth(0).position({ x: 17, y: 4 })
        }
      } else if (k === 6) {
        Polygon({ width: 13, height: 11 })
          .points([[0, 3.5], [3.5, 3.5], [8, 0], [8, 11], [3.5, 7.5], [0, 7.5]])
          .fill('#FFFFFF')
          .strokeWidth(0)
        if (this.muted) {
          Column().width(1.6).height(16).backgroundColor('#99FFFFFF').rotate({ angle: 40 }).position({ x: 8, y: 3 })
        }
      } else if (k === 7) {
        Text('⟲').fontSize(17).fontColor('#FFFFFF')
      } else if (k === 8) {
        Line().width(2).height(12).startPoint([0, 0]).endPoint([0, 0]).stroke('#00000000').strokeWidth(0)
        Column().width(2).height(10).backgroundColor('#FFFFFF').position({ x: 3, y: 0 })
        Polygon({ width: 9, height: 7 }).points([[0, 0], [9, 0], [4.5, 7]]).fill('#FFFFFF').strokeWidth(0).position({ x: 0, y: 9 })
        Line().width(10).height(0).startPoint([0, 0]).endPoint([10, 0]).stroke('#FFFFFF').strokeWidth(1.6).position({ x: 0, y: 18 })
      } else {
        Column().width(2).height(10).backgroundColor('#FFFFFF').position({ x: 3, y: 6 })
        Polygon({ width: 9, height: 7 }).points([[0, 7], [9, 7], [4.5, 0]]).fill('#FFFFFF').strokeWidth(0).position({ x: 0, y: 0 })
        Line().width(10).height(0).startPoint([0, 0]).endPoint([10, 0]).stroke('#FFFFFF').strokeWidth(1.6).position({ x: 0, y: 18 })
      }
    }
    .width(22)
    .height(22)
    .alignContent(Alignment.Center)
  }

  /** 剪辑面板按钮：剪映 4×2 宫格（#1B2230 圆角 8、高 50、字号 13，四列等分） */
  @Builder
  clipCell(label: string, action: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor('#FFFFFF')
      .height(40)
      .textAlign(TextAlign.Center)
      .backgroundColor(Skin.card2)
      .borderRadius(8)
      .maxLines(1)
      .onClick(action)
      .layoutWeight(1)
  }

  /** 面板网格单元（4 等分）：与剪辑面板同规格 #2A2A2A / 圆角 6 / 高 44 / 13 号 */
  @Builder
  panelCell(label: string, action: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(Skin.text)
      .height(44)
      .width('100%')
      .textAlign(TextAlign.Center)
      .backgroundColor('#2A2A2A')
      .borderRadius(6)
      .maxLines(1)
      .onClick(action)
      .layoutWeight(1)
  }

  /** 滤镜格子（5 等分，选中品红） */
  @Builder
  fxCell(label: string, i: number) {
    Text(label)
      .fontSize(13)
      .fontColor(i === this.fx ? this.panelColor() : Skin.text)
      .height(44)
      .width('100%')
      .textAlign(TextAlign.Center)
      .backgroundColor(i === this.fx ? Theme.tint('33') : '#2A2A2A')
      .borderRadius(6)
      .border({ width: 1, color: i === this.fx ? Theme.tint('66') : '#00000000' })
      .onClick(() => {
        this.fx = i === this.fx ? 0 : i;
      })
      .layoutWeight(1)
  }

  /** 撤销/重做图标：剪映半弧开口环 + 尖头，mirror=true 为向右（重做） */
  @Builder
  histIco(mirror: boolean, on: boolean, action: () => void) {
    Stack({ alignContent: Alignment.Center }) {
      this.ic(mirror ? 'redo' : 'undo', 23, false)
    }
    .width(44)
    .height(44)
    .opacity(on ? 1 : 0.3)
    .margin({ left: mirror ? 2 : 4 })
    .onClick(action)
  }

  /** 二级条图标（白色线条，22vp）：0剪刀 1复制 2撤销 3重做 4左箭头 5右箭头 6喇叭 7对勾 8垃圾桶 9加号 10取帧 11文字T 12星 13方框 16叉 */
  @Builder
  barIco(k: number) {
    this.ic(k === 6 && this.muted ? 'mute' : barName(k), 22, false)
  }

  /** 二级条文字图标格：用字形代替图标（参数类功能） */
  @Builder
  subTxt(glyph: string, label: string, action: () => void) {
    Column({ space: 3 }) {
      Text(glyph)
        .fontSize(15)
        .fontColor('#FFFFFF')
        .height(26)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(11)
        .fontColor(Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(56)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 二级条贴纸格：emoji 直接当素材，点即贴进画面 */
  @Builder
  subSticker(sym: string) {
    Column({ space: 3 }) {
      Text(sym)
        .fontSize(18)
        .fontColor(Skin.text)
        .height(26)
        .textAlign(TextAlign.Center)
      Text(STICKER_NAMES[STICKERS.indexOf(sym)] ?? '贴纸')
        .fontSize(11)
        .fontColor(Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.addSticker(sym);
    })
  }

  /** 二级条滤镜格：色卡 + 名称，选中描品红边 */
  @Builder
  subFx(nm: string, i: number) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(44)
          .height(28)
          .borderRadius(6)
          .linearGradient({
            angle: 135,
            colors: fxSwatch(i)
          })
        if (i === 0) {
          Text('原')
            .fontSize(10)
            .fontColor('#E8E8EC')
        }
      }
      .width(44)
      .height(28)
      .borderRadius(6)
      .border({ width: i === this.fx ? 2 : 0, color: this.panelColor() })

      Text(nm)
        .fontSize(11)
        .fontColor(i === this.fx ? this.panelColor() : Skin.sub)
        .height(16)
        .maxLines(1)
    }
    .width(60)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.fx = i;
    })
  }

  /** 三段式页脚：左 ✕ 取消 / 中 标题 / 右 ✓ 完成（系统图库同序） */
  @Builder
  panelFoot() {
    Row({ space: 0 }) {
      Text('✕')
        .fontSize(16)
        .fontColor('#EDEDEE')
        .width(52)
        .height(44)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.txtDraft = '';
          this.pSet(0);
          this.speedOpen = false;
          this.txtOpen = false;
          this.panelRefresh();
        })
      Blank()
      Text(this.panelTitle())
        .fontSize(12)
        .fontColor(Skin.sub)
      Blank()
      Text('✓')
        .fontSize(18)
        .fontColor(this.panelColor())
        .width(52)
        .height(44)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          if (this.panel === 4 && this.txtOpen && this.txtDraft.trim().length > 0) {
            this.addText();
          }
          this.txtDraft = '';
          this.pSet(0);
          this.speedOpen = false;
          this.txtOpen = false;
          this.panelRefresh();
        })
    }
    .width('100%')
    .height(44)
    .padding({ left: 4, right: 4 })
  }

  /** 二级条文字格（可高亮） */
  @Builder
  subTxtOn(glyph: string, label: string, on: boolean, action: () => void) {
    Column({ space: 3 }) {
      Text(glyph)
        .fontSize(15)
        .fontColor(on ? this.panelColor() : '#FFFFFF')
        .height(26)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(11)
        .fontColor(on ? this.panelColor() : Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(56)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 二级条图标格（矢量图标，避免 emoji 彩色破坏风格） */
  @Builder
  subIcoOn(icon: string, label: string, on: boolean, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.ic(icon, 22, on)
      }
      .width(26)
      .height(26)
      Text(label)
        .fontSize(11)
        .fontColor(on ? this.panelColor() : Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(56)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 二级条：‹ 返回 + 横向功能格（系统图库第二段） */
  @Builder
  subBar() {
    Row({ space: 0 }) {
      /* 返回：细描边 chevron（两条 45° 圆头短线），压在淡淡的一层圆底上 */
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(9)
          .height(2)
          .borderRadius(1)
          .backgroundColor('#EFEFF4')
          .rotate({ angle: -45 })
          .translate({ x: 0, y: -2.8 })
        Row()
          .width(9)
          .height(2)
          .borderRadius(1)
          .backgroundColor('#EFEFF4')
          .rotate({ angle: 45 })
          .translate({ x: 0, y: 2.8 })
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor('#1AFFFFFF')
      .scale({ x: this.backFlash ? 0.88 : 1, y: this.backFlash ? 0.88 : 1 })
      .animation({ duration: 140, curve: Curve.FastOutSlowIn })
      .margin({ left: 6, right: 4 })
      .onClick(() => {
        this.backFlash = true;
        setTimeout(() => { this.backFlash = false; }, 140);
        this.pSet(0);
        this.speedOpen = false;
        this.txtOpen = false;
        this.panelRefresh();
      })

      Scroll() {
        Row({ space: 0 }) {
          if (this.panel === 1) {
            this.subBtn(0, '分割', () => {
              this.split();
            })
            this.subIcoOn('wave', this.speedPct === 100 ? '变速' : fmtSpeed(this.speedPct), this.speedOpen, () => {
              this.speedOpen = !this.speedOpen;
              this.panelRefresh();
            })
            this.subTxt('⧉', '仅留本段', () => {
              this.keepOnlySel();
            })
            this.subTxt('⟳', this.rot90 === 0 ? '旋转' : '旋转' + this.rot90 * 90 + '°', () => {
              this.rot90 = (this.rot90 + 1) % 4;
            })
            this.subTxtOn('⇄', '镜像', this.mirror, () => {
              this.mirror = !this.mirror;
            })
            this.subBtn(1, '复制', () => {
              this.dupSel();
            })
            this.subBtn(8, '删除', () => {
              this.removeSel();
            })
            this.subBtn(2, '撤销', () => {
              this.undo();
            })
            this.subBtn(3, '重做', () => {
              this.redo();
            })
            this.subTxt('▣', '封面', () => {
              this.pSet(3);
              this.panelRefresh();
            })
          } else if (this.panel === 2) {
            this.subTxt('♪', '提取原声', () => {
              this.extractAudio(-1);
            })
            this.subTxt('≋', '提取本段', () => {
              this.extractAudio(this.sel);
            })
            this.subTxt('i', '音频信息', () => {
              this.showAudioInfo();
            })
            this.subTxt('⇩', '音轨另存', () => {
              this.saveAudio();
            })
            this.subTxtOn('⊘', this.muted ? '已关原声' : '关原声', this.muted, () => {
              this.muted = !this.muted;
              promptAction.showToast({ message: this.muted ? '导出时关闭原声' : '导出保留原声' });
            })
            this.subTxtOn('♫', '配乐', this.bgmPath.length > 0, () => {
              this.pickBgm();
            })
          } else if (this.panel === 3) {
            this.subBtn(10, '取当前帧', () => {
              this.makeCover();
            })
            this.subTxt('⌫', '清除封面', () => {
              this.coverPath = '';
              promptAction.showToast({ message: '封面已清除' });
            })
          } else if (this.panel === 4) {
            this.subTxtOn('T', '输入文字', this.txtOpen, () => {
              this.txtOpen = !this.txtOpen;
              this.panelRefresh();
            })
            this.subTxt('A−', '字号−', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.size = o.size > 10 ? o.size - 4 : 10;
              });
            })
            this.subTxt('A+', '字号＋', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.size = o.size < 72 ? o.size + 4 : 72;
              });
            })
            this.subTxt('●', '换颜色', () => {
              const cs: string[] = ['#FFFFFF', '#FFD166', Theme.accent, '#2ED3A0', '#FF5A5A'];
              const cur: string = (this.selOv >= 0 && this.overlays.length > this.selOv) ?
                this.overlays[this.selOv].color : '#FFFFFF';
              let nx: number = 0;
              for (let i = 0; i < cs.length; i++) {
                if (cs[i] === cur) {
                  nx = (i + 1) % cs.length;
                }
              }
              this.patchOv(this.selOv, (o: Overlay) => {
                o.color = cs[nx];
              });
            })
            this.subTxt('▢', '描边', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.outline = !o.outline;
              });
            })
            this.subTxt('▤', '底衬', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.bgOn = !o.bgOn;
              });
            })
            this.subTxt('⊞', '居中', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.5;
              });
            })
            this.subTxt('⬓', '置底', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.5;
                o.yr = 0.9;
              });
            })
            this.subBtn(8, '删文字', () => {
              this.delOverlay();
            })
          } else if (this.panel === 5) {
            ForEach(STICKERS, (sym: string) => {
              this.subSticker(sym)
            }, (sym: string) => 'sb' + sym)
            this.subTxt('小', '小一点', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.size = o.size > 16 ? o.size - 8 : 16;
              });
            })
            this.subTxt('大', '大一点', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.size = o.size < 140 ? o.size + 8 : 140;
              });
            })
            this.subBtn(8, '删贴纸', () => {
              this.delOverlay();
            })
          } else if (this.panel === 6) {
            this.subBtn(9, '新增', () => {
              this.addPip();
            })
            this.subBtn(4, '缩小', () => {
              if (this.pipScale > 0.6) {
                this.pipScale = this.pipScale - 0.2;
              }
            })
            this.subBtn(5, '放大', () => {
              if (this.pipScale < 1.6) {
                this.pipScale = this.pipScale + 0.2;
              }
            })
            this.subBtn(13, '居中', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.5;
                o.yr = 0.5;
              });
            })
            this.subTxt('◰', '左上', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.22;
                o.yr = 0.22;
              });
            })
            this.subTxt('◳', '右上', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.78;
                o.yr = 0.22;
              });
            })
            this.subTxt('◲', '右下', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.78;
                o.yr = 0.78;
              });
            })
            this.subTxt('◱', '左下', () => {
              this.patchOv(this.selOv, (o: Overlay) => {
                o.xr = 0.22;
                o.yr = 0.78;
              });
            })
            this.subBtn(8, '删除', () => {
              this.delOverlay();
            })
          } else if (this.panel === 7) {
            this.subFx('原片', 0)
            this.subFx('暖阳', 1)
            this.subFx('冷调', 2)
            this.subFx('鲜明', 3)
            this.subFx('复古', 4)
            this.subFx('清透', 5)
            this.subFx('日落', 6)
            this.subFx('夜色', 7)
            this.subFx('雾面', 8)
            this.subFx('果冻', 9)
            this.subTxt('−', '减弱', () => {
              this.fxStrength = this.fxStrength > 15 ? this.fxStrength - 15 : 0;
            })
            this.subTxt('＋', '加强', () => {
              this.fxStrength = this.fxStrength < 100 ? this.fxStrength + 15 : 100;
            })
            this.subBtn(16, '关闭', () => {
              this.fx = 0;
            })
          } else if (this.panel === 8) {
            this.subTxt('▤', '相册', () => {
              this.pickClip(0);
            })
            this.subTxt('⇪', '导入', () => {
              this.pickClip(1);
            })
            this.subTxt('↻', '刷新', () => {
              this.openLib();
            })
          }
        }
        .height(56)
        .constraintSize({ minWidth: '100%' })
        .justifyContent(FlexAlign.Center)
        .padding({ right: this.subScrollable() ? 60 : 18 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
      .layoutWeight(1)
      .height(56)
    }
    .width('100%')
    .height(56)
    .flexShrink(0)
  }

  /** 选中片段后的底部条：位置与二级条同一基准，左端为返回（取消选中） */
  @Builder
  segBar() {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        Text('‹')
          .fontSize(20)
          .fontColor('#FFFFFF')
          .height(22)
      }
      .width(34)
      .height(34)
      .borderRadius(17)
      .backgroundColor('#2A2A2E')
      .margin({ left: 6, right: 4 })
      .onClick(() => {
        this.selOn = false;
        this.panelRefresh();
      })

      Scroll() {
        Row({ space: 0 }) {
          this.subBtn(0, '分割', () => {
            this.split();
          })
          this.subBtn(1, '复制', () => {
            this.dupSel();
          })
          this.subBtn(8, '删除', () => {
            this.removeSel();
          })
          this.subIcoOn('wave', this.speedPct === 100 ? '变速' : fmtSpeed(this.speedPct), this.speedOpen, () => {
            this.selOn = false;
            this.pSet(1);
            this.speedOpen = true;
            this.panelRefresh();
          })
          this.subTxt('⧉', '仅留本段', () => {
            this.keepOnlySel();
          })
          this.subTxt('▣', '封面', () => {
            this.selOn = false;
            this.pSet(3);
            this.panelRefresh();
          })
        }
        .height(56)
        .padding({ right: 10 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
      .layoutWeight(1)
      .height(56)
    }
    .width('100%')
    .height(56)
  }

  /** 时间轴左砖 1：原声开关（192px 位图：喇叭 + 两道声波；关掉换成灰喇叭 + 斜杠） */
  @Builder
  tlSoundIco() {
    Image(this.muted ? $r('app.media.ei_mute') : $r('app.media.ei_speaker'))
      .width(22)
      .height(22)
      .objectFit(ImageFit.Contain)
      .fillColor(this.muted ? '#FF6B6B' : '#FFFFFF')
      .draggable(false)
  }

  /** 时间轴左砖 2：封面（矢量：画框 + 远山 + 太阳） */
  @Builder
  tlCoverIco() {
    Image($r('app.media.ei_cover'))
      .width(22)
      .height(22)
      .objectFit(ImageFit.Contain)
      .fillColor('#FFFFFF')
      .draggable(false)
  }

  /** 时间轴左侧两枚方砖（在滚动内容里，向左滑会一起滑走） */
  @Builder
  tlTiles() {
    Row({ space: 6 }) {
      /* 两个独立方键：与片段块同一套底/描边语言，右侧贴着 0 秒刻度线 */
      Stack({ alignContent: Alignment.Center }) {
        this.tlSoundIco()
      }
      .width(40)
      .height(40)
      .borderRadius(10)
      .backgroundColor('#17FFFFFF')
      .border({ width: 1, color: '#24FFFFFF' })
      .onClick(() => {
        this.snapshot();
        this.muted = !this.muted;
        this.panelRefresh();
      })

      Stack({ alignContent: Alignment.Center }) {
        this.tlCoverIco()
      }
      .width(40)
      .height(40)
      .borderRadius(10)
      .backgroundColor('#17FFFFFF')
      .border({ width: 1, color: '#24FFFFFF' })
      .onClick(() => {
        this.pSet(3);
        this.panelRefresh();
      })
    }
    .width(this.tileW())
    .height('100%')
    .padding({ top: 49 + this.ovTracksH(), right: 10 })
    .justifyContent(FlexAlign.End)
    .alignItems(VerticalAlign.Top)
  }

  /** 根部胶囊：五个入口（系统图库第一段） */
  @Builder
  capsuleBar() {
    Row() {
      Row({ space: 0 }) {
        ForEach(this.dockEnts(), (d: DockEnt) => {
          Column({ space: 3 }) {
            this.icColor(dockIcoAlt(d.kind), 20, IconColor.dock(d.kind))
            Text(d.label)
              .fontSize(9.5)
              .fontColor(this.panel !== 0 && this.panelOf(d.kind) === this.panel ? IconColor.dock(d.kind) : '#B9BFCA')
              .maxLines(1)
          }
          .layoutWeight(1)
          .height(48)
          .margin({ left: 3, right: 3 })
          .borderRadius(15)
          .backgroundColor(this.panel !== 0 && this.panelOf(d.kind) === this.panel
            ? IconColor.tint(IconColor.dock(d.kind), '33') : '#00000000')
          .justifyContent(FlexAlign.Center)
          .scale({
            x: this.dockFlash === d.kind ? 0.9 : 1,
            y: this.dockFlash === d.kind ? 0.9 : 1
          })
          .animation({ duration: 150, curve: Curve.FastOutSlowIn })
          .onClick(() => {
            this.dockFlash = d.kind;
            setTimeout(() => { this.dockFlash = -1; }, 150);
            this.openDock(d.kind);
          })
        }, (d: DockEnt) => 'cap_' + d.kind)
      }
      .width('92%')
      .height(56)
      .padding({ left: 4, right: 4 })
      .borderRadius(28)
      .backgroundColor('#C41E1E22')
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: ThemeColorMode.DARK })
      .border({ width: 1, color: '#1FFFFFFF' })
      .shadow({ radius: 22, color: '#73000000', offsetX: 0, offsetY: 10 })
    }
    .width('100%')
    .height(56)
    .justifyContent(FlexAlign.Center)
  }

  /** 全屏四角括号（剪映预览右下那颗），s 为外框边长 */
  @Builder
  fsGlyph(s: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      Rect().width(s * 0.36).height(1.7).fill('#FFFFFF').position({ x: 0, y: 0 })
      Rect().width(1.7).height(s * 0.36).fill('#FFFFFF').position({ x: 0, y: 0 })
      Rect().width(s * 0.36).height(1.7).fill('#FFFFFF').position({ x: s * 0.64, y: 0 })
      Rect().width(1.7).height(s * 0.36).fill('#FFFFFF').position({ x: s - 1.7, y: 0 })
      Rect().width(s * 0.36).height(1.7).fill('#FFFFFF').position({ x: 0, y: s - 1.7 })
      Rect().width(1.7).height(s * 0.36).fill('#FFFFFF').position({ x: 0, y: s * 0.64 })
      Rect().width(s * 0.36).height(1.7).fill('#FFFFFF').position({ x: s * 0.64, y: s - 1.7 })
      Rect().width(1.7).height(s * 0.36).fill('#FFFFFF').position({ x: s - 1.7, y: s * 0.64 })
    }
    .width(s)
    .height(s)
  }

  /** 二级条选中格：图标与文字都走品红 */
  @Builder
  subBtnOn(k: number, label: string, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.ic(barName(k), 22, true)
      }
      .width(26)
      .height(26)
      Text(label)
        .fontSize(11)
        .fontColor(this.panelColor())
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .flexShrink(0)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 通用二级条单元：小图标 + 文字（等分，剪映底栏形态） */
  @Builder
  subBtn(k: number, label: string, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.barIco(k)
      }
      .width(26)
      .height(26)
      Text(label)
        .fontSize(11)
        .fontColor(Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(56)
    .flexShrink(0)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 音频二级条单元：图标 + 文字（剪映底栏形态） */
  @Builder
  audBtn(k: number, label: string, on: boolean, action: () => void) {
    Column({ space: 3 }) {
      this.audIco(k, on ? this.panelColor() : '#FFFFFF')
      Text(label)
        .fontSize(11)
        .fontColor(on ? this.panelColor() : Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
    }
    .layoutWeight(1)
    .height(72)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 音频条图标：0 音符（提取原声）/ 1 波形（提取本段）/ 2 话筒（音频信息）/ 3 下载（另存）/ 4 喇叭（静音） */
  @Builder
  audIco(k: number, c: string) {
    this.ic(audName(k), 26, c !== '#FFFFFF')
  }

  /** 片段二级工具条单元：图标 + 文字（剪映选中片段态） */
  @Builder
  segBtn(k: number, label: string, action: () => void) {
    Column({ space: 3 }) {
      this.segIco(k, '#FFFFFF')
      Text(label)
        .fontSize(11)
        .fontColor(Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .letterSpacing(0.2)
    }
    .width(60)
    .height(72)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 二级工具条图标：0 分割 / 1 复制 / 2 前移 / 3 后移 / 4 删除（26×26 画框，细线 1.4vp） */
  @Builder
  segIco(k: number, c: string) {
    this.ic(segName(k), 26, false)
  }

  @Builder
  toolBtn(kind: number, label: string, active: boolean, red: boolean, action: () => void) {
    Column({ space: 4 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        this.icColor(dockName(kind), 30, IconColor.dock(kind))
        if (red) {
          Circle().width(5).height(5).fill(IconColor.dock(kind)).margin({ top: 1, right: 1 })
        }
      }
      .width(26)
      .height(26)
      Text(label)
        .fontSize(11.5)
        .fontWeight(active ? FontWeight.Medium : FontWeight.Regular)
        .fontColor(active ? IconColor.dock(kind) : Skin.sub)
        .letterSpacing(0.2)
        .height(16)
        .textAlign(TextAlign.Center)
      Row()
        .width(14)
        .height(2.5)
        .borderRadius(1.5)
        .backgroundColor(active ? IconColor.dock(kind) : '#00000000')
        .margin({ top: 1 })
    }
    .width(60)
    .height(72)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 底栏矢量图标：0 剪辑 / 1 音频 / 2 文本 / 3 贴纸 / 4 画中画 / 5 特效
   *  统一规格：26×26 画框；每个图标外接框一律 y 3–23（20vp）、水平居中于 x=13；
   *  描边一律 1.4vp（音符竖杆 1.6）。上下沿与视觉重量保持一致，贴近剪映细线风格。 */


  @Builder
  panelChip(label: string, action: () => void) {
    Text(label)
      .fontSize(13)
      .fontColor(Skin.text)
      .height(38)
      .padding({ left: 14, right: 14 })
      .textAlign(TextAlign.Center)
      .borderRadius(6)
      .backgroundColor('#2A2A2A')
      .onClick(action)
  }

  @Builder
  nudgeBtn(label: string, edge: number, delta: number) {
    Text(label)
      .fontSize(10)
      .fontColor(Skin.sub)
      .padding({ left: 7, right: 7, top: 4, bottom: 4 })
      .borderRadius(6)
      .border({ width: 1, color: Skin.line })
      .onClick(() => {
        this.nudge(edge, delta);
      })
  }
}
