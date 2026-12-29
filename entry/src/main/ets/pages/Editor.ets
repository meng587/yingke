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
  /** 文字旋转角度（度，仿图库旋转手柄） */
  rot: number = 0;

  constructor(id: number, kind: number, content: string, st: number, en: number) {
    this.id = id;
    this.kind = kind;
    this.content = content;
    this.startMs = st;
    this.endMs = en;
  }
}

const STICKERS: string[] = ['★', '✿', '☀', '♥', '♪', '✓', '✈', '☂', '☘', '⚑', '✂', '☕'];
/** 上次用过的文字样式：新增文字时沿用，减少重复设置 */
let lastTxtColor: string = '#FFFFFF';
let lastTxtOutline: boolean = false;
let lastTxtBgOn: boolean = false;
let lastTxtSize: number = 18;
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
  else if (k === 7) { return 'frame'; }
  return 'fx';
}

/** 坞项 kind → 图标名（根部胶囊用） */
function dockIcoAlt(k: number): string {
  const m: string[] = ['clip', 'audio', 'text', 'sticker', 'pip', 'fx'];
  if (k === 7) { return 'frame'; }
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
  /* 剪辑台配色完全跟随应用主题：底色、卡面、描边、字色都取 Theme 令牌 */
  static get bg(): string { return Theme.bg; }
  static get bg2(): string { return Theme.bg2; }
  static track: string = '#00000000';
  static get dock(): string { return Theme.glass; }
  static get panel(): string { return Theme.bg; }
  static get card(): string { return Theme.card; }
  static get card2(): string { return Theme.card2; }
  static get line(): string { return Theme.line; }
  static get text(): string { return Theme.text; }
  static get sub(): string { return Theme.sub; }
  static get dim(): string { return Theme.dim; }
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
  /** 烧录采集期间：显式输出时间（多段/重复段时 curMs 无法反推输出轴位置） */
  @State burnOutMs: number = -1;
  @State playing: boolean = false;
  private vcPrepared: boolean = false;
  @State trackW: number = 320;
  @State zoom: number = 1;
  private zoomLocked: boolean = false;
  /** 缩放按钮防抖与布局后滚动同步 */
  private zoomTapAt: number = 0;
  private zoomSyncTimer: number = -1;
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
  /** 音量滑杆展开 */
  @State volOpen: boolean = false;
  /** 剪辑二级条「更多」：展开精调类动作（入点/出点/恢复/另存） */
  @State moreClip: boolean = false;
  /** 原声音量百分比（0~200，导出时生效） */
  @State volPct: number = 100;
  /** 背景音乐（沙箱内路径，空串未添加） */
  @State bgmPath: string = '';
  @State bgmName: string = '';
  /** BGM 音量百分比 */
  @State bgmVolPct: number = 80;
  /** BGM 淡入/淡出时长（秒，0 关闭） */
  @State bgmFadeIn: number = 1;
  @State bgmFadeOut: number = 1;
  /** 拖动中的图层临时坐标（不写回 overlays，避免节点重建中断手势） */
  @State dragOvIdx: number = -1;
  @State dragPx: number = 0.5;
  @State dragPy: number = 0.5;
  dragDragX0: number = -1;
  dragDragY0: number = -1;
  /** 画中画双指缩放起始倍率 */
  pinchPip0: number = 1;
  @State pipXr: number = 0.78;
  @State pipYr: number = 0.26;
  /** 素材库列表 */
  @State libFiles: string[] = [];
  libReadyAt: number = 0;
  /** 素材库首帧缩略 */
  @State libThumbs: Map<string, image.PixelMap> = new Map<string, image.PixelMap>();
  @State libVer: number = 0;
  /** 素材库时长（毫秒，按文件名缓存） */
  libDur: Map<string, number> = new Map<string, number>();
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
  /** 文字模式：是否展开「样式」二级栏（图库的 编辑/样式 切换） */
  @State txtStyle: boolean = false;
  /** 文字图层块起止时间裁剪（拖两端手柄） */
  @State trimId: number = -1;
  @State trimDx: number = 0;
  private trimEdge: number = 0;
  private trimBaseStart: number = 0;
  private trimBaseEnd: number = 0;
  /** 文字选中框四角拖拽缩放 */
  @State ovSzId: number = -1;
  @State ovSzLive: number = 0;
  private ovSz0: number = 18;
  @State ovRotId: number = -1;
  @State ovRotLive: number = 0;
  private ovRot0: number = 0;
  /** 待添加的文字 */
  @State txtDraft: string = '';
  /** 预览区尺寸（图层定位换算） */
  @State pvW: number = 360;
  @State pvH: number = 640;
  /** 全屏进度条轨道宽度（vp） */
  @State fullBarW: number = 0;
  /** 全屏控件是否显示（2.5 秒无操作自动淡出，点画面唤出） */
  @State fullUi: boolean = true;
  private fullUiTimer: number = -1;
  private fullHold: boolean = false;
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
  private pinchAnchorMs: number = 0;
  /** 拖播放头开始时刻（固定中轴下按累计位移换算，避免越拖越快） */
  private tlScrubBase: number = 0;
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
    this.stopPlay();
    this.segs = [new Seg(this.nextId++, 0, this.durMs)];
    this.sel = 0;
    this.curMs = 0;
    this.inGap = false;
    /* 换/导入新素材：上一个项目的图层、配乐、变速、画幅、滤镜、封面等全部清空，
       否则会残留到新素材上（旧图层时间点对不上、旧配乐误混进导出） */
    this.overlays = [];
    this.selOv = -1;
    this.nextOvId = 1;
    this.trimId = -1;
    this.dragOv = -1;
    this.dragOvIdx = -1;
    this.pipOn = false;
    this.pipPath = '';
    this.pipAr = 0.5625;
    this.pipScale = 1;
    this.pipXr = 0.78;
    this.pipYr = 0.26;
    this.bgmPath = '';
    this.bgmName = '';
    this.bgmVolPct = 80;
    this.bgmFadeIn = 1;
    this.bgmFadeOut = 1;
    this.speedPct = 100;
    this.speedOpen = false;
    this.volPct = 100;
    this.muted = false;
    this.cropAr = 0;
    this.fx = 0;
    this.fxStrength = 65;
    this.rot90 = 0;
    this.mirror = false;
    this.coverPath = '';
    this.outPath = '';
    this.selOn = false;
    this.txtDraft = '';
    this.txtOpen = false;
    this.txtStyle = false;
    this.thumbCache.clear();
    this.thumbGen++;
    this.thumbVer++;
    this.history = [];
    this.redoList = [];
    this.ready = true;
    this.zoomLocked = false;
    this.zoom = this.initZoom();
    this.tlOff = 0;
    this.msg = '';
    this.genThumbs();
    this.scheduleFrame(this.curMs);
    setTimeout(() => {
      try {
        this.sc.scrollTo({ xOffset: 0, yOffset: 0 });
      } catch (e) {
      }
    }, 120);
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
    /* 图层起止记在输出时间轴上，必须拿 playOutMs 比较（curMs 是片段内的源时间，
       分割/裁剪/留缝后两者不再相等，用 curMs 会让文字提前消失或错位） */
    const t: number = this.playOutMs();
    if (t < ov.startMs) {
      return false;
    }
    if (ov.endMs >= this.totalMs() - 100) {
      return true;
    }
    return t < ov.endMs;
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

  /** 文字轨块标签：同内容分成多段时自动加序号，便于区分 */
  ovLabel(ov: Overlay): string {
    if (ov.kind !== 1) {
      return ov.kind === 3 ? ('画中画 ' + (this.ovByKind(3).indexOf(ov) + 1)) : ov.content;
    }
    const same: Overlay[] = this.overlays.filter((o: Overlay) => o.kind === 1 && o.content === ov.content);
    if (same.length <= 1) {
      return ov.content;
    }
    const idx: number = same.indexOf(ov);
    return ov.content + ' ' + (idx + 1);
  }

  /** 文字轨块宽：相邻块之间留 3vp 缝，播放头正好落在缝中 */
  ovBlockW(ov: Overlay): number {
    const w: number = this.ovDispW(ov) - 3;
    return w < 44 ? 44 : w;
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
    /* 图库行为：文字模式只显示文字轨；画中画模式只显示画中画轨；画幅模式仅显示胶片轨 */
    if (this.panel === 4) {
      out.push(1);
      return out;
    }
    if (this.panel === 6) {
      out.push(3);
      return out;
    }
    if (this.panel === 10) {
      return out;
    }
    for (let k = 1; k <= 3; k++) {
      if (this.panel === 2 && k === 1) {
        continue;
      }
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

  /** 图层 chip 行占用的高度：只要有图层就固定留 26，不随当前时间点变化（否则横滑时高度抖动会让时间轴重排、图层块闪烁） */
  chipH(): number {
    /* 仿图库：不再显示独立 chip 行，图层全部在时间轴轨道里可视化 */
    return 0;
  }

  /** 覆盖轨额外占用的高度：每种图层 43 + 间距 6 */
  ovTracksH(): number {
    return this.ovKinds().length * 49;
  }

  /** 图库默认页占位轨数：无配乐一条「添加配乐」、无文字一条「添加文字」 */
  phLanes(): number {
    if (this.panel !== 0 || this.panelOpen()) {
      return 0;
    }
    let n: number = 0;
    if (this.bgmPath.length === 0) {
      n++;
    }
    if (this.ovKinds().indexOf(1) < 0) {
      n++;
    }
    return n;
  }

  /** 当前显示的总轨数（覆盖轨 + 占位轨 + 配乐条） */
  laneCount(): number {
    let n: number = this.ovKinds().length + this.phLanes();
    if (this.bgmPath.length > 0) {
      n = n + 1;
    }
    return n;
  }

  /** 时间轴容器高度（vp）：刻度 37 + 胶片轨 92 + 每条覆盖/占位轨 49 */
  tlH(): number {
    if (this.panel === 9) {
      return 100;
    }
    return 145 + this.laneCount() * 49;
  }

  /** 播放头高度（vp）：从刻度尺顶到最末一条轨道下方 */
  phH(): number {
    if (this.panel === 9) {
      return 80;
    }
    return 134 + this.laneCount() * 49;
  }

  /** 占位轨宽度：跟随时间线长度，短素材保底 140 便于点击 */
  laneW(): number {
    const c: number = this.contentW();
    return c < 140 ? 140 : c;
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
    const nearEnd: boolean = st0 > this.totalMs() - 200;
    /* 播放头在片尾时，文字放在最后 3 秒区间内，不再强制回到 0 秒 */
    const st: number = st0 < 0 ? 0 : (nearEnd ? Math.max(0, this.totalMs() - 3000) : st0);
    const en: number = Math.min(this.totalMs(), st + 3000);
    this.snapshot();
    const ov: Overlay = new Overlay(this.nextOvId++, 1, t, st, en > st ? en : this.totalMs());
    ov.xr = 0.5;
    /* 第一条居中；后续多条按固定错位依次排开，避免完全重叠 */
    const offs: number[] = [0, 0.12, -0.12, 0.24, -0.24];
    const nTxt: number = this.overlays.filter((o: Overlay) => o.kind === 1).length;
    ov.yr = 0.5 + offs[nTxt % offs.length];
    ov.size = lastTxtSize;
    ov.color = lastTxtColor;
    ov.outline = lastTxtOutline;
    ov.bgOn = lastTxtBgOn;
    const list: Overlay[] = this.overlays.slice(0);
    list.push(ov);
    this.overlays = list;
    /* 添加后自动选中新文字并展开样式条，可直接改颜色/描边/字号，不用再绕道「样式」 */
    this.selOv = list.length - 1;
    this.txtStyle = true;
    this.txtOpen = false;
    this.txtDraft = '';
    if (!(nearEnd && st === 0)) {
      this.seekOut(ov.startMs + 200 > this.totalMs() - 200 ? Math.max(0, this.totalMs() - 200) : ov.startMs + 200);
    }
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'clearFocus failed');
    }
  }

  /** 打开文字输入框并拉起键盘（输入内容实时显示在预览画面中） */
  openTxtInput(): void {
    this.txtOpen = true;
    this.txtStyle = false;
    this.selOv = -1;
    this.panelRefresh();
    setTimeout(() => {
      try {
        this.getUIContext().getFocusController().requestFocus('txtInput');
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'requestFocus failed');
      }
    }, 120);
  }

  /** 已有素材时再选视频：先确认，避免误触直接替换当前剪辑 */
  confirmPick(kind: number): void {
    if (this.srcPath.length === 0) {
      this.pickClip(kind);
      return;
    }
    AlertDialog.show({
      title: '替换当前素材？',
      message: '会替换当前视频和已做的剪辑（文字、配乐等叠加也会清空）。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '替换',
        fontColor: this.panelColor(),
        action: () => {
          this.pickClip(kind);
        }
      }
    });
  }

  addSticker(sym: string): void {
    this.snapshot();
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

  /** 画幅裁切预览态：显示整幅画面 + 框外暗色遮罩（仅画幅面板且选了固定比例） */
  cropView(): boolean {
    return !this.full && this.panel === 10 && this.cropAr > 0 && !this.pvRotOn();
  }

  cropArLabel(): string {
    if (this.cropAr === 0.5625) {
      return '9:16';
    }
    if (this.cropAr === 1) {
      return '1:1';
    }
    if (this.cropAr > 1.7) {
      return '16:9';
    }
    return '原画';
  }

  /** 预览视频窗口：选了固定画幅就收缩到裁切窗并居中，视觉与导出裁剪一致 */
  pvBoxW(): number {
    if (this.cropView()) {
      return this.pvW;
    }
    return this.pvRotOn() ? this.pvW : this.picW();
  }

  pvBoxH(): number {
    if (this.cropView()) {
      return this.pvH;
    }
    return this.pvRotOn() ? this.pvH : this.picH();
  }

  pvBoxX(): number {
    if (this.cropView()) {
      return 0;
    }
    return this.pvRotOn() ? 0 : this.picX();
  }

  pvBoxY(): number {
    if (this.cropView()) {
      return 0;
    }
    return this.pvRotOn() ? 0 : this.picY();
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

  /** 画中画窗口宽度（按素材原始宽高比，高固定 68vp） */
  pipW(): number {
    const ar: number = this.pipAr > 0 ? this.pipAr : 0.5625;
    const w: number = 68 * ar * this.pipScale;
    return w < 36 ? 36 : (w > 200 ? 200 : w);
  }

  pipH(): number {
    return 68 * this.pipScale;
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
    const sz: number = this.ovSize(ov);
    const est: number = ov.content.length * sz + (ov.bgOn ? 8 : 0);
    return Math.min(maxW, Math.max(80, est));
  }

  cvH(ov: Overlay): number {
    if (ov.kind === 3) {
      return this.pipH();
    }
    if (ov.kind === 1) {
      const w: number = this.cvW(ov);
      const sz: number = this.ovSize(ov);
      const perLine: number = Math.max(4, Math.floor(w / Math.max(6, sz * 0.95)));
      const lines: number = Math.min(3, Math.ceil(ov.content.length / perLine));
      return sz * 1.35 * lines + (ov.bgOn ? 8 : 0);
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
    o.outline = list[idx].outline;
    o.bgOn = list[idx].bgOn;
    o.rot = list[idx].rot;
    f(o);
    list[idx] = o;
    this.overlays = list;
  }

  delOverlay(): void {
    if (this.selOv < 0 || this.selOv >= this.overlays.length) {
      promptAction.showToast({ message: '先在画面里点选一个文字或贴纸' });
      return;
    }
    this.snapshot();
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

  /* ---------------- 文字图层编辑（仿图库：分割/复制/裁剪时间/缩放） ---------------- */

  selIsText(): boolean {
    return this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].kind === 1;
  }

  cloneOv(o: Overlay, id: number, st: number, en: number): Overlay {
    const c: Overlay = new Overlay(id, o.kind, o.content, st, en);
    c.xr = o.xr;
    c.yr = o.yr;
    c.size = o.size;
    c.color = o.color;
    c.outline = o.outline;
    c.bgOn = o.bgOn;
    c.rot = o.rot;
    c.pm = o.pm;
    return c;
  }

  /** 在播放头处把选中的文字一分为二 */
  splitOv(): void {
    if (!this.selIsText()) {
      promptAction.showToast({ message: '先点选一条文字' });
      return;
    }
    const idx: number = this.selOv;
    const o: Overlay = this.overlays[idx];
    const t: number = Math.round(this.playOutMs());
    if (t <= o.startMs + 300 || t >= o.endMs - 300) {
      promptAction.showToast({ message: '先把播放头移到文字中间再分割' });
      return;
    }
    this.snapshot();
    const a: Overlay = this.cloneOv(o, o.id, o.startMs, t);
    const b: Overlay = this.cloneOv(o, this.nextOvId++, t, o.endMs);
    const list: Overlay[] = this.overlays.slice(0);
    list.splice(idx, 1, a, b);
    this.overlays = list;
    this.selOv = idx;
    promptAction.showToast({ message: '已分割文字' });
  }

  /** 复制选中的图层 */
  dupOv(): void {
    if (this.selOv < 0 || this.selOv >= this.overlays.length) {
      promptAction.showToast({ message: '先点选一个图层' });
      return;
    }
    this.snapshot();
    const o: Overlay = this.overlays[this.selOv];
    const c: Overlay = this.cloneOv(o, this.nextOvId++, o.startMs, o.endMs);
    c.xr = Math.min(0.94, o.xr + 0.05);
    c.yr = Math.min(0.94, o.yr + 0.07);
    const list: Overlay[] = this.overlays.slice(0);
    list.push(c);
    this.overlays = list;
    this.selOv = list.length - 1;
    promptAction.showToast({ message: '已复制图层' });
  }

  ovIdxById(id: number): number {
    for (let i = 0; i < this.overlays.length; i++) {
      if (this.overlays[i].id === id) {
        return i;
      }
    }
    return -1;
  }

  /** 时间轴文字块两端手柄：开始拖 */
  ovTrimStart(ov: Overlay, edge: number): void {
    this.snapshot();
    this.trimId = ov.id;
    this.trimEdge = edge;
    this.trimBaseStart = ov.startMs;
    this.trimBaseEnd = ov.endMs;
    this.trimDx = 0;
    this.selOv = this.ovIdx(ov);
  }

  ovTrimMove(dx: number): void {
    this.trimDx = dx;
  }

  ovTrimEnd(): void {
    const idx: number = this.trimId >= 0 ? this.ovIdxById(this.trimId) : -1;
    if (idx >= 0) {
      const ov: Overlay = this.overlays[idx];
      const s: number = this.trimMsStart(ov);
      const e: number = this.trimMsEnd(ov);
      this.patchOv(idx, (o: Overlay) => {
        o.startMs = s;
        o.endMs = e;
      });
    }
    this.trimId = -1;
    this.trimDx = 0;
  }

  trimMsStart(ov: Overlay): number {
    if (this.trimId !== ov.id || this.trimEdge !== 0) {
      return ov.startMs;
    }
    let ns: number = this.trimBaseStart + Math.round(this.trimDx / this.scalePx());
    if (ns < 0) {
      ns = 0;
    }
    const hi: number = this.trimBaseEnd - 500;
    if (ns > hi) {
      ns = hi;
    }
    return ns;
  }

  trimMsEnd(ov: Overlay): number {
    if (this.trimId !== ov.id || this.trimEdge !== 1) {
      return ov.endMs;
    }
    let ne: number = this.trimBaseEnd + Math.round(this.trimDx / this.scalePx());
    const tot: number = Math.round(this.totalMs());
    if (ne > tot) {
      ne = tot;
    }
    const lo: number = this.trimBaseStart + 500;
    if (ne < lo) {
      ne = lo;
    }
    return ne;
  }

  ovDispX(ov: Overlay): number {
    return this.trimMsStart(ov) * this.scalePx();
  }

  ovDispW(ov: Overlay): number {
    const w: number = (this.trimMsEnd(ov) - this.trimMsStart(ov)) * this.scalePx();
    return w < 44 ? 44 : w;
  }

  /** 选中框四角拖拽缩放（改字号） */
  ovScaleStart(ov: Overlay): void {
    this.snapshot();
    this.ovSzId = ov.id;
    this.ovSz0 = ov.size;
    this.ovSzLive = ov.size;
  }

  ovScaleMove(ov: Overlay, sx: number, sy: number, dx: number, dy: number): void {
    if (this.ovSzId !== ov.id) {
      return;
    }
    const ns: number = Math.round(this.ovSz0 + (dx * sx + dy * sy) / 3);
    this.ovSzLive = ns < 10 ? 10 : (ns > 96 ? 96 : ns);
  }

  ovScaleEnd(ov: Overlay): void {
    if (this.ovSzId !== ov.id) {
      return;
    }
    const idx: number = this.ovIdx(ov);
    const sz: number = this.ovSzLive;
    this.ovSzId = -1;
    this.patchOv(idx, (o: Overlay) => {
      o.size = sz;
    });
  }

  /** 展示用字号（缩放拖拽中取实时值） */
  ovSize(ov: Overlay): number {
    return (this.ovSzId === ov.id && this.ovSzLive > 0) ? this.ovSzLive : ov.size;
  }

  ovMenuX(ov: Overlay): number {
    const c: number = this.picX() + this.picW() * ov.xr;
    const x: number = c - 118;
    return x < 4 ? 4 : (x > this.pvW - 240 ? this.pvW - 240 : x);
  }

  ovMenuY(ov: Overlay): number {
    const top: number = this.picY() + this.picH() * ov.yr - this.ovHalfH(ov);
    const y: number = top - 48;
    if (y >= 4) {
      return y;
    }
    const y2: number = top + this.cvH(ov) + 8;
    return y2 > this.pvH - 44 ? 4 : y2;
  }

  /** 图层轨道块配色（仿图库：文字青绿、贴纸玫紫、画中画靛蓝） */
  ovBlockColor(kind: number): string {
    if (kind === 1) { return '#4EA598'; }
    if (kind === 2) { return '#B57AA8'; }
    return '#5E6BFF';
  }

  ovTabColor(kind: number): string {
    if (kind === 1) { return '#3D8C82'; }
    if (kind === 2) { return '#7E4F72'; }
    return '#4453CE';
  }

  /** 选中文字旋转手柄拖动 */
  ovRotStart(ov: Overlay): void {
    this.snapshot();
    this.ovRotId = ov.id;
    this.ovRot0 = ov.rot;
    this.ovRotLive = ov.rot;
  }

  ovRotMove(ov: Overlay, dx: number, dy: number): void {
    if (this.ovRotId !== ov.id) {
      return;
    }
    let a: number = this.ovRot0 + dx * 1.1;
    while (a > 180) { a -= 360; }
    while (a < -180) { a += 360; }
    this.ovRotLive = Math.round(a);
  }

  ovRotEnd(ov: Overlay): void {
    if (this.ovRotId !== ov.id) {
      return;
    }
    const idx: number = this.ovIdx(ov);
    const r: number = this.ovRotLive;
    this.ovRotId = -1;
    this.patchOv(idx, (o: Overlay) => {
      o.rot = r;
    });
  }

  ovRot(ov: Overlay): number {
    return (this.ovRotId === ov.id) ? this.ovRotLive : ov.rot;
  }

  /** 单帧导出：把播放头所在帧存到相册 */
  async exportFrame(): Promise<void> {
    if (!this.ready) {
      return;
    }
    try {
      const g: media.AVImageGenerator = await media.createAVImageGenerator();
      const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
      g.fdSrc = { fd: f.fd };
      const sw0: number = this.srcW > 0 ? this.srcW : 1920;
      const sh0: number = this.srcH > 0 ? this.srcH : 1080;
      const cap: number = Math.max(sw0, sh0) > 1920 ? 1920 / Math.max(sw0, sh0) : 1;
      const w: number = Math.max(2, Math.round(sw0 * cap));
      const h: number = Math.max(2, Math.round(sh0 * cap));
      const pm: image.PixelMap = await g.fetchFrameByTime(this.curMs * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, { width: w, height: h });
      const dir: string = AppStore.outputDir();
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/frame_' + Date.now() + '.jpg';
      const o: fs.File = fs.openSync(dst, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      const packer: image.ImagePacker = image.createImagePacker();
      const opt: image.PackingOption = { format: 'image/jpeg', quality: 95 };
      await packer.packToFile(pm, o.fd, opt);
      fs.closeSync(o);
      await packer.release();
      await g.release();
      fs.closeSync(f);
      const ok: number = await Exporter.saveToAlbum(dst, '映刻单帧_' + Date.now(), 'jpg', 'image');
      promptAction.showToast({ message: ok === 1 ? '单帧已保存到相册' : '单帧已生成，保存相册失败' });
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'exportFrame fail: ' + JSON.stringify(e));
      promptAction.showToast({ message: '单帧导出失败' });
    }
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
    let g: media.AVImageGenerator | null = null;
    let f: fs.File | null = null;
    try {
      g = await media.createAVImageGenerator();
      f = await fs.open(this.srcPath, fs.OpenMode.READ_ONLY);
      if (token !== this.thumbGen) {
        return;
      }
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
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'genThumbs failed');
    } finally {
      if (g !== null) {
        try {
          await g.release();
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'genThumbs release failed');
        }
      }
      if (f !== null) {
        try {
          await fs.close(f);
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'genThumbs close failed');
        }
      }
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
    }, 90);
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
      /* 输出尺寸须与源比例一致，否则帧会被压成一条或直接变黑 */
      const ar: number = this.srcW > 0 && this.srcH > 0 ? this.srcW / this.srcH : 16 / 9;
      const fw: number = 360;
      const fh: number = Math.max(2, Math.round(fw / ar));
      const pm: image.PixelMap = await g.fetchFrameByTime(this.curMs * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC, { width: fw, height: fh });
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
      pm.release();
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
      /* 剪辑：底部留出悬浮胶囊 88；变速/音量调板各占 82 */
      return 88 + ((this.speedOpen || this.volOpen) ? 82 : 0);
    }
    if (this.panel === 2) {
      /* 配乐：已有 BGM 时在面板内展开音乐音量滑杆 */
      return 88 + (this.bgmPath.length > 0 ? 96 : 0);
    }
    if (this.panel === 4) {
      /* 文字：胶囊留白 88 + 输入行（展开时 56）+ 样式条（选中文字时常驻 92） */
      return 88 + (this.txtOpen ? 56 : 0) + (this.selIsText() ? 92 : 0);
    }
    if (this.panel === 8) {
      /* 素材库：缩略条 82 + 胶囊留白 88 */
      return 88 + 82;
    }
    return 88;
  }

  /** 二级条内容是否横向溢出（需要右缘渐隐提示可横滑） */
  subScrollable(): boolean {
    const p: number = this.panel;
    return p === 5 || p === 7 || p === 8;
  }

  /** 二级页标题（显示在时间轴区域的面板顶部，剪映同位置） */
  panelTitle(): string {
    const m: string[] = ['', '剪辑', '配乐', '封面', '文字', '贴纸', '画中画', '滤镜', '素材库', '导出设置', '画幅'];
    return this.panel >= 0 && this.panel < m.length ? m[this.panel] : '';
  }

  /** 当前面板强调色：统一跟随应用主题主色 */
  panelColor(): string {
    return Theme.accent;
  }

  /** 面板 id → 坞项 kind */
  panelOf(kind: number): number {
    const m: number[] = [1, 2, 4, 5, 6, 7, 0, 10];
    return kind >= 0 && kind < m.length ? m[kind] : 0;
  }

  /** 坞项配置：按场景过滤（无片段时不出特效等），顺序即剪映底栏顺序 */
  dockEnts(): DockEnt[] {
    /* 完全参照鸿蒙图库：一级栏固定 剪辑 / 配乐 / 文字 / 画中画 / 画幅 */
    const out: DockEnt[] = [];
    out.push(new DockEnt(0, '剪辑'));
    out.push(new DockEnt(1, '配乐'));
    out.push(new DockEnt(2, '文字'));
    out.push(new DockEnt(4, '画中画'));
    out.push(new DockEnt(7, '画幅'));
    return out;
  }

  /** 根部坞项是否处于选中态（主界面默认选中「剪辑」，二级面板按所属栏目高亮） */
  dockOn(kind: number): boolean {
    return (this.panel === 0 && kind === 0) || (this.panel !== 0 && this.panelOf(kind) === this.panel);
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
    if (k !== 4) {
      this.txtStyle = false;
    }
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

  /** 时间轴基准刻度间距（zoom=1 时）：放大后不得比初始更密，否则视觉上像缩小 */
  tickMinGap(): number {
    const t: number = Math.max(1, this.totalMs());
    const pps0: number = this.totalMs() / 1000 * this.basePps() / t;
    const cand: number[] = [500, 1000, 2000, 3000, 5000, 10000, 15000, 30000, 60000, 120000, 300000, 600000];
    for (let i = 0; i < cand.length; i++) {
      if (cand[i] * pps0 >= 60) {
        const g: number = cand[i] * pps0;
        return g > 60 ? g : 60;
      }
    }
    return 60;
  }

  /** 刻度间隔：保证标签不拥挤，并且放大时刻度间距单调不小于初始间距 */
  tickStep(): number {
    const t: number = Math.max(1, this.totalMs());
    const pps: number = this.contentW() / t;
    const minGap: number = this.tickMinGap();
    const cand: number[] = [500, 1000, 2000, 3000, 5000, 10000, 15000, 30000, 60000, 120000, 300000, 600000];
    for (let i = 0; i < cand.length; i++) {
      if (cand[i] * pps >= minGap) {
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

  /** 放大后刻度标签加宽，容纳 00:00.5 这类半秒时间码 */
  tickLabelW(): number {
    return this.tickStep() < 1000 ? 58 : 44;
  }

  tickLabel(ms: number): string {
    const step: number = this.tickStep();
    if (step < 1000) {
      const sec: number = ms / 1000;
      const mm: number = Math.floor(sec / 60);
      const rem: number = sec - mm * 60;
      const rs: string = rem < 10 ? '0' + rem.toFixed(1) : rem.toFixed(1);
      return (mm < 10 ? '0' + mm : '' + mm) + ':' + rs;
    }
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

  /** 画中画：从图库选第二个视频，独立视频层，随主轨播放/暂停 */
  async addPip(): Promise<void> {
    if (!this.ready || this.srcPath.length === 0) {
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
      const uri: string = res.photoUris[0];
      const nm: string = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e0) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/pip_' + Date.now() + '_' + nm;
      const r: string = await Exporter.importTo(uri, dst);
      if (r.length === 0) {
        promptAction.showToast({ message: '导入画中画视频失败' });
        return;
      }
      this.addPipFile(r);
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'addPip failed %{public}s', JSON.stringify(e));
      promptAction.showToast({ message: '选择视频失败或已取消' });
    }
  }

  /** 把已导入的视频挂到画中画层（预览右上角小窗） */
  addPipFile(path: string): void {
    if (!this.ready || this.srcPath.length === 0) {
      return;
    }
    this.snapshot();
    const ov: Overlay = new Overlay(this.nextOvId++, 3, '画中画', 0, this.totalMs());
    ov.xr = 0.78;
    ov.yr = 0.26;
    const list: Overlay[] = this.overlays.slice(0);
    list.push(ov);
    this.overlays = list;
    this.selOv = list.length - 1;
    this.pipXr = ov.xr;
    this.pipYr = ov.yr;
    this.pipScale = 1;
    this.pipPath = path;
    const meta: MediaMeta | null = NativeTool.probe(path);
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
    promptAction.showToast({ message: '已添加画中画：双指缩放，拖动移动' });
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
    this.libReadyAt = Date.now() + 450;
    this.genLibThumbs();
  }

  /** 素材库首帧缩略（只在缺图时取，最多 12 个） */
  async genLibThumbs(): Promise<void> {
    const names: string[] = this.libFiles;
    let got: number = 0;
    let durGot: boolean = false;
    for (let i = 0; i < names.length && i < 12; i++) {
      const n: string = names[i];
      const full: string = AppStore.outputDir() + '/' + n;
      if (!this.libDur.has(n)) {
        try {
          const dm: MediaMeta | null = NativeTool.probe(full);
          if (dm !== null && dm.duration > 0) {
            this.libDur.set(n, Math.floor(dm.duration / 1000));
            durGot = true;
          }
        } catch (e) {
        }
      }
      if (this.libThumbs.has(n)) {
        continue;
      }
      try {
        const g: media.AVImageGenerator = await media.createAVImageGenerator();
        const f: fs.File = fs.openSync(full, fs.OpenMode.READ_ONLY);
        g.fdSrc = { fd: f.fd };
        const pm: image.PixelMap = await g.fetchFrameByTime(200000,
          media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, { width: 480, height: 270 });
        this.libThumbs.set(n, pm);
        this.libVer++;
        await g.release();
        fs.closeSync(f);
        got++;
      } catch (e) {
        hilog.warn(0x0000, 'shiyi', 'lib thumb fail');
      }
    }
    if (got > 0 || durGot) {
      this.libVer++;
    }
  }

  /** 素材库展示名：去掉导入时加的 lib_时间戳_ 前缀 */
  libTitle(n: string): string {
    let out: string = n;
    if (out.indexOf('lib_') === 0) {
      const k: number = out.indexOf('_', 4);
      if (k > 0 && k < out.length - 1) {
        out = out.substring(k + 1);
      }
    }
    const dot: number = out.lastIndexOf('.');
    if (dot > 0) {
      out = out.substring(0, dot);
    }
    return out;
  }

  /** 素材库时长文案 */
  libDurText(n: string): string {
    const ms: number | undefined = this.libDur.get(n);
    return ms !== undefined && ms > 0 ? Editor.tcShort(ms) : '--:--';
  }

  /** 素材库卡片副标题 */
  libSub(n: string): string {
    if (n === this.srcName) {
      return '时长 ' + this.libDurText(n) + ' · 当前素材';
    }
    return '时长 ' + this.libDurText(n) + ' · 点击换入';
  }

  /** 素材库卡片换入：轻触旧素材时直接替换并回到编辑页 */
  trySwitchLib(n: string): void {
    if (Date.now() < this.libReadyAt || n === this.srcName) {
      return;
    }
    this.switchSrc(n);
  }

  /** 删除素材库文件前确认（当前正在使用的素材不提供删除） */
  confirmDeleteLib(n: string): void {
    if (n === this.srcName) {
      promptAction.showToast({ message: '当前正在使用该素材' });
      return;
    }
    AlertDialog.show({
      title: '删除素材？',
      message: '将从素材库删除「' + this.libTitle(n) + '」，文件删除后无法恢复。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: '#FF6B6B',
        action: () => {
          this.deleteLib(n);
        }
      }
    });
  }

  private deleteLib(n: string): void {
    try {
      fs.unlinkSync(AppStore.outputDir() + '/' + n);
    } catch (e) {
      promptAction.showToast({ message: '删除失败，请稍后重试' });
      return;
    }
    const rest: string[] = this.libFiles.filter((x: string) => x !== n);
    this.libFiles = rest;
    this.libThumbs.delete(n);
    this.libDur.delete(n);
    this.libVer++;
    promptAction.showToast({ message: '已删除素材' });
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

  /* ---------------- 时间轴几何（居中播放头 + 左起时间线） ---------------- */

  /** 无固定轨道头（旧布局兼容字段） */
  tlHeadW(): number {
    return 0;
  }

  /** 时间线内容左右留白：左侧留半屏，让 0 秒对齐居中播放头；右侧给轨道末尾留位 */
  tlPadL(): number {
    const c: number = this.tlViewW() / 2;
    return c > 20 ? c : 20;
  }

  tlPadR(): number {
    /* 右侧同样留半屏，保证播到末尾时最后一帧也能滚到居中播放头下方 */
    const c: number = this.tlViewW() / 2;
    return c > 64 ? c : 64;
  }

  /** 时间线可视区宽 */
  tlViewW(): number {
    const w: number = this.trackW - this.tlHeadW();
    return w > 80 ? w : 80;
  }

  /** 基准每秒像素：短素材默认整段铺在可视区里，长素材保底 22vp/秒后横向滚动 */
  basePps(): number {
    const sec: number = Math.max(0.2, this.totalMs() / 1000);
    const fit: number = Math.max(160, this.tlViewW() - this.tlPadL() - this.tlPadR());
    let p: number = fit / sec;
    if (p > 84) {
      p = 84;
    }
    if (p < 22) {
      p = 22;
    }
    return p;
  }

  /** 初始缩放 = 1（相对 fit 基准），加载新素材 / 首次布局时重置 */
  initZoom(): number {
    return 1;
  }

  /** 时间轴缩放：dir > 0 拉长（放大），dir < 0 缩短 */
  zoomStep(dir: number): void {
    const now: number = Date.now();
    if (now - this.zoomTapAt < 140) {
      return;
    }
    this.zoomTapAt = now;
    const f: number = 2;
    let z: number = dir > 0 ? this.zoom * f : this.zoom / f;
    if (z < 0.5) {
      z = 0.5;
    }
    if (z > 8) {
      z = 8;
    }
    if (Math.abs(z - this.zoom) < 0.001) {
      return;
    }
    /* 暂停且手动滑动浏览过时间轴时，缩放应以当前视野中心的时间为锚点，
       而不是把时间轴强行拉回播放位置（否则看起来像点了按钮就回到起点）。
       播放中不固定锚点，每帧跟随实时播放位置，避免延迟回调把时间轴拉回旧位置导致跳帧 */
    let anchorMs: number = -1;
    if (!this.playing) {
      try {
        const off: number = this.sc.currentOffset().xOffset;
        const t: number = (off + this.phC() - this.tlPadL()) / this.scalePx();
        anchorMs = t < 0 ? 0 : (t > this.totalMs() ? this.totalMs() : t);
      } catch (e) {
      }
    }
    this.zoom = z;
    this.zoomLocked = true;
    this.syncScroll(anchorMs);
    if (this.zoomSyncTimer >= 0) {
      clearTimeout(this.zoomSyncTimer);
    }
    /* 等新宽度完成布局后再对齐一次；若已开始/正在播放则跟随实时播放位置 */
    this.zoomSyncTimer = setTimeout(() => {
      this.zoomSyncTimer = -1;
      this.syncScroll(this.playing ? -1 : anchorMs);
    }, 80);
  }

  useW(): number {
    return this.tlViewW();
  }

  contentW(): number {
    const w: number = this.totalMs() / 1000 * this.basePps() * this.zoom;
    return w > 40 ? w : 40;
  }

  tlFit(): boolean {
    return this.contentW() <= this.tlViewW() - this.tlPadL() - this.tlPadR() + 1;
  }

  /** 兼容旧字段：轨道头占位宽度 */
  tileW(): number {
    return this.tlHeadW();
  }

  padL(): number {
    return this.tlPadL();
  }

  /** 中轴播放头：固定在时间线可视区正中 */
  phC(): number {
    return this.tlViewW() / 2;
  }

  /** 播放头横坐标（固定中轴） */
  tlPhX(): number {
    return this.tlViewW() / 2;
  }

  /** 时间线最大横向滚动量 */
  tlMaxOff(): number {
    const total: number = this.tlPadL() + this.contentW() + this.tlPadR();
    const m: number = total - this.tlViewW();
    return m > 0 ? m : 0;
  }

  /** 覆盖行的左边界（旧逻辑兼容） */
  ovL(): number {
    const x: number = this.tlPadL() - this.tlOff;
    return x > 0 ? x : 0;
  }

  /** 覆盖行宽度（旧逻辑兼容） */
  ovWspan(): number {
    const cut: number = this.tlPadL() - this.tlOff;
    return this.contentW() + (cut < 0 ? -cut : 0);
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
    if (this.burnOutMs >= 0) {
      return this.burnOutMs;
    }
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

  /** 播放头固定在正中：滚动时间线让当前播放位置始终对准中轴 */
  syncScroll(anchorMs: number = -1): void {
    /* 全屏时时间轴 Scroll 不在树上，控制器未绑定，调用 currentOffset/scrollTo 会抛异常导致闪退 */
    if (this.full) {
      return;
    }
    try {
      const cur: number = this.sc.currentOffset().xOffset;
      let target: number = anchorMs >= 0 ? anchorMs * this.scalePx() : this.playX();
      if (target < 0) {
        target = 0;
      }
      const maxOff: number = this.tlMaxOff();
      if (target > maxOff) {
        target = maxOff;
      }
      this.tlOff = target;
      if (Math.abs(cur - target) < 1.5) {
        return;
      }
      this.progScrollUntil = Date.now() + 160;
      this.sc.scrollTo({ xOffset: target, yOffset: 0 });
    } catch (e) {
      // 时间轴尚未完成挂载/卸载时忽略这次滚动同步
    }
  }

  /** 横滑时间轴：让中轴播放头下的时间与滚动位置同步，避免视图与播放位置脱节 */
  applyTlCenter(preview: boolean, immediate: boolean = false): void {
    if (this.full || this.playing) {
      return;
    }
    try {
      const off: number = this.sc.currentOffset().xOffset;
      this.tlOff = off;
      let t: number = (off + this.phC() - this.tlPadL()) / this.scalePx();
      if (t < 0) {
        t = 0;
      }
      if (t > this.totalMs()) {
        t = this.totalMs();
      }
      const target: number = Math.round(t);
      if (Math.abs(target - this.playOutMs()) > 0.5) {
        this.seekOut(target, true, false);
      }
      if (preview) {
        this.seekVideo(this.curMs);
        /* 松手后的最终帧不再等节流定时器，立刻开始解码 */
        if (immediate && !this.vcPrepared && this.frameTimer >= 0) {
          clearTimeout(this.frameTimer);
          this.frameTick();
        }
      }
    } catch (e) {
    }
  }

  /** 手动滑动停止：对齐中轴时间并刷新预览帧 */
  onTlSettle(): void {
    try {
      const off: number = this.sc.currentOffset().xOffset;
      this.tlOff = off;
    } catch (e) {
    }
    if (this.scrubTimer >= 0) {
      clearTimeout(this.scrubTimer);
      this.scrubTimer = -1;
    }
    if (!this.playing && Date.now() >= this.progScrollUntil) {
      this.applyTlCenter(true, true);
    }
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

  /** 横滑只浏览时间线，不再改动当前时间（点击片段 / 拖播放头才定位） */
  scrubTick(): void {
    this.scrubTimer = -1;
    try {
      const off: number = this.sc.currentOffset().xOffset;
      this.scrubOff = off;
      if (Math.abs(off - this.tlOff) > 0.5) {
        this.tlOff = off;
      }
    } catch (e) {
    }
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
      this.fullPoke();
      return;
    }
    /* 播到片尾后再点播放：从头重播，而不是原地立刻停 */
    if (this.segs.length > 0 && this.playOutMs() >= this.totalMs() - 40) {
      this.seekOut(0);
    }
    /* 播放头停在空隙黑场里：从这段空隙继续走完，再接下段 */
    const gs: Seg = this.segs[this.sel];
    if (this.inGap && gs !== undefined && gs.gapBefore > 0) {
      this.playing = true;
      this.videoAlive = false;
      this.startPlayClock();
      this.enterGap(this.segOutStart(this.sel), gs.gapBefore, gs.startMs);
      this.fullPoke();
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
    this.fullPoke();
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
        this.fullPoke();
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
    return arr.join('|') + '#s' + Math.round(this.speedPct) + '#m' + (this.muted ? 1 : 0) + '#o' + this.encodeOvs();
  }

  /** 图层序列化（撤销/重做用） */
  encodeOvs(): string {
    const arr: string[] = [];
    for (let i = 0; i < this.overlays.length; i++) {
      const o: Overlay = this.overlays[i];
      arr.push([o.id, o.kind, o.startMs, o.endMs, o.xr, o.yr, o.size, o.color,
        o.outline ? 1 : 0, o.bgOn ? 1 : 0, encodeURIComponent(o.content), o.rot].join('~'));
    }
    return arr.join('|');
  }

  restore(raw: string): void {
    const list: Seg[] = [];
    let body: string = raw;
    let ovRaw: string = '';
    let hasOv: boolean = false;
    const op: number = body.indexOf('#o');
    if (op >= 0) {
      hasOv = true;
      ovRaw = body.substring(op + 2);
      body = body.substring(0, op);
    }
    const mp: number = body.indexOf('#m');
    if (mp >= 0) {
      this.muted = body.substring(mp + 2) === '1';
      body = body.substring(0, mp);
    }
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
    if (hasOv) {
      const olist: Overlay[] = [];
      let mx: number = 0;
      const parts: string[] = ovRaw.split('|');
      for (let i = 0; i < parts.length; i++) {
        const f: string[] = parts[i].split('~');
        if (f.length >= 11) {
          const ov: Overlay = new Overlay(Number(f[0]), Number(f[1]), decodeURIComponent(f[10]),
            Number(f[2]), Number(f[3]));
          ov.xr = Number(f[4]);
          ov.yr = Number(f[5]);
          ov.size = Number(f[6]);
          ov.color = f[7];
          ov.outline = f[8] === '1';
          ov.bgOn = f[9] === '1';
          ov.rot = f.length >= 12 ? Number(f[11]) : 0;
          if (ov.id > mx) {
            mx = ov.id;
          }
          olist.push(ov);
        }
      }
      this.overlays = olist;
      if (mx >= this.nextOvId) {
        this.nextOvId = mx + 1;
      }
      if (this.selOv >= olist.length) {
        this.selOv = olist.length - 1;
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
    a.gapBefore = s.gapBefore;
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
    if (list.length > 0) {
      list[0].gapBefore = 0;
    }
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
    list[0].gapBefore = 0;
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
          this.zoom = this.initZoom();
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
    this.outPath = '';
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
          let rgA: string = '';
          for (let i = 0; i < this.segs.length; i++) {
            const sg: Seg = this.segs[i];
            rgA += (i > 0 ? ';' : '') + Math.round(sg.startMs) + ',' + Math.round(sg.endMs);
          }
          const ra: string = await NativeTool.concatAudioExact(this.srcPath, aac, rgA, (p: number) => {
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

      /* 第四步半：烧录采集用的是预览窗像素，烧完再按所选清晰度补到目标分辨率 */
      /* 清晰度转码（原画直出跳过；选了固定画幅也跳过，末尾按画幅解码裁剪） */
      if (!this.origDirect && this.cropAr === 0) {
        const sz: number[] = this.targetSize();
        const q: string = dir + '/edit_' + stamp + '_' + this.qualityLabel() + '.mp4';
        const metaT: MediaMeta | null = NativeTool.probe(cur);
        const mw: number = metaT !== null && metaT.width > 0 ? metaT.width : sz[0];
        const mh: number = metaT !== null && metaT.height > 0 ? metaT.height : sz[1];
        if (sz[0] > mw || sz[1] > mh) {
          /* 目标档位大于当前帧尺寸（烧录成片/低清源升档）：系统转码器不支持放大，走自研解码缩放编码 */
          this.msg = '缩放 ' + this.qualityLabel() + '…';
          const hasSa: boolean = metaT !== null && metaT.hasAudio && !this.muted && !this.hasGap();
          const scOut: string = dir + '/edit_' + stamp + '_sc.mp4';
          const r2: string = await NativeTool.scaleVideo(cur, scOut, sz[0], sz[1], this.outBitrate(),
            (p: number) => {
              this.prog = 45 + p * 0.38;
              this.msg = '缩放 ' + this.qualityLabel() + ' ' + Math.round(p) + '%';
            });
          if (r2 === 'cancelled') {
            this.msg = '已取消导出';
            this.busy = false;
            return;
          }
          if (r2.length > 0) {
            throw new Error('缩放失败：' + r2);
          }
          if (hasSa) {
            this.msg = '合回原音…';
            const aac2: string = dir + '/edit_' + stamp + '_sa.m4a';
            const ra2: string = await NativeTool.remuxAudio(cur, aac2, (p: number) => {
              this.prog = 84 + p * 0.04;
            });
            if (ra2.length > 0) {
              throw new Error('提取音轨失败：' + ra2);
            }
            const rm2: string = await NativeTool.merge(scOut, aac2, q, (p: number) => {
              this.prog = 88 + p * 0.08;
            });
            if (rm2.length > 0) {
              throw new Error('音画合流失败：' + rm2);
            }
            cur = q;
          } else {
            cur = scOut;
          }
        } else {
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
            this.speedPct, this.bgmFadeIn * 1000, this.bgmFadeOut * 1000, (p: number) => {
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
      promptAction.showToast({ message: '导出完成，正在保存到相册' });
      this.autoSaveOut();
    } catch (e) {
      let em: string = '';
      if (e instanceof Error) {
        em = (e as Error).message;
      } else {
        em = '' + e;
      }
      hilog.error(0x0000, 'shiyi', 'export fail raw: ' + em);
      if (em.indexOf('create encoder') >= 0 || (em.indexOf('编码器启动失败') >= 0 && em.indexOf('AAC 编码器启动失败(') < 0)) {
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
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e0) {
        fs.mkdirSync(dir, true);
      }
      const dst: string = dir + '/lib_' + Date.now() + '_' + nm;
      const r: string = await Exporter.importTo(uri, dst);
      if (r.length > 0) {
        this.load(r, nm);
        this.pSet(0);
        this.panelRefresh();
        promptAction.showToast({ message: '已导入 ' + nm });
      }
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'pickClip failed %{public}s', JSON.stringify(e));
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
      const bdir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(bdir)) {
          fs.mkdirSync(bdir, true);
        }
      } catch (e0) {
        fs.mkdirSync(bdir, true);
      }
      const dst: string = bdir + '/bgm_' + Date.now() + '_' + name;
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
                     cx: number, cy: number, rowFull: number): Promise<boolean> {
    try {
      await this.grabSig(full);
      this.cropFrame(dst, full, cw, ch, cx, cy, rowFull);
      return true;
    } catch (e) {
      return false;
    }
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
    const prevSelOv: number = this.selOv;
    const prevSelOn: boolean = this.selOn;
    try {
      /* 时间轴（单段/多段统一）：走「连续播放采集」——按段连续 1x 播放，边播边抓，
         抓多少帧就用实际采样率作为输出帧率，画面顺、总耗时≈素材时长 */
      {
        const segN: number = this.segs.length;
        const prevSel: number = this.selOv;
        this.burning = true;
        this.burnOutMs = 0;
        this.burnMuted = true;
        /* 采集前取消图层选中与片段选中，避免选中框（品红描边）被烧进画面 */
        this.selOv = -1;
        this.selOn = false;
        this.inGap = false;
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
        let missCnt: number = 0;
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
              this.burnOutMs = gt;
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
            /* 输出时间按累计段长 + 本段已播墙钟计算：重复/分割段共享源时间，curMs 无法区分 */
            const g: number = Math.min(total, acc + el);
            this.burnOutMs = g;
            const tsn: number = Date.now();
            const grabbed: boolean = await this.snapPicFrame(frame, fullBuf, cw, ch, cx, cy, stride);
            dSnap += Date.now() - tsn;
            if (!grabbed) {
              /* 单帧快照偶发失败时跳过这一帧继续采集，避免整次导出直接失败 */
              missCnt++;
              if (missCnt > 40) {
                throw new Error('取帧连续失败，请重试导出');
              }
              await this.uiSleep(30);
              continue;
            }
            missCnt = 0;
            const tpu: number = Date.now();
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
        this.burnOutMs = -1;
        this.selOv = prevSel;
        this.selOn = prevSelOn;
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
      this.burning = false;
      this.burnMuted = false;
      this.burnOutMs = -1;
      this.inGap = false;
      this.selOn = prevSelOn;
      this.selOv = prevSelOv;
      NativeTool.encAbort();
      throw e as Error;
    }
  }

  /** 导出成功后自动存进系统相册（系统弹一次确认）；取消则由悬浮条上的按钮重试 */
  async autoSaveOut(): Promise<void> {
    if (this.outPath.length === 0) {
      return;
    }
    const base: string = this.srcName.replace(/\.\w+$/, '');
    const name: string = '映刻_' + (base.length > 0 ? base : '视频') + '_' + Date.now();
    try {
      const ok: number = await Exporter.saveToAlbum(this.outPath, name, 'mp4', 'video');
      if (ok > 0) {
        this.msg = this.msg + '\n已保存到系统相册';
      } else {
        this.msg = this.msg + '\n未保存到相册，可点下方「保存到相册」';
      }
    } catch (e) {
      const er = e as Error;
      this.msg = this.msg + '\n保存到相册失败：' + (er.message !== undefined ? er.message : '未知错误');
    }
  }

  async saveOut(): Promise<void> {
    if (this.outPath.length === 0) {
      return;
    }
    const base: string = this.srcName.replace(/\.\w+$/, '');
    const name: string = '映刻_' + (base.length > 0 ? base : '视频') + '_' + Date.now();
    try {
      const ok: number = await Exporter.saveToAlbum(this.outPath, name, 'mp4', 'video');
      if (ok > 0) {
        promptAction.showToast({ message: '已保存到系统相册' });
        if (this.msg.indexOf('已保存到系统相册') < 0) {
          this.msg = this.msg + '\n已保存到系统相册';
        }
      }
    } catch (e) {
      const er = e as Error;
      promptAction.showToast({ message: '保存失败：' + (er.message !== undefined ? er.message : '未知错误') });
    }
  }

  /* ---------------- 界面 ---------------- */

  private fullScrubWasPlaying: boolean = false;

  aboutToDisappear(): void {
    this.clearFullUiTimer();
    if (this.scrubTimer >= 0) {
      clearTimeout(this.scrubTimer);
      this.scrubTimer = -1;
    }
    if (this.zoomSyncTimer >= 0) {
      clearTimeout(this.zoomSyncTimer);
      this.zoomSyncTimer = -1;
    }
    if (this.full) {
      this.applyWindowFull(false);
    }
  }

  /** 清掉全屏控件自动隐藏定时器 */
  private clearFullUiTimer(): void {
    if (this.fullUiTimer >= 0) {
      clearTimeout(this.fullUiTimer);
      this.fullUiTimer = -1;
    }
  }

  /** 全屏控件：操作时唤出；正在播放且未拖动进度时 2.5 秒后淡出 */
  private fullPoke(): void {
    if (!this.full) {
      return;
    }
    this.fullUi = true;
    this.clearFullUiTimer();
    if (this.playing && !this.fullHold) {
      this.fullUiTimer = setTimeout(() => {
        this.fullUiTimer = -1;
        if (this.full && this.playing && !this.fullHold) {
          this.fullUi = false;
        }
      }, 2500);
    }
  }

  /** 全屏窗口：隐藏/恢复系统栏，全屏固定横屏预览，退出回竖屏 */
  applyWindowFull(on: boolean): void {
    try {
      const ctx = getContext(this) as Context;
      window.getLastWindow(ctx).then((w: window.Window) => {
        w.setWindowSystemBarEnable(on ? [] : ['status', 'navigation']).catch(() => {});
        w.setPreferredOrientation(on ? window.Orientation.LANDSCAPE : window.Orientation.PORTRAIT).catch(() => {});
      }).catch(() => {});
    } catch (e) {
    }
  }

  private fullBarRatio(): number {
    const total: number = this.totalMs();
    if (total <= 0) {
      return 0;
    }
    const r: number = this.playOutMs() / total;
    return r < 0 ? 0 : (r > 1 ? 1 : r);
  }

  private fullBarPoint(e: TouchEvent): void {
    const total: number = this.totalMs();
    if (this.fullBarW <= 0 || total <= 0 || e.touches.length === 0) {
      return;
    }
    const x: number = e.touches[0].x;
    const f: number = x < 0 ? 0 : (x > this.fullBarW ? 1 : x / this.fullBarW);
    this.seekOut(Math.round(f * total), true);
  }

  /** 全屏进度条：按下即定位并暂停，拖动跟随，松手时若原本在播放则续播 */
  private fullBarTouch(e: TouchEvent): void {
    if (e.type === TouchType.Down) {
      this.fullHold = true;
      this.fullUi = true;
      this.clearFullUiTimer();
      this.fullScrubWasPlaying = this.playing;
      if (this.playing) {
        this.stopPlay();
      }
      this.fullBarPoint(e);
    } else if (e.type === TouchType.Move) {
      this.fullBarPoint(e);
    } else if (e.type === TouchType.Up) {
      this.fullHold = false;
      if (this.fullScrubWasPlaying) {
        this.fullScrubWasPlaying = false;
        this.togglePlay();
      } else {
        this.fullPoke();
      }
    } else if (e.type === TouchType.Cancel) {
      this.fullHold = false;
      this.fullScrubWasPlaying = false;
      this.fullPoke();
    }
  }

  /** 进入全屏预览：撑满预览区、隐藏系统栏并固定横屏 */
  enterFull(): void {
    if (this.srcPath.length === 0) {
      return;
    }
    this.full = true;
    this.fullUi = true;
    this.fullHold = false;
    this.applyWindowFull(true);
    this.seekOut(this.playOutMs(), true);
    this.fullPoke();
  }

  /** 退出全屏预览：恢复上下工具区和系统栏，并回同步播放位置 */
  exitFull(): void {
    this.clearFullUiTimer();
    this.fullHold = false;
    this.fullUi = true;
    this.full = false;
    this.applyWindowFull(false);
    /* 退出全屏瞬间时间轴刚重新挂载，不做滚动同步，避免控制器未绑定抛错 */
    this.seekOut(this.playOutMs(), true);
  }

  /** 系统返回键：全屏时先退全屏，不直接退出编辑器 */
  onBackPress(): boolean {
    if (this.full) {
      this.exitFull();
      return true;
    }
    return false;
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
    Column() {
      /* 状态栏占位：沉浸全屏下顶栏会被系统状态栏压住，导出按钮点不到 */
      if (!this.full) {
        Row().width('100%').height(this.statusH > 0 ? this.statusH : 36)
      }
      /* 顶栏（仿图库）：返回 / 撤销 重做 胶片卷 保存 */
      if (!this.full) {
        Row({ space: 9 }) {
          /* 返回：圆形灰底 + 细 chevron */
          Stack({ alignContent: Alignment.Center }) {
            Row()
              .width(11)
              .height(2.4)
              .borderRadius(1.2)
              .backgroundColor(Skin.text)
              .rotate({ angle: -45 })
              .translate({ x: 0, y: -3.4 })
            Row()
              .width(11)
              .height(2.4)
              .borderRadius(1.2)
              .backgroundColor(Skin.text)
              .rotate({ angle: 45 })
              .translate({ x: 0, y: 3.4 })
          }
          .width(43)
          .height(43)
          .borderRadius(21.5)
          .backgroundColor(Skin.card2)
          .onClick(() => {
            this.stopPlay();
            router.back();
          })

          /* 空态顶栏收敛：只留返回 + 居中标题，选完视频再出现撤销、清晰度和导出 */
          if (this.srcPath.length > 0) {
            Blank()
            Row({ space: 9 }) {
              Stack({ alignContent: Alignment.Center }) {
                Image(this.icRes('undo'))
                  .width(24)
                  .height(24)
                  .objectFit(ImageFit.Contain)
                  .fillColor(this.history.length > 0 ? Skin.text : Skin.dim)
              }
              .width(43)
              .height(43)
              .borderRadius(21.5)
              .backgroundColor(Skin.card2)
              .onClick(() => {
                if (this.srcPath.length === 0 || this.history.length === 0) {
                  return;
                }
                this.undo();
              })

              Stack({ alignContent: Alignment.Center }) {
                Image(this.icRes('redo'))
                  .width(24)
                  .height(24)
                  .objectFit(ImageFit.Contain)
                  .fillColor(this.redoList.length > 0 ? Skin.text : Skin.dim)
              }
              .width(43)
              .height(43)
              .borderRadius(21.5)
              .backgroundColor(Skin.card2)
              .onClick(() => {
                if (this.srcPath.length === 0 || this.redoList.length === 0) {
                  return;
                }
                this.redo();
              })

            /* 清晰度胶囊：直接显示当前档位，点开导出设置并展开分辨率档位 */
            Row({ space: 5 }) {
              Column({ space: 1 }) {
                Text('参数设定')
                  .fontSize(9)
                  .fontColor(Skin.sub)
                  .textAlign(TextAlign.Center)
                  .width('100%')
                Text(this.qualityLabel())
                  .fontSize(13.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Skin.text)
                  .textAlign(TextAlign.Center)
                  .width('100%')
              }
              .alignItems(HorizontalAlign.Center)
              .width(46)

              Text('\u2304')
                .fontSize(13)
                .fontColor(this.panel === 9 ? Theme.accent : Skin.sub)
                .margin({ top: 7 })
            }
            .height(43)
            .padding({ left: 12, right: 12 })
            .borderRadius(21.5)
            .backgroundColor(this.panel === 9 ? Theme.soft('24') : Skin.card2)
            .border({ width: 1, color: this.panel === 9 ? Theme.accent : '#00000000' })
            .onClick(() => {
              if (this.srcPath.length === 0) {
                return;
              }
              if (this.panel === 9) {
                this.expRow = -1;
                this.pSet(0);
              } else {
                this.expRow = 0;
                this.pSet(9);
              }
            })

            /* 导出主按钮：主题绿胶囊 + 白底深字，含义一眼可见 */
            Row({ space: 6 }) {
              if (this.busy) {
                LoadingProgress()
                  .width(15)
                  .height(15)
                  .color(Theme.onAccent)
              }
              Text(this.busy ? '导出中' : '导出')
                .fontSize(15)
                .fontWeight(FontWeight.Bold)
                .fontColor(Theme.onAccent)
            }
            .height(43)
            .padding({ left: 18, right: 18 })
            .borderRadius(21.5)
            .backgroundColor(Theme.accent)
            .onClick(() => {
                if (this.srcPath.length === 0) {
                  return;
                }
                this.doExport();
              })
            }
          } else {
            Text('剪辑')
              .fontSize(17)
              .fontWeight(FontWeight.Medium)
              .fontColor(Skin.text)
              .textAlign(TextAlign.Center)
              .layoutWeight(1)
            Row().width(43)
          }
        }
        .width('100%')
        .height(58)
        .padding({ left: 17, right: 17 })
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
                .objectFit(this.pvRotOn() ? ImageFit.Fill : ((this.cropAr > 0 && !this.cropView()) ? ImageFit.Cover : ImageFit.Contain))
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
              .objectFit(this.pvRotOn() ? ImageFit.Fill : ((this.cropAr > 0 && !this.cropView()) ? ImageFit.Cover : ImageFit.Contain))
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
            Column({ space: 9 }) {
              Stack({ alignContent: Alignment.Center }) {
                this.icColor('plus', 30, Theme.onAccent)
              }
              .width(68)
              .height(68)
              .borderRadius(34)
              .backgroundColor(Theme.accent)
              .shadow({ radius: 18, color: Theme.tint('40'), offsetX: 0, offsetY: 6 })

              Text('添加视频')
                .fontSize(20)
                .fontWeight(FontWeight.Medium)
                .fontColor(Skin.text)
                .margin({ top: 4 })
              Text('从图库或文件选择一段视频开始剪辑')
                .fontSize(12)
                .fontColor(Skin.sub)
            }
            .width('100%')
            .height('100%')
            .justifyContent(FlexAlign.Center)
            .backgroundColor(Skin.card)
            .borderRadius(12)
            .border({ width: 1, color: Theme.hairline })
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
        .backgroundColor('#00000000')
        .borderRadius(0)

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

        /* 画幅裁切遮罩：框外压暗 + 白色取景框 + 比例角标（设计稿 1:1） */
        if (this.cropView()) {
          Row()
            .width(this.picX())
            .height(this.pvH)
            .backgroundColor('#B0000000')
            .position({ x: 0, y: 0 })
            .hitTestBehavior(HitTestMode.None)
          Row()
            .width(Math.max(0, this.pvW - this.picX() - this.picW()))
            .height(this.pvH)
            .backgroundColor('#B0000000')
            .position({ x: this.picX() + this.picW(), y: 0 })
            .hitTestBehavior(HitTestMode.None)
          Row()
            .width(this.picW())
            .height(this.picY())
            .backgroundColor('#B0000000')
            .position({ x: this.picX(), y: 0 })
            .hitTestBehavior(HitTestMode.None)
          Row()
            .width(this.picW())
            .height(Math.max(0, this.pvH - this.picY() - this.picH()))
            .backgroundColor('#B0000000')
            .position({ x: this.picX(), y: this.picY() + this.picH() })
            .hitTestBehavior(HitTestMode.None)
          Row()
            .width(this.picW())
            .height(this.picH())
            .border({ width: 2, color: '#FFFFFF' })
            .position({ x: this.picX(), y: this.picY() })
            .hitTestBehavior(HitTestMode.None)
          Text(this.cropArLabel())
            .fontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Skin.text)
            .width(52)
            .height(26)
            .textAlign(TextAlign.Center)
            .borderRadius(13)
            .backgroundColor('#8A1A1A1C')
            .position({ x: this.picX() + this.picW() / 2 - 26, y: this.picY() + 10 })
            .hitTestBehavior(HitTestMode.None)
        }

        /* 文本 / 贴纸 / 画中画 叠加层 */
        Stack({ alignContent: Alignment.TopStart }) {
          ForEach(this.overlays, (ov: Overlay, i: number) => {
            if (this.ovActive(ov)) {
              Stack({ alignContent: Alignment.Center }) {
                if (ov.kind === 1) {
                  Text(ov.content)
                    .fontSize(this.ovSize(ov))
                    .fontColor(ov.color)
                    .fontWeight(FontWeight.Medium)
                    .rotate({ angle: this.ovRot(ov), centerX: '50%', centerY: '50%' })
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
                      .border({ width: 2, color: '#FFFFFF' })
                      .borderRadius(3)
                    if (this.panel === 6 || i === this.selOv) {
                      Circle().width(9).height(9).fill('#FFFFFF').stroke(Skin.card).strokeWidth(1).position({ x: -4.5, y: -4.5 })
                      Circle().width(9).height(9).fill('#FFFFFF').stroke(Skin.card).strokeWidth(1).position({ x: -4.5, y: this.cvH(ov) - 4.5 })
                      Circle().width(9).height(9).fill('#FFFFFF').stroke(Skin.card).strokeWidth(1).position({ x: this.cvW(ov) - 4.5, y: this.cvH(ov) - 4.5 })
                      /* 右上角关闭按钮：一键移除该画中画 */
                      Stack({ alignContent: Alignment.Center }) {
                        Text('×')
                          .fontSize(15)
                          .fontWeight(FontWeight.Bold)
                          .fontColor('#1B1B1D')
                          .margin({ bottom: 1.5 })
                      }
                      .width(22)
                      .height(22)
                      .borderRadius(11)
                      .backgroundColor('#FFFFFF')
                      .shadow({ radius: 4, color: '#44000000', offsetX: 0, offsetY: 1 })
                      .position({ x: this.cvW(ov) - 24, y: 4 })
                      .zIndex(6)
                      .onClick(() => {
                        this.selOv = i;
                        this.delOverlay();
                      })
                    }
                  }
                  .width('100%')
                  .height('100%')
                }
                /* 图库式选中框：四角圆点，拖拽缩放字号 */
                if (i === this.selOv && ov.kind === 1) {
                  Circle()
                    .width(12)
                    .height(12)
                    .fill('#FFFFFF')
                    .stroke(Theme.onAccent)
                    .strokeWidth(1.5)
                    .position({ x: -6, y: -6 })
                    .gesture(PanGesture({ fingers: 1, distance: 2 })
                      .onActionStart(() => {
                        this.ovScaleStart(ov);
                      })
                      .onActionUpdate((e: GestureEvent) => {
                        this.ovScaleMove(ov, -1, -1, e.offsetX, e.offsetY);
                      })
                      .onActionEnd(() => {
                        this.ovScaleEnd(ov);
                      }))
                  Circle()
                    .width(12)
                    .height(12)
                    .fill('#FFFFFF')
                    .stroke(Theme.onAccent)
                    .strokeWidth(1.5)
                    .position({ x: this.cvW(ov) - 6, y: -6 })
                    .gesture(PanGesture({ fingers: 1, distance: 2 })
                      .onActionStart(() => {
                        this.ovScaleStart(ov);
                      })
                      .onActionUpdate((e: GestureEvent) => {
                        this.ovScaleMove(ov, 1, -1, e.offsetX, e.offsetY);
                      })
                      .onActionEnd(() => {
                        this.ovScaleEnd(ov);
                      }))
                  Circle()
                    .width(12)
                    .height(12)
                    .fill('#FFFFFF')
                    .stroke(Theme.onAccent)
                    .strokeWidth(1.5)
                    .position({ x: -6, y: this.cvH(ov) - 6 })
                    .gesture(PanGesture({ fingers: 1, distance: 2 })
                      .onActionStart(() => {
                        this.ovScaleStart(ov);
                      })
                      .onActionUpdate((e: GestureEvent) => {
                        this.ovScaleMove(ov, -1, 1, e.offsetX, e.offsetY);
                      })
                      .onActionEnd(() => {
                        this.ovScaleEnd(ov);
                      }))
                  Circle()
                    .width(12)
                    .height(12)
                    .fill('#FFFFFF')
                    .stroke(Theme.onAccent)
                    .strokeWidth(1.5)
                    .position({ x: this.cvW(ov) - 6, y: this.cvH(ov) - 6 })
                    .gesture(PanGesture({ fingers: 1, distance: 2 })
                      .onActionStart(() => {
                        this.ovScaleStart(ov);
                      })
                      .onActionUpdate((e: GestureEvent) => {
                        this.ovScaleMove(ov, 1, 1, e.offsetX, e.offsetY);
                      })
                      .onActionEnd(() => {
                        this.ovScaleEnd(ov);
                      }))
                  /* 图库旋转手柄：右侧短连线 + 白色圆钮，横向拖动旋转文字 */
                  Row()
                    .width(16)
                    .height(1.5)
                    .backgroundColor('#FFFFFF')
                    .position({ x: this.cvW(ov) + 2, y: this.cvH(ov) / 2 - 0.75 })
                  Stack({ alignContent: Alignment.Center }) {
                    Text('↻')
                      .fontSize(17)
                      .fontColor('#1B1B1D')
                      .fontWeight(FontWeight.Medium)
                  }
                  .width(28)
                  .height(28)
                  .borderRadius(14)
                  .backgroundColor('#FFFFFF')
                  .shadow({ radius: 6, color: '#33000000', offsetX: 0, offsetY: 2 })
                  .position({ x: this.cvW(ov) + 14, y: this.cvH(ov) / 2 - 14 })
                  .gesture(PanGesture({ fingers: 1, distance: 2 })
                    .onActionStart(() => {
                      this.ovRotStart(ov);
                    })
                    .onActionUpdate((e: GestureEvent) => {
                      this.ovRotMove(ov, e.offsetX, e.offsetY);
                    })
                    .onActionEnd(() => {
                      this.ovRotEnd(ov);
                    }))
                }
              }
              .width(this.cvW(ov))
              .height(this.cvH(ov))
              .border({
                width: (i === this.selOv && ov.kind !== 3) ? 1.5 : 0,
                color: (i === this.selOv && ov.kind === 1) ? '#FFFFFF' : Theme.tint('66'),
                style: BorderStyle.Dashed
              })
              .borderRadius(6)
              .backgroundColor((i === this.selOv && ov.kind !== 1 && ov.kind !== 3) ? '#11FE2C55' : '#00000000')
              .position({
                x: this.picX() + this.picW() * (i === this.dragOvIdx ? this.dragPx : ov.xr) - this.ovHalfW(ov),
                y: this.picY() + this.picH() * (i === this.dragOvIdx ? this.dragPy : ov.yr) - this.ovHalfH(ov)
              })
            }
          }, (ov: Overlay) => 'o' + ov.id + '_' + ov.content + '_' + ov.startMs + '_' + ov.endMs +
            '_' + ov.size + '_' + ov.color + '_' + ov.xr + '_' + ov.yr +
            '_' + ov.outline + '_' + ov.bgOn + '_' + (ov.pm !== undefined ? 1 : 0))
          /* 输入即上屏：尚未提交时把输入内容实时画在预览底部 */
          if (this.panel === 4 && this.txtOpen && !this.selIsText() && this.txtDraft.trim().length > 0) {
            Row() {
              Text(this.txtDraft)
                .fontSize(lastTxtSize)
                .fontColor(lastTxtColor)
                .fontWeight(FontWeight.Medium)
                .textAlign(TextAlign.Center)
                .maxLines(3)
                .textShadow(lastTxtOutline
                  ? { radius: 4, color: '#E6000000', offsetX: 0, offsetY: 0 }
                  : { radius: 3, color: '#66000000', offsetX: 0, offsetY: 2 })
                .padding(lastTxtBgOn ? 4 : 0)
                .backgroundColor(lastTxtBgOn ? '#73000000' : '#00000000')
                .borderRadius(lastTxtBgOn ? 4 : 0)
            }
            .width(this.picW())
            .position({ x: this.picX(), y: this.picY() + this.picH() * 0.5 - 16 })
            .justifyContent(FlexAlign.Center)
            .hitTestBehavior(HitTestMode.None)
          }
          /* 图库式浮动菜单：选中文字后贴在框上方 删除/复制/编辑/样式 */
          if (this.selOv >= 0 && this.selOv < this.overlays.length &&
            this.overlays[this.selOv].kind === 1 && this.ovActive(this.overlays[this.selOv])) {
            this.ovFloatMenu(this.overlays[this.selOv])
          }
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
                if (this.full) {
                  /* 全屏：控件隐藏时先唤出；播放中再点一下暂停；暂停时保持控件可见 */
                  if (!this.fullUi) {
                    this.fullPoke();
                    return;
                  }
                  if (this.playing) {
                    this.togglePlay();
                    return;
                  }
                  this.fullPoke();
                  return;
                }
                if (this.panel === 0) {
                  this.togglePlay();
                }
              }),
            /* 画中画：预览上双指捏合缩放，替代底栏加减按钮 */
            PinchGesture({ fingers: 2, distance: 2 })
              .onActionStart(() => {
                this.pinchPip0 = this.pipScale;
              })
              .onActionUpdate((e: GestureEvent) => {
                if (this.pipLive()) {
                  const ns: number = this.pinchPip0 * e.scale;
                  this.pipScale = ns < 0.4 ? 0.4 : (ns > 2.2 ? 2.2 : ns);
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

        /* 封面入口：收在预览左上角的小胶囊里，点开才进封面面板，不占时间轴 */
        if (!this.full && this.srcPath.length > 0 && this.panel !== 3) {
          Row({ space: 4 }) {
            if (this.coverPath.length > 0) {
              Image(this.fileUri(this.coverPath))
                .width(22)
                .height(22)
                .objectFit(ImageFit.Cover)
                .borderRadius(4)
                .draggable(false)
            } else if (this.thumbVer >= 0 && this.posterPm() !== undefined) {
              Image(this.posterPm())
                .width(22)
                .height(22)
                .objectFit(ImageFit.Cover)
                .borderRadius(4)
                .draggable(false)
            } else {
              Row().width(22).height(22).borderRadius(4).backgroundColor(Skin.card2)
            }
            Text('封面')
              .fontSize(11)
              .fontColor('#FFFFFF')
          }
          .padding({ left: 4, right: 8, top: 4, bottom: 4 })
          .borderRadius(13)
          .backgroundColor('#66000000')
          .position({ x: 8, y: 8 })
          .onClick(() => {
            this.pSet(3);
            this.panelRefresh();
          })
        }

        if (this.full) {
          Row({ space: 5 }) {
            Text('×')
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.onAccent)
            Text('退出全屏')
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.onAccent)
          }
          .padding({ left: 13, right: 15, top: 8, bottom: 8 })
          .margin({ right: 16, top: 20 })
          .borderRadius(18)
          .backgroundColor(Theme.accent)
          .shadow({ radius: 12, color: '#66000000', offsetX: 0, offsetY: 4 })
          .opacity(this.fullUi ? 1 : 0)
          .hitTestBehavior(this.fullUi ? HitTestMode.Default : HitTestMode.None)
          .animation({ duration: 180, curve: Curve.EaseOut })
          .onClick(() => {
            this.exitFull();
          })
        }

        /* 全屏进度条：当前时间 / 总时长，点击或拖动定位，播放中松手续播 */
        if (this.full && this.srcPath.length > 0) {
          Column({ space: 2 }) {
            Row() {
              Text(Editor.tcShort(this.playOutMs()))
                .fontSize(13)
                .fontWeight(FontWeight.Medium)
                .fontColor('#FFFFFF')
                .fontFeature("'tnum' 1")
              Blank()
              Text(Editor.tcShort(this.totalMs()))
                .fontSize(12)
                .fontColor('#B3FFFFFF')
                .fontFeature("'tnum' 1")
            }
            .width('100%')

            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(3)
                .borderRadius(1.5)
                .backgroundColor('#4DFFFFFF')
              Row()
                .width(this.fullBarW * this.fullBarRatio())
                .height(3)
                .borderRadius(1.5)
                .backgroundColor('#FFFFFF')
              Circle()
                .width(12)
                .height(12)
                .fill('#FFFFFF')
                .shadow({ radius: 4, color: '#55000000', offsetX: 0, offsetY: 1 })
                .position({ x: this.fullBarW * this.fullBarRatio() - 6, y: 6 })
            }
            .width('100%')
            .height(24)
            .onAreaChange((o: Area, n: Area) => {
              const w: number = Number(n.width);
              if (w > 0) {
                this.fullBarW = w;
              }
            })
            .onTouch((e: TouchEvent) => {
              this.fullBarTouch(e);
            })
          }
          .width(this.pvW - 56)
          .padding({ left: 16, right: 16, top: 8, bottom: 4 })
          .borderRadius(16)
          .backgroundColor('#99000000')
          .border({ width: 1, color: '#1FFFFFFF' })
          .position({ x: 28, y: this.pvH - 180 })
          .opacity(this.fullUi ? 1 : 0)
          .hitTestBehavior(this.fullUi ? HitTestMode.Default : HitTestMode.None)
          .animation({ duration: 180, curve: Curve.EaseOut })
        }

        /* 全屏预览：底部常驻播放/暂停胶囊，避免只隐藏工具栏后无法控制播放 */
        if (this.full && this.srcPath.length > 0) {
          Row({ space: 6 }) {
            if (this.playing) {
              Image($r('app.media.ei_pause'))
                .width(22)
                .height(22)
                .objectFit(ImageFit.Contain)
                .fillColor(Theme.onAccent)
            } else {
              Image($r('app.media.ei_play'))
                .width(22)
                .height(22)
                .objectFit(ImageFit.Contain)
                .fillColor(Theme.onAccent)
            }
            Text(this.playing ? '暂停' : '播放')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.onAccent)
          }
          .width(112)
          .height(44)
          .justifyContent(FlexAlign.Center)
          .borderRadius(22)
          .backgroundColor(Theme.accent)
          .shadow({ radius: 12, color: '#66000000', offsetX: 0, offsetY: 4 })
          .position({ x: this.pvW / 2 - 56, y: this.pvH - 112 })
          .opacity(this.fullUi ? 1 : 0)
          .hitTestBehavior(this.fullUi ? HitTestMode.Default : HitTestMode.None)
          .animation({ duration: 180, curve: Curve.EaseOut })
          .onClick(() => {
            this.togglePlay();
          })
        }

        }
      .width('100%')
      .height('100%')
      .backgroundColor('#00000000')
      .borderRadius(this.full ? 0 : 6)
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
      .width(this.full ? '100%' : 340)
      .height(this.full ? '100%' : 192)
      .margin(this.full ? { top: 0, bottom: 0 } : { top: 6, bottom: 8 })
      .animation({ duration: 220, curve: Curve.FastOutSlowIn })
      .padding(0)
      .justifyContent(FlexAlign.Start)

      /* 播放行：左 时间码 / 中 主题强调色播放圆钮 / 右 预览圆钮（全屏）；空态同样显示但置灰 */
      if (!this.full) {
        Row() {
          Row({ space: 2 }) {
            Text(Editor.tcShort(this.srcPath.length > 0 ? this.playOutMs() : 0))
              .fontSize(13)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.srcPath.length > 0 ? Skin.text : Skin.dim)
              .fontFeature("'tnum' 1")
            Text(' / ' + Editor.tcShort(this.srcPath.length > 0 ? this.totalMs() : 0))
              .fontSize(13)
              .fontColor(this.srcPath.length > 0 ? Skin.sub : Skin.dim)
              .fontFeature("'tnum' 1")
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.Start)

          Stack({ alignContent: Alignment.Center }) {
            if (this.playing) {
              Image($r('app.media.ei_pause'))
                .width(22)
                .height(22)
                .objectFit(ImageFit.Contain)
                .fillColor(this.srcPath.length > 0 ? Theme.onAccent : Skin.dim)
            } else {
              Image($r('app.media.ei_play'))
                .width(22)
                .height(22)
                .objectFit(ImageFit.Contain)
                .fillColor(this.srcPath.length > 0 ? Theme.onAccent : Skin.dim)
            }
          }
          .width(44)
          .height(44)
          .borderRadius(22)
          .backgroundColor(this.srcPath.length > 0 ? Theme.accent : (Theme.dark ? Theme.soft('24') : Skin.card))
          .border(this.srcPath.length > 0 ? { width: 0, color: '#00000000' } : { width: 1.2, color: Theme.tint('38') })
          .shadow(this.srcPath.length > 0
            ? { radius: 10, color: Theme.tint('33'), offsetX: 0, offsetY: 3 }
            : { radius: 0, color: '#00000000', offsetX: 0, offsetY: 0 })
          .onClick(() => {
            if (this.srcPath.length === 0) {
              this.pickMenu = true;
              return;
            }
            this.togglePlay();
          })

          Row({ space: 8 }) {
            if (this.srcPath.length > 0) {
              Row({ space: 0 }) {
                Text('−')
                  .fontSize(18)
                  .fontColor(Skin.text)
                  .width(28)
                  .height(30)
                  .textAlign(TextAlign.Center)
                  .opacity(this.zoom <= 0.5 ? 0.3 : 1)
                  .onClick(() => {
                    this.zoomStep(-1);
                  })
                Text(this.zoom + '×')
                  .fontSize(11)
                  .fontColor(Skin.sub)
                  .fontWeight(FontWeight.Medium)
                  .fontFeature("'tnum' 1")
                  .textAlign(TextAlign.Center)
                  .constraintSize({ minWidth: 24 })
                  .height(30)
                Text('+')
                  .fontSize(18)
                  .fontColor(Skin.text)
                  .width(30)
                  .height(30)
                  .textAlign(TextAlign.Center)
                  .opacity(this.zoom >= 8 ? 0.3 : 1)
                  .onClick(() => {
                    this.zoomStep(1);
                  })
              }
              .padding({ left: 2, right: 2 })
              .height(30)
              .borderRadius(15)
              .backgroundColor(Theme.soft('24'))
            }
            if (this.srcPath.length > 0) {
              Stack({ alignContent: Alignment.Center }) {
                this.icColor('focus', 20, Skin.text)
              }
              .width(30)
              .height(30)
              .borderRadius(15)
              .backgroundColor(Theme.soft('24'))
              .onClick(() => {
                this.enterFull();
              })
            }
          }
          .layoutWeight(1)
          .justifyContent(FlexAlign.End)
        }
        .width('100%')
        .height(54)
        .padding({ left: 24, right: 25, top: 4 })
        .alignItems(VerticalAlign.Center)
      }

      /* 时间轴：左侧小瓷砖 + 刻度/胶片轨/播放头 */
      /* 空态时间轴：刻度 + 虚线封面卡 + 虚线添加视频轨 + 底部提示 */
      if (!this.full && this.srcPath.length === 0) {
        Column({ space: 0 }) {
          Stack({ alignContent: Alignment.TopStart }) {
            ForEach([0, 2, 4], (sec: number) => {
              Text('00:0' + sec)
                .fontSize(12)
                .fontColor(Skin.sub)
                .width(44)
                .textAlign(TextAlign.Center)
                .fontFeature("'tnum' 1")
                .position({ x: 85 + sec / 2 * 148, y: 8 })
            }, (sec: number) => 'et' + sec)
            ForEach([0, 2], (sec: number) => {
              Row()
                .width(3)
                .height(3)
                .borderRadius(1.5)
                .backgroundColor(Skin.dim)
                .position({ x: 181 + sec / 2 * 148, y: 16.5 })
            }, (sec: number) => 'ed' + sec)
          }
          .width('100%')
          .height(37)

          Row() {
            Column({ space: 4 }) {
              Text('视频轨道为空')
                .fontSize(13)
                .fontColor(Skin.dim)
              Text('添加视频后可在这里裁剪片段')
                .fontSize(11)
                .fontColor(Skin.sub)
            }
            .layoutWeight(1)
            .height(92)
            .margin({ left: 14, right: 14 })
            .borderRadius(8)
            .justifyContent(FlexAlign.Center)
            .alignItems(HorizontalAlign.Center)
            .border({ width: 1, color: Skin.line, style: BorderStyle.Dashed })
          }
          .width('100%')
          .margin({ top: 6 })

          Text('支持分割、变速、配乐、加文字与画中画')
            .fontSize(11)
            .fontColor(Skin.dim)
            .width('100%')
            .textAlign(TextAlign.Center)
            .margin({ top: 16 })
        }
        .width('100%')
      }

/* 时间轴：居中固定播放头 + 左起时间线（素材库面板打开时让出下方空间） */
      if (!this.full && this.srcPath.length > 0 && this.panel !== 8) {
        Column({ space: 4 }) {
          Row() {
            /* 时间线可视区：横向滚动，播放头浮在内容之上 */
            Stack({ alignContent: Alignment.TopStart }) {
              Scroll(this.sc) {
                Column({ space: 0 }) {
                  /* 刻度：短竖刻度 + 时间码 + 中点圆点 */
                  Stack({ alignContent: Alignment.TopStart }) {
                    ForEach(this.rulerTicks(), (ms: number) => {
                      Column()
                        .width(1.5)
                        .height(5)
                        .borderRadius(0.75)
                        .backgroundColor(Theme.line2)
                        .position({ x: this.tickX(ms) - 0.75, y: 27 })
                    }, (ms: number) => 'rl' + ms + '_' + Math.round(this.contentW()))
                    ForEach(this.rulerTicks(), (ms: number) => {
                      Text(this.tickLabel(ms))
                        .fontSize(12)
                        .fontColor(Skin.sub)
                        .width(this.tickLabelW())
                        .textAlign(TextAlign.Center)
                        .fontFeature("'tnum' 1")
                        .position({ x: this.tickX(ms) - this.tickLabelW() / 2, y: 8 })
                    }, (ms: number) => 'r' + ms + '_' + Math.round(this.contentW()))
                    ForEach(this.rulerTicks(), (ms: number) => {
                      Row()
                        .width(3)
                        .height(3)
                        .borderRadius(1.5)
                        .backgroundColor(Skin.dim)
                        .position({
                          x: this.tickX(ms) + (this.tickStep() / this.totalMs() * this.contentW()) / 2 - 1.5,
                          y: 16
                        })
                    }, (ms: number) => 'rd' + ms + '_' + Math.round(this.contentW()))
                  }
                  .width(this.contentW())
                  .height(37)
                  .onClick((e: ClickEvent) => {
                    const t: number = Math.round(e.x / this.scalePx());
                    this.stopPlay();
                    this.seekOut(t < 0 ? 0 : (t > this.totalMs() ? this.totalMs() : t));
                  })

                  /* 主视频轨：左起铺开，圆角 + 间隙，选中用主题色描边与把手 */
                  Stack({ alignContent: Alignment.Start }) {
                    Stack({ alignContent: Alignment.Start }) {
                      ForEach(this.segs, (s: Seg, i: number) => {
                        Stack({ alignContent: Alignment.Start }) {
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
                          .height(92)
                          .backgroundColor('#26262A')
                          .borderRadius(9)
                          .border({ width: 1, color: '#26FFFFFF' })
                          .padding(0)
                          .clip(true)

                          /* 时长角标 */
                          Text((s.dur() / 1000).toFixed(1) + 's')
                            .fontSize(11.5)
                            .fontWeight(FontWeight.Medium)
                            .fontColor('#FFFFFF')
                            .fontFeature("'tnum' 1")
                            .padding({ left: 6, right: 7, top: 2, bottom: 2 })
                            .borderRadius(7)
                            .backgroundColor('#99000000')
                            .position({ x: 4, y: 4 })
                            .zIndex(3)

                          /* 触摸层：点击定位 */
                          Row()
                            .width('100%')
                            .height(92)
                            .backgroundColor('#01000000')
                            .onClick((e: ClickEvent) => {
                              const dockOpen: boolean = this.panel !== 0;
                              this.sel = i;
                              this.selOn = true;
                              if (!dockOpen) {
                                this.pSet(0);
                              }
                              const out: number = this.segOutStart(i) + s.gapBefore + Math.round(e.x / this.scalePx());
                              this.seekOut(out);
                            })

                          /* 选中主色框 + 左右把手 */
                          if (this.selOn && i === this.sel) {
                            Row()
                              .width('100%')
                              .height(92)
                              .border({ width: 2.5, color: Theme.accent })
                              .borderRadius(10)
                              .hitTestBehavior(HitTestMode.None)
                              .zIndex(4)
                            Stack({ alignContent: Alignment.Center }) {
                              Row({ space: 2 }) {
                                Column().width(1.8).height(13).borderRadius(0.9).backgroundColor(Theme.onAccent)
                                Column().width(1.8).height(13).borderRadius(0.9).backgroundColor(Theme.onAccent)
                              }
                            }
                            .width(12)
                            .height(78)
                            .backgroundColor(Theme.accent)
                            .borderRadius(6)
                            .margin({ left: 1, top: 7 })
                            .zIndex(5)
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
                              Stack({ alignContent: Alignment.Center }) {
                                Row({ space: 2 }) {
                                  Column().width(1.8).height(13).borderRadius(0.9).backgroundColor(Theme.onAccent)
                                  Column().width(1.8).height(13).borderRadius(0.9).backgroundColor(Theme.onAccent)
                                }
                              }
                              .width(12)
                              .height(78)
                              .backgroundColor(Theme.accent)
                              .borderRadius(6)
                              .margin({ right: 1, top: 7 })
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
                            .height(92)
                            .alignItems(VerticalAlign.Top)
                            .justifyContent(FlexAlign.End)
                            .hitTestBehavior(HitTestMode.Transparent)
                            .zIndex(5)
                          }
                        }
                        .width(Math.max(8, this.segW(s) - 2))
                        .height(92)
                        .padding({ right: 0 })
                        .position({ x: (this.segOutStart(i) + s.gapBefore) * this.scalePx() + 1, y: 0 })
                        .translate({ x: (this.panActive && this.panEdge === 2 && this.panIndex === i) ? this.panDx : 0 })
                        .opacity(this.panActive && this.panEdge === 2 && this.panIndex === i ? 0.85 : 1)
                        .zIndex(this.panActive && this.panEdge === 2 && this.panIndex === i ? 2 : 0)
                      }, (s: Seg) => '' + s.id + '_' + s.startMs + '_' + s.endMs + '_' + this.thumbVer)
                    }
                    .width(this.contentW())
                    .layoutWeight(1)
                  }
                  .width(this.contentW())
                  .height(92)
                  .margin({ top: 6 })
                  .onClick((e: ClickEvent) => {
                    this.stopPlay();
                    this.seekOut(Math.round(e.x / this.scalePx()));
                  })
                  .gesture(PinchGesture({ fingers: 2, distance: 2 })
                    .onActionStart(() => {
                      this.stopPlay();
                      this.zoom0 = this.zoom;
                      try {
                        const off: number = this.sc.currentOffset().xOffset;
                        const t: number = (off + this.phC() - this.tlPadL()) / this.scalePx();
                        this.pinchAnchorMs = t < 0 ? 0 : (t > this.totalMs() ? this.totalMs() : t);
                      } catch (e) {
                        this.pinchAnchorMs = this.playOutMs();
                      }
                    })
                    .onActionUpdate((e: GestureEvent) => {
                      this.zoomLocked = true;
                      const z: number = this.zoom0 * e.scale;
                      this.zoom = z < 0.5 ? 0.5 : (z > 8 ? 8 : z);
                    })
                    .onActionEnd(() => {
                      this.syncScroll(this.pinchAnchorMs);
                    }))
                  .onAreaChange((o: Area, n: Area) => {
                    const gx: number = Number(n.globalPosition.x);
                    if (Math.abs(gx - this.trackLeft) > 0.5) {
                      this.trackLeft = gx;
                    }
                  })

                  /* 覆盖轨：文字 / 贴纸 / 画中画 */
                  ForEach(this.ovKinds(), (k: number) => {
                    Stack({ alignContent: Alignment.TopStart }) {
                      ForEach(this.ovByKind(k), (ov: Overlay) => {
                        Stack({ alignContent: ov.kind === 1 ? Alignment.Center : Alignment.TopStart }) {
                          if (ov.kind === 1) {
                            Text(this.ovLabel(ov))
                              .fontSize(13)
                              .fontColor('#FFFFFF')
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .textAlign(TextAlign.Center)
                              .width('100%')
                              .padding({ left: 4, right: 4 })
                              .zIndex(1)
                          } else if (ov.kind === 2) {
                            Text(this.ovLabel(ov))
                              .fontSize(13)
                              .fontColor('#FFFFFF')
                              .maxLines(1)
                              .textOverflow({ overflow: TextOverflow.Ellipsis })
                              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                              .backgroundColor(this.ovTabColor(ov.kind))
                              .borderRadius(6)
                              .position({ x: 0, y: 0 })
                              .zIndex(1)
                          } else {
                            Stack({ alignContent: Alignment.TopEnd }) {
                              Column()
                                .width(18)
                                .height(13)
                                .border({ width: 1.5, color: '#FFFFFF' })
                                .borderRadius(2.5)
                              Column()
                                .width(7)
                                .height(5)
                                .backgroundColor('#FFFFFF')
                                .borderRadius(1)
                                .margin({ top: 2.5, right: 2.5 })
                            }
                            .width(24)
                            .height(19)
                            .padding(3)
                            .backgroundColor('rgba(0,0,0,0.28)')
                            .borderRadius(4)
                            .position({ x: 4, y: 3 })
                            .zIndex(1)
                          }
                          if (this.ovIdx(ov) === this.selOv) {
                            /* 左端裁剪手柄 */
                            Stack({ alignContent: Alignment.Center }) {
                              Column().width(3).height(16).borderRadius(1.5).backgroundColor(Theme.onAccent)
                            }
                            .width(18)
                            .height(54)
                            .borderRadius(9)
                            .backgroundColor(Theme.accent)
                            .position({ x: -9, y: -5 })
                            .gesture(PanGesture({ fingers: 1, distance: 2 })
                              .onActionStart(() => {
                                this.ovTrimStart(ov, 0);
                              })
                              .onActionUpdate((e: GestureEvent) => {
                                this.ovTrimMove(e.offsetX);
                              })
                              .onActionEnd(() => {
                                this.ovTrimEnd();
                              }))
                            /* 右端裁剪手柄 */
                            Stack({ alignContent: Alignment.Center }) {
                              Column().width(3).height(16).borderRadius(1.5).backgroundColor(Theme.onAccent)
                            }
                            .width(18)
                            .height(54)
                            .borderRadius(9)
                            .backgroundColor(Theme.accent)
                            .position({ x: this.ovBlockW(ov) - 9, y: -5 })
                            .gesture(PanGesture({ fingers: 1, distance: 2 })
                              .onActionStart(() => {
                                this.ovTrimStart(ov, 1);
                              })
                              .onActionUpdate((e: GestureEvent) => {
                                this.ovTrimMove(e.offsetX);
                              })
                              .onActionEnd(() => {
                                this.ovTrimEnd();
                              }))
                          }
                        }
                        .width(this.ovBlockW(ov))
                        .height(43)
                        .backgroundColor(this.ovBlockColor(ov.kind))
                        .borderRadius(9)
                        .border({ width: this.ovIdx(ov) === this.selOv ? 2.5 : 0, color: Theme.accent })
                        .position({ x: this.ovDispX(ov) + 1.5, y: 1 })
                        .onClick(() => {
                          this.selOv = this.ovIdx(ov);
                          this.txtStyle = false;
                          if (ov.kind === 3 && this.panel !== 6) {
                            this.pSet(6);
                            this.selOn = false;
                            this.panelRefresh();
                          }
                        })
                      }, (ov: Overlay) => 'ov' + ov.id + '_' + ov.kind + '_' + ov.content + '_' + ov.startMs + '_' + ov.endMs +
                        '_' + ov.size + '_' + ov.xr + '_' + ov.yr + '_' + ov.color + '_' + ov.outline + '_' + ov.bgOn + '_' + ov.rot)
                    }
                    .width(this.contentW())
                    .height(43)
                    .margin({ top: 6 })
                  }, (k: number) => 'tk' + k)

                  /* 配乐轨 */
                  if (this.bgmPath.length > 0) {
                    Row({ space: 8 }) {
                      Stack({ alignContent: Alignment.Center }) {
                        Image($r('app.media.ei_audio'))
                          .width(15)
                          .height(15)
                          .objectFit(ImageFit.Contain)
                          .fillColor('#0E1B18')
                      }
                      .width(26)
                      .height(26)
                      .borderRadius(7)
                      .backgroundColor('#33FFFFFF')
                      Text(this.bgmName.length > 0 ? this.bgmName : '背景音乐')
                        .fontSize(13.5)
                        .fontWeight(FontWeight.Medium)
                        .fontColor('#0E1B18')
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      Row({ space: 3 }) {
                        ForEach([10, 16, 8, 18, 12, 20, 9, 15, 11, 17, 8, 19, 13, 16, 9, 14, 18, 10, 15, 12], (h: number, i: number) => {
                          Column()
                            .width(2.5)
                            .height(h)
                            .borderRadius(1.25)
                            .backgroundColor('#223E39')
                        }, (h: number, i: number) => 'wv' + i)
                      }
                      .height(24)
                      .alignItems(VerticalAlign.Center)
                    }
                    .width(this.laneW())
                    .height(43)
                    .padding({ left: 7, right: 14 })
                    .borderRadius(9)
                    .backgroundColor('#4EA598')
                    .margin({ top: 6 })
                    .alignItems(VerticalAlign.Center)
                    .onClick(() => {
                      this.pSet(2);
                      this.selOn = false;
                      this.panelRefresh();
                    })
                    .gesture(LongPressGesture({ repeat: false }).onAction(() => {
                      AlertDialog.show({
                        title: '删除配乐？',
                        message: '将移除「' + (this.bgmName.length > 0 ? this.bgmName : '背景音乐') + '」，原声不受影响。',
                        autoCancel: true,
                        alignment: DialogAlignment.Center,
                        primaryButton: {
                          value: '取消',
                          action: () => {
                          }
                        },
                        secondaryButton: {
                          value: '删除',
                          fontColor: '#FF6B6B',
                          action: () => {
                            this.snapshot();
                            this.bgmPath = '';
                            this.bgmName = '';
                            this.panelRefresh();
                            promptAction.showToast({ message: '配乐已删除' });
                          }
                        }
                      });
                    }))
                  } else if (!this.panelOpen() && this.panel !== 2) {
                    Row({ space: 8 }) {
                      Stack({ alignContent: Alignment.Center }) {
                        this.icColor('audio', 15, Skin.sub)
                      }
                      .width(26)
                      .height(26)
                      .borderRadius(8)
                      .backgroundColor(Theme.soft('33'))
                      Text('添加配乐')
                        .fontSize(13)
                        .fontColor(Skin.text)
                      Blank()
                      Text('›')
                        .fontSize(15)
                        .fontColor(Skin.dim)
                    }
                    .width(this.laneW())
                    .height(43)
                    .padding({ left: 7, right: 12 })
                    .borderRadius(9)
                    .backgroundColor(Skin.card2)
                    .border({ width: 1, color: Theme.hairline, style: BorderStyle.Dashed })
                    .margin({ top: 6 })
                    .alignItems(VerticalAlign.Center)
                    .onClick(() => {
                      this.openDock(1);
                    })
                  }

                  /* 无文字时的「添加文字」占位轨 */
                  if (!this.panelOpen() && this.panel !== 4 && this.ovKinds().indexOf(1) < 0) {
                    Row({ space: 8 }) {
                      Stack({ alignContent: Alignment.Center }) {
                        this.icColor('text', 15, Skin.sub)
                      }
                      .width(26)
                      .height(26)
                      .borderRadius(8)
                      .backgroundColor(Theme.soft('33'))
                      Text('添加文字')
                        .fontSize(13)
                        .fontColor(Skin.text)
                      Blank()
                      Text('›')
                        .fontSize(15)
                        .fontColor(Skin.dim)
                    }
                    .width(this.laneW())
                    .height(43)
                    .padding({ left: 7, right: 12 })
                    .borderRadius(9)
                    .backgroundColor(Skin.card2)
                    .border({ width: 1, color: Theme.hairline, style: BorderStyle.Dashed })
                    .margin({ top: 6 })
                    .alignItems(VerticalAlign.Center)
                    .onClick(() => {
                      this.openDock(2);
                    })
                  }
                }
                .width(this.tlPadL() + this.contentW() + this.tlPadR())
                .height(this.tlH())
                .padding({ left: this.tlPadL() })
                .justifyContent(FlexAlign.Start)
                .alignItems(HorizontalAlign.Start)
              }
              .align(Alignment.TopStart)
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .enableScrollInteraction(true)
              .width('100%')
              .height('100%')
              .onTouch((e: TouchEvent) => {
                /* 手指一碰时间轴就取消程序滚动保护并暂停播放，避免播放时钟的 syncScroll 与手势/惯性滚动互相拉扯 */
                if (e.type === TouchType.Down || e.type === TouchType.Move) {
                  this.progScrollUntil = 0;
                  if (this.playing) {
                    this.stopPlay();
                  }
                }
              })
              .onDidScroll((x: number, y: number) => {
                try {
                  const off: number = this.sc.currentOffset().xOffset;
                  if (Math.abs(off - this.tlOff) > 0.5) {
                    this.tlOff = off;
                  }
                } catch (e) {
                }
                /* 播放中的 onDidScroll 都是 syncScroll 的程序滚动；主线程偶发卡顿会让回调晚于保护窗口，
                   不能再据此停播，否则播放会被误停。手动横滑已由 onTouch 负责先停播 */
                /* 手动横滑期间节流刷新（约140ms 一帧，只取最新位置），避免高频 seek 卡顿又让预览跟手；
                   松手停止时由 onTlSettle 立刻补最终帧 */
                if (!this.playing && Date.now() >= this.progScrollUntil && this.scrubTimer < 0) {
                  this.scrubTimer = setTimeout(() => {
                    this.scrubTimer = -1;
                    if (!this.playing && Date.now() >= this.progScrollUntil) {
                      this.applyTlCenter(true);
                    }
                  }, 140);
                }
              })
              .onScrollStop(() => {
                this.onTlSettle();
              })

              /* 轨道末尾「＋」：固定在时间线右缘，与胶片轨垂直居中 */
              Column() {
                Stack({ alignContent: Alignment.Center }) {
                  Row()
                    .width(26)
                    .height(26)
                    .backgroundColor(Skin.card)
                    .borderRadius(8)
                    .border({ width: 1, color: Theme.hairline })
                  this.icColor('plus', 13, Skin.sub)
                }
                .width(26)
                .height(26)
                .onClick(() => {
                  this.pickMenu = true;
                })
              }
              .width(26)
              .height(26)
              .position({ x: this.tlViewW() - 36, y: 76 })
              .zIndex(7)

              /* 播放头：固定在时间线正中，可横向拖动定位 */
              Column({ space: 0 }) {
                Column()
                  .width(11)
                  .height(11)
                  .borderRadius(5.5)
                  .backgroundColor(Theme.accent)
                Column()
                  .width(2.6)
                  .height(this.phH() - 9)
                  .borderRadius(1.3)
                  .backgroundColor(Theme.accent)
              }
              .width(36)
              .height(this.phH() + 4)
              .alignItems(HorizontalAlign.Center)
              .position({ x: this.tlPhX() - 18, y: 2 })
              .zIndex(9)
              .priorityGesture(PanGesture({ fingers: 1, distance: 1 })
                .onActionStart(() => {
                  this.stopPlay();
                  this.tlScrubBase = this.playOutMs();
                })
                .onActionUpdate((e: GestureEvent) => {
                  const t: number = this.tlScrubBase + e.offsetX / this.scalePx();
                  const ct: number = t < 0 ? 0 : (t > this.totalMs() ? this.totalMs() : t);
                  this.seekOut(Math.round(ct), true, false);
                })
                .onActionEnd(() => {
                  this.seekOut(this.playOutMs());
                }))
            }
            .layoutWeight(1)
            .height(this.tlH())
            .backgroundColor(Skin.track)
          }
          .width('100%')
          .height(this.tlH())
          .alignItems(VerticalAlign.Top)
          .padding(0)
          .onAreaChange((o: Area, n: Area) => {
            const w: number = Number(n.width);
            if (w > 0 && Math.abs(w - this.trackW) > 0.5) {
              this.trackW = w;
              if (!this.zoomLocked) {
                this.zoom = this.initZoom();
              }
            }
          })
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
                    .fontColor(this.speedPct === s ? Theme.onAccent : Skin.text)
                    .height(32)
                    .padding({ left: 14, right: 14 })
                    .borderRadius(16)
                    .backgroundColor(this.speedPct === s ? Theme.accent : Skin.card2)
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
                .trackColor(Skin.card2)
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
          } else if (this.panel === 1 && this.volOpen) {
            /* 音量调板：原声 0~200%，已有配乐时同时可调音乐音量（导出混音生效） */
            Column({ space: 0 }) {
              Row({ space: 8 }) {
                Text('原声')
                  .fontSize(11)
                  .fontColor(Skin.sub)
                  .width(32)
                Slider({ value: this.volPct, min: 0, max: 200, step: 5 })
                  .layoutWeight(1)
                  .selectedColor(this.panelColor())
                  .trackColor(Skin.card2)
                  .onChange((v: number) => {
                    this.volPct = Math.round(v);
                  })
                Text(this.volPct + '%')
                  .fontSize(11)
                  .fontColor(Skin.text)
                  .width(42)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .height(40)
              .padding({ left: 14, right: 14 })
              if (this.bgmPath.length > 0) {
                Row({ space: 8 }) {
                  Text('音乐')
                    .fontSize(11)
                    .fontColor(Skin.sub)
                    .width(32)
                  Slider({ value: this.bgmVolPct, min: 0, max: 100, step: 5 })
                    .layoutWeight(1)
                    .selectedColor(this.panelColor())
                    .trackColor(Skin.card2)
                    .onChange((v: number) => {
                      this.bgmVolPct = Math.round(v);
                    })
                  Text(this.bgmVolPct + '%')
                    .fontSize(11)
                    .fontColor(Skin.text)
                    .width(42)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
                .height(40)
                .padding({ left: 14, right: 14 })
              }
            }
            .width('100%')
          } else if (this.panel === 2 && this.bgmPath.length > 0) {
            /* 配乐面板：音乐音量 + 淡入淡出（点按循环 关/1s/2s/3s） */
            Column({ space: 0 }) {
              Row({ space: 8 }) {
                Text('音乐')
                  .fontSize(11)
                  .fontColor(Skin.sub)
                  .width(32)
                Slider({ value: this.bgmVolPct, min: 0, max: 100, step: 5 })
                  .layoutWeight(1)
                  .selectedColor(this.panelColor())
                  .trackColor(Skin.card2)
                  .onChange((v: number) => {
                    this.bgmVolPct = Math.round(v);
                  })
                Text(this.bgmVolPct + '%')
                  .fontSize(11)
                  .fontColor(Skin.text)
                  .width(42)
                  .textAlign(TextAlign.End)
              }
              .width('100%')
              .height(44)
              .padding({ left: 14, right: 14 })
              Row({ space: 8 }) {
                Text('淡入')
                  .fontSize(12)
                  .fontColor(this.bgmFadeIn > 0 ? Theme.onAccent : Skin.text)
                  .height(32)
                  .padding({ left: 12, right: 12 })
                  .borderRadius(16)
                  .backgroundColor(this.bgmFadeIn > 0 ? Theme.accent : Skin.card2)
                  .textAlign(TextAlign.Center)
                  .onClick(() => {
                    this.bgmFadeIn = (this.bgmFadeIn + 1) % 4;
                  })
                Text(this.bgmFadeIn > 0 ? this.bgmFadeIn + ' 秒' : '关')
                  .fontSize(11)
                  .fontColor(Skin.sub)
                Blank()
                Text('淡出')
                  .fontSize(12)
                  .fontColor(this.bgmFadeOut > 0 ? Theme.onAccent : Skin.text)
                  .height(32)
                  .padding({ left: 12, right: 12 })
                  .borderRadius(16)
                  .backgroundColor(this.bgmFadeOut > 0 ? Theme.accent : Skin.card2)
                  .textAlign(TextAlign.Center)
                  .onClick(() => {
                    this.bgmFadeOut = (this.bgmFadeOut + 1) % 4;
                  })
                Text(this.bgmFadeOut > 0 ? this.bgmFadeOut + ' 秒' : '关')
                  .fontSize(11)
                  .fontColor(Skin.sub)
                Text('长按轨道可删除')
                  .fontSize(10)
                  .fontColor(Skin.dim)
                  .margin({ left: 6 })
              }
              .width('100%')
              .height(44)
              .padding({ left: 14, right: 14 })
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
          } else if (this.panel === 2) {
            /* 未加配乐：只保留底部胶囊入口 */
          } else if (this.panel === 10) {
            /* 画幅面板：裁切框直接画在预览上，底部仅保留胶囊入口 */
          } else if (this.panel === 3) {
            /* 封面面板：点当前帧弹提示 */
          } else if (this.panel === 4 && this.txtOpen) {
            Row({ space: 8 }) {
              TextInput({ placeholder: '输入字幕文字…', text: this.selText() })
                .id('txtInput')
                .layoutWeight(1)
                .height(40)
                .fontSize(13)
                .fontColor(Skin.text)
                .backgroundColor(Skin.card2)
                .borderRadius(8)
                .enterKeyType(EnterKeyType.Done)
                .onSubmit(() => {
                  if (!this.selIsText()) {
                    this.addText();
                  }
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
                .fontColor(Theme.onAccent)
                .height(40)
                .padding({ left: 14, right: 14 })
                .borderRadius(20)
                .backgroundColor(this.panelColor())
                .onClick(() => {
                  if (!this.selIsText()) {
                    this.addText();
                  }
                  this.txtOpen = false;
                })
            }
            .width('100%')
            .height(56)
            .padding({ left: 14, right: 14 })
          } else if (this.panel === 4 && this.selIsText()) {
            /* 样式条常驻：选中文字就能改颜色/描边/字号，不再单独切换「样式」 */
            this.txtStyleBar()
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

/* 素材库：两列卡片网格 + 标题/数量/从相册添加入口 */
      if (!this.full && this.panel === 8) {
        Column({ space: 0 }) {
          Row({ space: 10 }) {
            Column({ space: 2 }) {
              Row({ space: 6 }) {
                Text('素材库')
                  .fontSize(17)
                  .fontWeight(FontWeight.Bold)
                  .fontColor(Skin.text)
                Text(this.libFiles.length + ' 个视频')
                  .fontSize(10.5)
                  .fontColor(Theme.accent)
                  .padding({ left: 7, right: 7, top: 2, bottom: 2 })
                  .borderRadius(9)
                  .backgroundColor(Theme.tint('1F'))
              }
              .alignItems(VerticalAlign.Center)

              Text('点击卡片换入当前剪辑')
                .fontSize(11)
                .fontColor(Skin.sub)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Stack({ alignContent: Alignment.Center }) {
              this.icColor('close', 14, Skin.sub)
            }
            .width(32)
            .height(32)
            .borderRadius(16)
            .backgroundColor(Theme.soft('33'))
            .border({ width: 1, color: Theme.hairline })
            .onClick(() => {
              this.pSet(0);
              this.panelRefresh();
            })

            Row({ space: 5 }) {
              this.icColor('plus', 14, Theme.onAccent)
              Text('从相册添加')
                .fontSize(12.5)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.onAccent)
            }
            .height(36)
            .padding({ left: 11, right: 13 })
            .borderRadius(18)
            .backgroundColor(Theme.accent)
            .shadow({ radius: 8, color: Theme.tint('33'), offsetX: 0, offsetY: 2 })
            .onClick(() => {
              this.confirmPick(0);
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 14, bottom: 10 })
          .alignItems(VerticalAlign.Center)

          if (this.libFiles.length === 0) {
            Column({ space: 8 }) {
              Stack({ alignContent: Alignment.Center }) {
                Image($r('app.media.ei_library'))
                  .width(27)
                  .height(27)
                  .objectFit(ImageFit.Contain)
                  .fillColor(Skin.sub)
              }
              .width(58)
              .height(58)
              .borderRadius(18)
              .backgroundColor(Theme.soft('33'))
              Text('素材库还是空的')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor(Skin.text)
              Text('从相册添加或导入的视频会出现在这里')
                .fontSize(11.5)
                .fontColor(Skin.sub)
              Row({ space: 5 }) {
                this.icColor('plus', 14, Theme.onAccent)
                Text('从相册添加')
                  .fontSize(12.5)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Theme.onAccent)
              }
              .height(36)
              .padding({ left: 14, right: 16 })
              .borderRadius(18)
              .backgroundColor(Theme.accent)
              .margin({ top: 4 })
              .onClick(() => {
                this.confirmPick(0);
              })
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
          } else {
            Scroll() {
              Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween, alignItems: ItemAlign.Start }) {
                ForEach(this.libFiles, (n: string) => {
                  Column({ space: 0 }) {
                    Column({ space: 0 }) {
                      Stack({ alignContent: Alignment.BottomEnd }) {
                        if (this.libThumbs.has(n)) {
                          Image(this.libThumbs.get(n))
                            .width('100%')
                            .height('100%')
                            .objectFit(ImageFit.Cover)
                            .draggable(false)
                        } else {
                          Row()
                            .width('100%')
                            .height('100%')
                            .backgroundColor(Theme.soft('33'))
                        }
                        if (n === this.srcName) {
                          Text('当前')
                            .fontSize(9.5)
                            .fontWeight(FontWeight.Medium)
                            .fontColor(Theme.onAccent)
                            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                            .borderRadius(7)
                            .backgroundColor(Theme.accent)
                            .position({ x: 6, y: 6 })
                        }
                        Text(this.libDurText(n))
                          .fontSize(9.5)
                          .fontColor('#FFFFFF')
                          .fontFeature("'tnum' 1")
                          .padding({ left: 5, right: 5, top: 1.5, bottom: 1.5 })
                          .borderRadius(6)
                          .backgroundColor('#99000000')
                          .margin({ right: 6, bottom: 6 })
                      }
                      .width('100%')
                      .aspectRatio(1.78)
                      .borderRadius(10)
                      .clip(true)
                      .onClick(() => {
                        this.trySwitchLib(n);
                      })

                      Text(this.libTitle(n))
                        .fontSize(12)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(n === this.srcName ? Theme.accent : Skin.text)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                        .margin({ top: 6 })
                        .onClick(() => {
                          this.trySwitchLib(n);
                        })
                      Text(this.libSub(n))
                        .fontSize(10)
                        .fontColor(Skin.dim)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .width('100%')
                        .margin({ top: 2 })
                    }
                    .width('100%')
                    .padding({ left: 7, right: 7, top: 7, bottom: 2 })

                    Row() {
                      Text(n === this.srcName ? '正在使用' : '换入')
                        .fontSize(10.5)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(n === this.srcName ? Skin.dim : Theme.accent)
                        .onClick(() => {
                          this.trySwitchLib(n);
                        })
                      Blank()
                      if (n !== this.srcName) {
                        Row({ space: 3 }) {
                          Image($r('app.media.ei_trash'))
                            .width(12)
                            .height(12)
                            .objectFit(ImageFit.Contain)
                            .fillColor(Skin.dim)
                          Text('删除')
                            .fontSize(10)
                            .fontColor(Skin.dim)
                        }
                        .onClick(() => {
                          this.confirmDeleteLib(n);
                        })
                      }
                    }
                    .width('100%')
                    .padding({ left: 8, right: 8, top: 4, bottom: 6 })
                    .alignItems(VerticalAlign.Center)
                  }
                  .width('48.5%')
                  .backgroundColor(Skin.card2)
                  .borderRadius(13)
                  .border({ width: n === this.srcName ? 1.5 : 1, color: n === this.srcName ? Theme.accent : Theme.hairline })
                  .margin({ bottom: 8 })
                }, (n: string) => 'lib_' + n + '_' + this.libVer)
              }
              .width('100%')
              .padding({ left: 14, right: 14, bottom: 4 })
            }
            .align(Alignment.TopStart)
            .scrollable(ScrollDirection.Vertical)
            .scrollBar(BarState.Off)
            .width('100%')
            .layoutWeight(1)
          }
        }
        .width('100%')
        .height(440)
        .flexShrink(0)
        .padding({ bottom: 24 })
        .backgroundColor(Skin.card)
        .borderRadius({ topLeft: 22, topRight: 22 })
        .border({ width: { top: 1 }, color: Theme.hairline })
        .clip(true)
        .shadow({ radius: 24, color: Theme.dockShadow, offsetX: 0, offsetY: -8 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 170, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 46 }).animation({ duration: 260, curve: curves.springCurve(0, 1, 220, 26) })))
      }

    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.full ? '#000000' : Skin.bg)
    /* 编辑态沿用图库舞台配色；沉浸全屏统一纯黑，突出画面 */
    .linearGradient({
      angle: 180,
      colors: this.full ? [['#000000', 0.0], ['#000000', 1.0]] :
        (Theme.dark ? [['#242423', 0.0], ['#1C1C1B', 0.35], ['#141413', 0.7], ['#121212', 1.0]] : [[Theme.bg, 0.0], [Theme.bg2, 1.0]])
    })
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

    /* 悬空底栏：脱离内容流，浮在时间轴/面板之上，左右留边、底部留白 */
    if (!this.full && this.panel === 0) {
      if (this.selOn && this.segs.length > 0) {
        Row() {
          this.segBar()
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 30 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 40 }).animation({ duration: 240, curve: curves.springCurve(0, 1, 220, 26) })))
      } else if (this.srcPath.length === 0) {
        Row() {
          this.startBar()
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 30 })
      } else {
        Row() {
          this.capsuleBar()
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        .margin({ bottom: 30 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 140, curve: Curve.FastOutSlowIn })
          .combine(TransitionEffect.translate({ y: 40 }).animation({ duration: 240, curve: curves.springCurve(0, 1, 220, 26) })))
      }
    } else if (!this.full && this.panel !== 0 && this.panel !== 8 && this.panel !== 9 && this.panelOpen()) {
      /* 二级工具条：与一级胶囊同一套悬空样式与位置 */
      Stack({ alignContent: Alignment.End }) {
        this.subBar()
        /* 右缘渐隐：提示还有内容可横滑，末项不再被圆角硬切半个字 */
        if (this.subScrollable()) {
          Row()
            .width(54)
            .height(62)
            .linearGradient({
              angle: 90,
              colors: Theme.dark ? [['#00363638', 0.0], ['#B3363638', 0.4], ['#F2363638', 0.8], ['#FF363638', 1.0]] : [['#00FFFFFF', 0.0], ['#B3FFFFFF', 0.4], ['#F2FFFFFF', 0.8], ['#FFFFFFFF', 1.0]]
            })
            .hitTestBehavior(HitTestMode.None)
        }
      }
      .width('91.5%')
      .height(60)
      .clip(true)
      .borderRadius(30)
      .backgroundColor(Skin.dock)
      .shadow({ radius: 22, color: '#59000000', offsetX: 0, offsetY: 8 })
      .margin({ bottom: 30 })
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

    /* 添加视频：底部圆角弹层（图库 / 文件） */
    if (this.pickMenu) {
      Column() {
        Column({ space: 0 }) {
          Row()
            .width(36)
            .height(4)
            .borderRadius(2)
            .backgroundColor('#5A5A5F')
            .margin({ top: 8 })

          Text(this.srcPath.length > 0 ? '替换当前素材' : '添加视频')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor(Skin.text)
            .width('100%')
            .height(42)
            .textAlign(TextAlign.Center)

          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Image($r('app.media.ei_cover'))
                .width(21)
                .height(21)
                .objectFit(ImageFit.Contain)
                .fillColor(Skin.text)
            }
            .width(44)
            .height(44)
            .borderRadius(12)
            .backgroundColor(Skin.card2)

            Column({ space: 3 }) {
              Text('从图库选择')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Skin.text)
              Text('照片和视频')
                .fontSize(11)
                .fontColor(Skin.sub)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('›')
              .fontSize(20)
              .fontColor(Skin.sub)
          }
          .width('100%')
          .height(72)
          .padding({ left: 12, right: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.pickMenu = false;
            this.confirmPick(0);
          })

          Row()
            .width('100%')
            .height(0.8)
            .backgroundColor(Theme.hairline)
            .margin({ left: 12 })

          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Stack({ alignContent: Alignment.TopStart }) {
                Row()
                  .width(9)
                  .height(5)
                  .border({ width: 1.6, color: Skin.text })
                  .borderRadius({ topLeft: 2, topRight: 2 })
                  .position({ x: 1, y: 1 })
                Row()
                  .width(20)
                  .height(14)
                  .border({ width: 1.6, color: Skin.text })
                  .borderRadius(2.5)
                  .position({ x: 0, y: 4 })
              }
              .width(21)
              .height(19)
            }
            .width(44)
            .height(44)
            .borderRadius(12)
            .backgroundColor(Skin.card2)

            Column({ space: 3 }) {
              Text('从文件选择')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Skin.text)
              Text('本地文件')
                .fontSize(11)
                .fontColor(Skin.sub)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('›')
              .fontSize(20)
              .fontColor(Skin.sub)
          }
          .width('100%')
          .height(72)
          .padding({ left: 12, right: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.pickMenu = false;
            this.confirmPick(1);
          })

          Row()
            .width('100%')
            .height(0.8)
            .backgroundColor(Theme.hairline)
            .margin({ left: 12 })

          Row({ space: 12 }) {
            Stack({ alignContent: Alignment.Center }) {
              Image($r('app.media.ei_library'))
                .width(21)
                .height(21)
                .objectFit(ImageFit.Contain)
                .fillColor(Skin.text)
            }
            .width(44)
            .height(44)
            .borderRadius(12)
            .backgroundColor(Skin.card2)

            Column({ space: 3 }) {
              Text('素材库')
                .fontSize(16)
                .fontWeight(FontWeight.Medium)
                .fontColor(Skin.text)
              Text('已导出的视频')
                .fontSize(11)
                .fontColor(Skin.sub)
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text('›')
              .fontSize(20)
              .fontColor(Skin.sub)
          }
          .width('100%')
          .height(72)
          .padding({ left: 12, right: 12 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.pickMenu = false;
            this.openLib();
          })

          Text('取消')
            .fontSize(15)
            .fontColor(Skin.text)
            .width('100%')
            .height(46)
            .margin({ top: 6 })
            .textAlign(TextAlign.Center)
            .borderRadius(23)
            .backgroundColor(Skin.card2)
            .onClick(() => {
              this.pickMenu = false;
            })
        }
        .width('92%')
        .padding({ left: 10, right: 10, top: 2, bottom: 14 })
        .backgroundColor(Skin.card)
        .borderRadius(22)
        .clip(true)
        .onClick(() => {
        })
      }
      .width('100%')
      .height('100%')
      .justifyContent(FlexAlign.End)
      .padding({ bottom: 34 })
      .backgroundColor('#99000000')
      .zIndex(20)
      .onClick(() => {
        this.pickMenu = false;
      })
      .transition(TransitionEffect.OPACITY.animation({ duration: 150, curve: Curve.FastOutSlowIn }))
    }

    /* 导出进度/结果悬浮层：固定在预览上方，不再被底部工具坞遮挡 */
    if (!this.full && (this.busy || this.msg.length > 0)) {
      Row() {
        Column({ space: 6 }) {
          if (this.busy) {
            Stack({ alignContent: Alignment.Start }) {
              Row()
                .width('100%')
                .height(3)
                .backgroundColor(Theme.soft('24'))
                .borderRadius(2)
              Row()
                .width(Math.max(0, Math.min(100, this.prog)) + '%')
                .height(3)
                .backgroundColor(this.panelColor())
                .borderRadius(2)
            }
            .width('100%')
            .height(3)
          }
          Text(this.msg)
            .fontSize(12)
            .lineHeight(17)
            .fontColor(this.msg.indexOf('失败') >= 0 ? Theme.red : Skin.text)
            .maxLines(5)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
          if (!this.busy && this.outPath.length > 0) {
            Row({ space: 8 }) {
              Text('保存到相册')
                .fontSize(12)
                .fontWeight(FontWeight.Medium)
                .fontColor(Theme.onAccent)
                .height(32)
                .padding({ left: 14, right: 14 })
                .borderRadius(16)
                .backgroundColor(Theme.soft('24'))
                .onClick(() => {
                  this.saveOut();
                })
              Text('关闭')
                .fontSize(12)
                .fontColor(Skin.text)
                .height(32)
                .padding({ left: 12, right: 12 })
                .borderRadius(16)
                .backgroundColor(Theme.soft('24'))
                .onClick(() => {
                  this.msg = '';
                })
            }
            .width('100%')
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 10, bottom: 10 })
        .backgroundColor(Skin.card)
        .borderRadius(14)
        .border({ width: 1, color: Theme.hairline })
        .shadow({ radius: 16, color: '#80000000', offsetX: 0, offsetY: 6 })
      }
      .width('100%')
      .padding({ left: 12, right: 12 })
      .justifyContent(FlexAlign.Center)
      .position({ x: 0, y: (this.statusH > 0 ? this.statusH : 36) + 58 })
      .zIndex(60)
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
      .fontColor(i === this.quality ? Theme.onAccent : Skin.text)
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(i === this.quality ? Theme.accent : Skin.card2)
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
      .fontColor(this.outFps === v ? Theme.onAccent : Skin.text)
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(this.outFps === v ? Theme.accent : Skin.card2)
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
      .fontColor(this.brLvl === l ? Theme.onAccent : Skin.text)
      .textAlign(TextAlign.Center)
      .height(36)
      .layoutWeight(1)
      .borderRadius(9)
      .backgroundColor(this.brLvl === l ? Theme.accent : Skin.card2)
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
        .fontColor(Skin.text)
      Row() {
        Blank()
        Text('重置')
          .fontSize(13)
          .fontColor(Skin.sub)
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
      Text(k).fontSize(15).fontColor(Skin.text)
      Blank()
      Text(this.rowVal(idx))
        .fontSize(15)
        .fontColor(can && this.expRow === idx ? this.panelColor() : Skin.sub)
      if (can) {
        Text(this.expRow === idx ? '\u2303' : '\u203A')
          .fontSize(15)
          .fontColor(this.expRow === idx ? this.panelColor() : Skin.dim)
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
        .backgroundColor(Theme.hairline)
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
          Text('输出尺寸').fontSize(11).fontColor(Skin.dim)
          Blank()
          Text(this.resText()).fontSize(11).fontColor(Skin.sub)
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
      .backgroundColor(Skin.bg)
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
          Text('画幅').fontSize(11).fontColor(Skin.dim)
          Blank()
          Text('从画面中心裁切，框外不留').fontSize(11).fontColor(Skin.sub)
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
            .fontColor(Skin.sub)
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
      .backgroundColor(Skin.card)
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
          .backgroundColor(Skin.bg)
          .border({ width: 1, color: Skin.line })
        Column()
          .width(this.arFitW(v))
          .height(this.arFitH(v))
          .borderRadius(2)
          .backgroundColor(this.cropAr === v ? Theme.tint('6B') : Skin.card2)
          .border({
            width: this.cropAr === v ? 1.5 : 1,
            color: this.cropAr === v ? this.panelColor() : Skin.line
          })
      }
      .width(56)
      .height(56)
      .margin({ top: 6 })

      Text(label)
        .fontSize(12)
        .fontWeight(this.cropAr === v ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.cropAr === v ? this.panelColor() : Skin.text)
        .margin({ top: 9 })

      Text(this.arSizeText(v))
        .fontSize(9.5)
        .fontColor(this.cropAr === v ? this.panelColor() : Skin.dim)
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
            .fontColor(Theme.onAccent)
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
          Text(this.hasOv() ? '按所选帧率合成' : '仅合成导出生效').fontSize(11).fontColor(Skin.dim)
          Blank()
          Text('跟随源 ' + (this.fps > 0 ? Math.round(this.fps) : 30) + ' fps')
            .fontSize(11)
            .fontColor(Skin.sub)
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
      .backgroundColor(Skin.bg)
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
          Text('推荐 ' + this.recMbps() + ' Mbps').fontSize(11).fontColor(Skin.dim)
          Blank()
          Text('当前 ' + (this.outBitrate() / 1000000).toFixed(1) + ' Mbps')
            .fontSize(11)
            .fontColor(Skin.sub)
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
      .backgroundColor(Skin.bg)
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
        .backgroundColor(Skin.card2)
        .margin({ top: 8 })

      this.sheetHead()

      Row() {
        Text('视频').fontSize(12).fontColor(Skin.dim)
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
        Text('原画直出').fontSize(15).fontColor(Skin.text)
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
          .fontColor(Skin.dim)
          .maxLines(1)
        Blank()
        Text('预计 ' + this.estSize() + ' MB')
          .fontSize(11)
          .fontColor(Skin.sub)
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
      .margin({ top: 8 })

      Row() {
        Text(this.busy ? '导出中' : '导出')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.onAccent)
          .textAlign(TextAlign.Center)
          .width('100%')
          .height(52)
          .borderRadius(26)
          .backgroundColor(this.busy ? '#4A4A4A' : Theme.accent)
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
    .backgroundColor(Skin.card)
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK, { colorMode: Theme.dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT })
    .border({ width: { top: 1 }, color: Theme.hairline })
    .shadow({ radius: 30, color: Theme.dockShadow, offsetX: 0, offsetY: -12 })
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
    if (n === 'minus') { return $r('app.media.ei_minus'); }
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
    if (n === 'frame') { return $r('app.media.ei_cover'); }
    if (n === 'focus') { return $r('app.media.ei_focus'); }
    return $r('app.media.ei_dot');
  }

  /** 图标：on=true 用主题强调色，否则纯白（深色工作台上的常态色） */
  @Builder
  ic(n: string, s: number, on: boolean) {
    Image(this.icRes(n))
      .width(s)
      .height(s)
      .objectFit(ImageFit.Contain)
      .fillColor(on ? Theme.accent : Skin.text)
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
        Line().width(15).height(15).startPoint([0, 0]).endPoint([15, 15]).stroke(Skin.text).strokeWidth(1.6)
        Line().width(15).height(15).startPoint([15, 0]).endPoint([0, 15]).stroke(Skin.text).strokeWidth(1.6)
        Circle().width(5).height(5).fill('#00000000').border({ width: 1.6, color: Skin.text }).position({ x: 0, y: 13 })
        Circle().width(5).height(5).fill('#00000000').border({ width: 1.6, color: Skin.text }).position({ x: 15, y: 13 })
      } else if (k === 1) {
        Row().width(14).height(1.6).backgroundColor(Skin.text).position({ x: 0, y: 6 })
        Row().width(4).height(1.6).backgroundColor(Skin.text).position({ x: 5, y: 3 })
        Row()
          .width(11)
          .height(11)
          .border({ width: 1.4, color: Skin.text })
          .borderRadius(2)
          .position({ x: 1.5, y: 9 })
      } else if (k === 2) {
        Text('↺').fontSize(17).fontColor(Skin.text)
      } else if (k === 3) {
        Text('↻').fontSize(17).fontColor(Skin.text)
      } else if (k === 4 || k === 5) {
        Line().width(12).height(0).startPoint([0, 0]).endPoint([12, 0]).stroke(Skin.text).strokeWidth(1.4)
        if (k === 4) {
          Polygon({ width: 7, height: 9 }).points([[7, 0], [0, 4.5], [7, 9]]).fill(Skin.text).strokeWidth(0).position({ x: -2, y: 4 })
        } else {
          Polygon({ width: 7, height: 9 }).points([[0, 0], [7, 4.5], [0, 9]]).fill(Skin.text).strokeWidth(0).position({ x: 17, y: 4 })
        }
      } else if (k === 6) {
        Polygon({ width: 13, height: 11 })
          .points([[0, 3.5], [3.5, 3.5], [8, 0], [8, 11], [3.5, 7.5], [0, 7.5]])
          .fill(Skin.text)
          .strokeWidth(0)
        if (this.muted) {
          Column().width(1.6).height(16).backgroundColor(Skin.sub).rotate({ angle: 40 }).position({ x: 8, y: 3 })
        }
      } else if (k === 7) {
        Text('⟲').fontSize(17).fontColor(Skin.text)
      } else if (k === 8) {
        Line().width(2).height(12).startPoint([0, 0]).endPoint([0, 0]).stroke('#00000000').strokeWidth(0)
        Column().width(2).height(10).backgroundColor(Skin.text).position({ x: 3, y: 0 })
        Polygon({ width: 9, height: 7 }).points([[0, 0], [9, 0], [4.5, 7]]).fill(Skin.text).strokeWidth(0).position({ x: 0, y: 9 })
        Line().width(10).height(0).startPoint([0, 0]).endPoint([10, 0]).stroke(Skin.text).strokeWidth(1.6).position({ x: 0, y: 18 })
      } else {
        Column().width(2).height(10).backgroundColor(Skin.text).position({ x: 3, y: 6 })
        Polygon({ width: 9, height: 7 }).points([[0, 7], [9, 7], [4.5, 0]]).fill(Skin.text).strokeWidth(0).position({ x: 0, y: 0 })
        Line().width(10).height(0).startPoint([0, 0]).endPoint([10, 0]).stroke(Skin.text).strokeWidth(1.6).position({ x: 0, y: 18 })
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
      .fontColor(Skin.text)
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
      .backgroundColor(Skin.card2)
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
      .backgroundColor(i === this.fx ? Theme.tint('33') : Skin.card2)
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
        .fontSize(16)
        .fontColor(Skin.text)
        .height(26)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(10.5)
        .fontColor(Skin.text)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .height(58)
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
            .fontColor(Skin.text)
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

  /** 文字样式条：颜色 / 描边 / 底衬 / 字号（选中文字时从二级条「样式」展开） */
  @Builder
  txtStyleBar() {
    Column({ space: 6 }) {
      Row({ space: 4 }) {
        Text('颜色').fontSize(11).fontColor(Skin.sub).width(30)
        ForEach(['#FFFFFF', '#FFE066', '#FF8A8A', '#7ED6A5', '#7CC4FF', '#FF9BD8'], (c: string) => {
          Stack({ alignContent: Alignment.Center }) {
            Circle().width(20).height(20).fill(c)
            if (this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].color === c) {
              Circle().width(26).height(26).fillOpacity(0)
                .stroke('#FFFFFF').strokeWidth(2)
            }
          }
          .width(32)
          .height(30)
          .onClick(() => {
            lastTxtColor = c;
            this.patchOv(this.selOv, (o: Overlay) => {
              o.color = c;
            });
          })
        }, (c: string) => 'tsc' + c)
      }
      .width('100%')
      .height(32)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)

      Row({ space: 8 }) {
        Text(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].outline ? '描边 开' : '描边 关')
          .fontSize(12)
          .fontColor(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].outline ? Theme.onAccent : Skin.text)
          .height(32)
          .padding({ left: 12, right: 12 })
          .borderRadius(16)
          .backgroundColor(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].outline ? Theme.accent : Skin.card2)
          .onClick(() => {
            this.patchOv(this.selOv, (o: Overlay) => {
              o.outline = !o.outline;
              lastTxtOutline = o.outline;
            });
          })
        Text(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].bgOn ? '底衬 开' : '底衬 关')
          .fontSize(12)
          .fontColor(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].bgOn ? Theme.onAccent : Skin.text)
          .height(32)
          .padding({ left: 12, right: 12 })
          .borderRadius(16)
          .backgroundColor(this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].bgOn ? Theme.accent : Skin.card2)
          .onClick(() => {
            this.patchOv(this.selOv, (o: Overlay) => {
              o.bgOn = !o.bgOn;
              lastTxtBgOn = o.bgOn;
            });
          })
        Blank()
        Text('A−')
          .fontSize(12)
          .fontColor(Skin.text)
          .width(38)
          .height(32)
          .textAlign(TextAlign.Center)
          .borderRadius(16)
          .backgroundColor(Skin.card2)
          .onClick(() => {
            this.patchOv(this.selOv, (o: Overlay) => {
              o.size = o.size > 12 ? o.size - 4 : 12;
              lastTxtSize = o.size;
            });
          })
        Text('A+')
          .fontSize(12)
          .fontColor(Skin.text)
          .width(38)
          .height(32)
          .textAlign(TextAlign.Center)
          .borderRadius(16)
          .backgroundColor(Skin.card2)
          .onClick(() => {
            this.patchOv(this.selOv, (o: Overlay) => {
              o.size = o.size < 96 ? o.size + 4 : 96;
              lastTxtSize = o.size;
            });
          })
      }
      .width('100%')
      .height(34)
      .padding({ left: 14, right: 14 })
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height(84)
    .justifyContent(FlexAlign.Center)
  }

  /** 三段式页脚：左 ✕ 取消 / 中 标题 / 右 ✓ 完成（系统图库同序） */
  @Builder
  panelFoot() {
    Row({ space: 0 }) {
      Text('✕')
        .fontSize(16)
        .fontColor(Skin.text)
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
        .fontSize(16)
        .fontColor(on ? this.panelColor() : Skin.text)
        .height(26)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(10.5)
        .fontColor(on ? this.panelColor() : Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .height(58)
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

  /** 紧凑二级条格（矢量图标 + 文字，宽 44~52，用于一屏放满不横滑） */
  @Builder
  subBtnC(k: number, label: string, w: number, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.barIco(k)
      }
      .width(24)
      .height(24)
      Text(label)
        .fontSize(10.5)
        .fontColor(Skin.text)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(w)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 紧凑二级条格（任意矢量图标 + 开启高亮） */
  @Builder
  subIcoC(icon: string, label: string, on: boolean, w: number, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.ic(icon, 21, on)
      }
      .width(24)
      .height(24)
      Text(label)
        .fontSize(10.5)
        .fontColor(on ? this.panelColor() : Skin.sub)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(w)
    .height(56)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 底栏返回圆钮 */
  @Builder
  barBack(action: () => void) {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(9)
        .height(2)
        .borderRadius(1)
        .backgroundColor(Skin.text)
        .rotate({ angle: -45 })
        .translate({ x: 0, y: -2.8 })
      Row()
        .width(9)
        .height(2)
        .borderRadius(1)
        .backgroundColor(Skin.text)
        .rotate({ angle: 45 })
        .translate({ x: 0, y: 2.8 })
    }
    .width(40)
    .height(40)
    .borderRadius(20)
    .backgroundColor(Skin.card2)
    .scale({ x: this.backFlash ? 0.88 : 1, y: this.backFlash ? 0.88 : 1 })
    .animation({ duration: 140, curve: Curve.FastOutSlowIn })
    .margin({ left: 6, right: 4 })
    .onClick(() => {
      this.backFlash = true;
      setTimeout(() => { this.backFlash = false; }, 140);
      action();
    })
  }

  /** 底栏宽格：图标 + 文字（配乐三入口 / 画中画入口等） */
  @Builder
  barWide(icon: string, label: string, action: () => void) {
    Column({ space: 3 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.icColor(icon, 25, Skin.text)
      }
      .width(28)
      .height(26)
      Text(label)
        .fontSize(11)
        .fontColor(Skin.text)
        .height(15)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(100)
    .height(58)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 画幅底栏格：图标 + 文字 + 选中白点 */
  @Builder
  arBarItem(glyph: string, label: string, active: boolean, w: number, action: () => void) {
    Column({ space: 1 }) {
      Text(glyph)
        .fontSize(glyph.length > 1 ? 13 : 17)
        .fontWeight(glyph.length > 1 ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(active ? Theme.accent : Skin.text)
        .height(25)
        .textAlign(TextAlign.Center)
      Text(label)
        .fontSize(11)
        .fontColor(active ? Theme.accent : Skin.sub)
        .height(15)
        .textAlign(TextAlign.Center)
        .maxLines(1)
      Circle()
        .width(4)
        .height(4)
        .fill(active ? Theme.accent : '#00000000')
        .margin({ top: 3 })
    }
    .width(w)
    .height(60)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 画幅面板矢量图标格（旋转 / 镜像，选中白点） */
  @Builder
  arIcoItem(icon: string, label: string, active: boolean, w: number, action: () => void) {
    Column({ space: 1 }) {
      Stack({ alignContent: Alignment.Center }) {
        this.ic(icon, 22, active)
      }
      .width(26)
      .height(25)
      Text(label)
        .fontSize(11)
        .fontColor(active ? this.panelColor() : Skin.sub)
        .height(15)
        .textAlign(TextAlign.Center)
        .maxLines(1)
      Circle()
        .width(4)
        .height(4)
        .fill(active ? this.panelColor() : '#00000000')
        .margin({ top: 3 })
    }
    .width(w)
    .height(60)
    .flexShrink(0)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 二级条返回键：细线圆圈 + 简洁返回箭头，点击返回一级坞 */
  @Builder
  subBackTitle(action: () => void) {
    Stack({ alignContent: Alignment.Center }) {
      Row()
        .width(9.5)
        .height(2.2)
        .borderRadius(1.1)
        .backgroundColor(Theme.accent)
        .rotate({ angle: -45 })
        .translate({ x: 0, y: -3 })
      Row()
        .width(9.5)
        .height(2.2)
        .borderRadius(1.1)
        .backgroundColor(Theme.accent)
        .rotate({ angle: 45 })
        .translate({ x: 0, y: 3 })
    }
    .width(36)
    .height(36)
    .borderRadius(18)
    .border({ width: 1.2, color: Theme.tint('33') })
    .margin({ left: 4, right: 4 })
    .flexShrink(0)
    .onClick(action)
  }

  /** 二级条 / 各功能面板底栏：‹ 返回 + 功能格（按设计稿逐页对齐） */
  @Builder
  subBar() {
    Row({ space: 0 }) {
      this.subBackTitle(() => {
        this.pSet(0);
        this.speedOpen = false;
        this.volOpen = false;
        this.txtOpen = false;
        this.txtStyle = false;
        this.panelRefresh();
      })

      if (this.panel === 4 && !this.selIsText()) {
        /* 04 文字·添加：居中单入口「添加文字」 */
        Row() {
          Column({ space: 2 }) {
            Stack({ alignContent: Alignment.BottomEnd }) {
              Image($r('app.media.ei_text'))
                .width(25)
                .height(25)
                .objectFit(ImageFit.Contain)
                .fillColor(Skin.text)
              Stack({ alignContent: Alignment.Center }) {
                Row()
                  .width(10)
                  .height(10)
                  .borderRadius(5)
                  .backgroundColor(Skin.card2)
                Image($r('app.media.ei_plus'))
                  .width(7)
                  .height(7)
                  .objectFit(ImageFit.Contain)
                  .fillColor(Skin.text)
              }
              .width(10)
              .height(10)
            }
            .width(30)
            .height(28)

            Text('添加文字')
              .fontSize(11.5)
              .fontColor(Skin.text)
          }
          .height(56)
          .justifyContent(FlexAlign.Center)
        }
        .layoutWeight(1)
        .height(56)
        .justifyContent(FlexAlign.Center)
        .onClick(() => {
          if (this.txtOpen) {
            this.txtOpen = false;
            this.panelRefresh();
          } else {
            this.openTxtInput();
          }
        })
        /* 右侧等宽占位：抵消左侧返回键（44vp），让「添加文字」对齐整条胶囊正中 */
        Row()
          .width(44)
          .height(1)
      } else {
        Scroll() {
          Row({ space: 0 }) {
            if (this.panel === 1) {
              /* 剪辑面板一屏七格：分割 / 删除 / 复制 / 变速 / 音量 / 滤镜 / 贴纸（裁剪并入底栏「画幅」） */
              this.subBtnC(0, '分割', 42, () => {
                this.split();
              })
              this.subBtnC(8, '删除', 42, () => {
                this.removeSel();
              })
              this.subBtnC(1, '复制', 42, () => {
                this.dupSel();
              })
              this.subIcoC('wave', this.speedPct === 100 ? '变速' : fmtSpeed(this.speedPct), this.speedOpen, 42, () => {
                this.speedOpen = !this.speedOpen;
                this.volOpen = false;
                this.panelRefresh();
              })
              this.subIcoC('speaker', this.volPct === 100 ? '音量' : this.volPct + '%', this.volOpen, 42, () => {
                this.volOpen = !this.volOpen;
                this.speedOpen = false;
                this.panelRefresh();
              })
              this.subBtnC(12, '滤镜', 42, () => {
                this.pSet(7);
                this.panelRefresh();
              })
              this.subIcoC('sticker', '贴纸', false, 42, () => {
                this.pSet(5);
                this.panelRefresh();
              })
            } else if (this.panel === 2) {
              /* 配乐面板：本地音频 / 音频提取 */
              this.barWide('audio', '本地音频', () => {
                this.pickBgm();
              })
              this.barWide('wave', '音频提取', () => {
                this.extractAudio(-1);
              })
            } else if (this.panel === 3) {
              this.subBtn(10, '取当前帧', () => {
                this.makeCover();
              })
              this.subBtn(8, '清除封面', () => {
                this.coverPath = '';
                promptAction.showToast({ message: '封面已清除' });
              })
            } else if (this.panel === 4) {
              /* 05 文字·选中：添加文字 / 编辑 / 分割 / 复制 / 删除（全矢量图标，紧凑一屏） */
              this.subBtnC(9, '添加文字', 54, () => {
                this.openTxtInput();
              })
              this.subBtnC(11, '编辑', 50, () => {
                this.pSet(4);
                this.txtOpen = true;
                this.panelRefresh();
                setTimeout(() => {
                  try {
                    this.getUIContext().getFocusController().requestFocus('txtInput');
                  } catch (e) {
                  }
                }, 150);
              })
              this.subBtnC(0, '分割', 50, () => {
                this.splitOv();
              })
              this.subBtnC(1, '复制', 50, () => {
                this.dupOv();
              })
              this.subBtnC(8, '删除', 50, () => {
                this.delOverlay();
              })
            } else if (this.panel === 5) {
              ForEach(STICKERS, (sym: string) => {
                this.subSticker(sym)
              }, (sym: string) => 'sb' + sym)
              this.subIcoC('minus', '小一点', false, 60, () => {
                this.patchOv(this.selOv, (o: Overlay) => {
                  o.size = o.size > 16 ? o.size - 8 : 16;
                });
              })
              this.subIcoC('plus', '大一点', false, 60, () => {
                this.patchOv(this.selOv, (o: Overlay) => {
                  o.size = o.size < 140 ? o.size + 8 : 140;
                });
              })
              this.subBtn(8, '删贴纸', () => {
                this.delOverlay();
              })
            } else if (this.panel === 6) {
              /* 画中画：新增（选视频）/ 居中 / 删除；缩放直接在预览双指捏合 */
              this.subIcoOn('pip', '新增画中画', false, () => {
                this.addPip();
              })
              this.subBtn(13, '居中', () => {
                if (this.selOv >= 0 && this.selOv < this.overlays.length && this.overlays[this.selOv].kind === 3) {
                  this.patchOv(this.selOv, (o: Overlay) => {
                    o.xr = 0.5;
                    o.yr = 0.5;
                  });
                } else {
                  this.pipXr = 0.5;
                  this.pipYr = 0.5;
                }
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
              this.subIcoC('minus', '减弱', false, 60, () => {
                this.fxStrength = this.fxStrength > 15 ? this.fxStrength - 15 : 0;
              })
              this.subIcoC('plus', '加强', false, 60, () => {
                this.fxStrength = this.fxStrength < 100 ? this.fxStrength + 15 : 100;
              })
              this.subBtn(16, '关闭', () => {
                this.fx = 0;
              })
            } else if (this.panel === 8) {
              this.subIcoC('frame', '相册', false, 60, () => {
                this.confirmPick(0);
              })
              this.subIcoC('download', '导入', false, 60, () => {
                this.confirmPick(1);
              })
              this.subIcoC('redo', '刷新', false, 60, () => {
                this.openLib();
              })
            } else if (this.panel === 10) {
              /* 画幅：原画 / 9:16 / 1:1 / 16:9 / 旋转 / 镜像（旋转、镜像用矢量图标） */
              this.arBarItem('原', '原画', this.cropAr === 0, 48, () => {
                this.cropAr = 0;
              })
              this.arBarItem('9:16', '9:16', this.cropAr === 0.5625, 48, () => {
                this.cropAr = 0.5625;
              })
              this.arBarItem('1:1', '1:1', this.cropAr === 1, 48, () => {
                this.cropAr = 1;
              })
              this.arBarItem('16:9', '16:9', this.cropAr === 1.7778, 48, () => {
                this.cropAr = 1.7778;
              })
              this.arIcoItem('redo', '旋转', false, 52, () => {
                this.rot90 = (this.rot90 + 1) % 4;
              })
              this.arIcoItem('mirror', '镜像', this.mirror, 52, () => {
                this.mirror = !this.mirror;
              })
            }
          }
          .height(56)
          .constraintSize({ minWidth: '100%' })
          .justifyContent(FlexAlign.Center)
          .padding({ right: this.panel === 1 ? 4 : (this.panel === 10 ? 6 : (this.subScrollable() ? 60 : 18)) })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.TopStart)
        .layoutWeight(1)
        .height(56)
      }
    }
    .width('100%')
    .height(56)
    .flexShrink(0)
  }

  /** 选中片段后的底部条：前反 + 分割 / 删除 / 复制 / 变速 / 裁剪 */
  @Builder
  segBar() {
    Row() {
      this.barBack(() => {
        this.selOn = false;
        this.panelRefresh();
      })
      Scroll() {
        Row({ space: 0 }) {
          this.subBtnC(0, '分割', 42, () => {
            this.split();
          })
          this.subBtnC(8, '删除', 42, () => {
            this.removeSel();
          })
          this.subBtnC(1, '复制', 42, () => {
            this.dupSel();
          })
          this.subIcoC('wave', this.speedPct === 100 ? '变速' : fmtSpeed(this.speedPct), this.speedOpen, 42, () => {
            this.selOn = false;
            this.pSet(1);
            this.speedOpen = true;
            this.volOpen = false;
            this.panelRefresh();
          })
          this.subIcoC('speaker', this.volPct === 100 ? '音量' : this.volPct + '%', this.volOpen, 42, () => {
            this.selOn = false;
            this.pSet(1);
            this.volOpen = true;
            this.speedOpen = false;
            this.panelRefresh();
          })
          this.subBtnC(12, '滤镜', 42, () => {
            this.selOn = false;
            this.pSet(7);
            this.panelRefresh();
          })
          this.subIcoC('sticker', '贴纸', false, 42, () => {
            this.selOn = false;
            this.pSet(5);
            this.panelRefresh();
          })
        }
        .height(56)
        .constraintSize({ minWidth: '100%' })
        .justifyContent(FlexAlign.Center)
        .padding({ right: 4 })
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
      .layoutWeight(1)
      .height(56)
    }
    .width('91.5%')
    .height(60)
    .padding({ left: 6, right: 8 })
    .borderRadius(30)
    .backgroundColor(Skin.dock)
    .shadow({ radius: 22, color: '#59000000', offsetX: 0, offsetY: 8 })
  }

  /** 时间轴左砖 1：原声开关（192px 位图：喇叭 + 两道声波；关掉换成灰喇叭 + 斜杠） */
  @Builder
  tlSoundIco() {
    Image(this.muted ? $r('app.media.ei_mute') : $r('app.media.ei_speaker'))
      .width(22)
      .height(22)
      .objectFit(ImageFit.Contain)
      .fillColor(this.muted ? Theme.red : Skin.text)
      .draggable(false)
  }

  /** 时间轴左砖 2：封面（矢量：画框 + 远山 + 太阳） */
  @Builder
  tlCoverIco() {
    Image($r('app.media.ei_cover'))
      .width(22)
      .height(22)
      .objectFit(ImageFit.Contain)
      .fillColor(Skin.text)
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
      .backgroundColor(Theme.soft('1F'))
      .border({ width: 1, color: Theme.hairline })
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
      .backgroundColor(Theme.soft('1F'))
      .border({ width: 1, color: Theme.hairline })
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

  /** 时间轴封面卡：与胶片轨同高，贴在 0 秒左侧随内容滚动（仿图库「设置封面」） */
  @Builder
  coverCard() {
    Stack({ alignContent: Alignment.Center }) {
      if (this.coverPath.length > 0) {
        Image(this.fileUri(this.coverPath))
          .width(92)
          .height(92)
          .objectFit(ImageFit.Cover)
          .draggable(false)
      } else if (this.thumbVer >= 0 && this.posterPm() !== undefined) {
        Image(this.posterPm())
          .width(92)
          .height(92)
          .objectFit(ImageFit.Cover)
          .draggable(false)
      } else {
        Row()
          .width(92)
          .height(92)
          .backgroundColor(Skin.card2)
      }
      Column()
        .width(92)
        .height(92)
        .linearGradient({
          angle: 180,
          colors: [['#00000000', 0.30], ['#99000000', 1.0]]
        })
      Text('设置封面')
        .fontSize(15)
        .fontColor('#FFFFFF')
    }
    .width(92)
    .height(92)
    .borderRadius(5)
    .clip(true)
    .onClick(() => {
      this.pSet(3);
      this.panelRefresh();
    })
  }

  /** 顶栏撤销/重做：圆头弯钩箭头（仿图库），mirror=true 向右为重做 */
  @Builder
  histGlyph(mirror: boolean, color: string) {
    Stack({ alignContent: Alignment.Center }) {
      if (!mirror) {
        Path()
          .width(24)
          .height(24)
          .commands('M8.5 4 L4 8.5 L8.5 13')
          .fill('none')
          .stroke(color)
          .strokeWidth(2.1)
          .strokeLineCap(LineCapStyle.Round)
          .strokeLineJoin(LineJoinStyle.Round)
        Path()
          .width(24)
          .height(24)
          .commands('M4.5 8.5 H14.5 A5.25 5.25 0 1 1 14.5 19 H8')
          .fill('none')
          .stroke(color)
          .strokeWidth(2.1)
          .strokeLineCap(LineCapStyle.Round)
      } else {
        Path()
          .width(24)
          .height(24)
          .commands('M15.5 4 L20 8.5 L15.5 13')
          .fill('none')
          .stroke(color)
          .strokeWidth(2.1)
          .strokeLineCap(LineCapStyle.Round)
          .strokeLineJoin(LineJoinStyle.Round)
        Path()
          .width(24)
          .height(24)
          .commands('M19.5 8.5 H9.5 A5.25 5.25 0 1 0 9.5 19 H16')
          .fill('none')
          .stroke(color)
          .strokeWidth(2.1)
          .strokeLineCap(LineCapStyle.Round)
      }
    }
    .width(24)
    .height(24)
  }

  /** 顶栏第三钮：渐变描边胶片卷（仿图库） */
  @Builder
  reelGlyph() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row()
        .width(25)
        .height(25)
        .borderRadius(12.5)
        .linearGradient({
          angle: 135,
          colors: [['#4F8CFF', 0.0], ['#7E78FF', 0.55], ['#B77CFF', 1.0]]
        })
      Row()
        .width(20)
        .height(20)
        .borderRadius(10)
        .backgroundColor(Skin.card2)
        .position({ x: 2.5, y: 2.5 })
      Circle().width(3.6).height(3.6).fill('#9A7BFF').position({ x: 11.2, y: 4.4 })
      Circle().width(3.6).height(3.6).fill('#9A7BFF').position({ x: 5.4, y: 8.6 })
      Circle().width(3.6).height(3.6).fill('#9A7BFF').position({ x: 17.0, y: 8.6 })
      Circle().width(3.6).height(3.6).fill('#9A7BFF').position({ x: 7.6, y: 14.8 })
      Circle().width(3.6).height(3.6).fill('#9A7BFF').position({ x: 14.8, y: 14.8 })
    }
    .width(25)
    .height(25)
  }

  /** 顶栏第四钮：软盘保存（仿图库） */
  @Builder
  saveGlyph() {
    Stack({ alignContent: Alignment.TopStart }) {
      Row()
        .width(21)
        .height(21)
        .borderRadius(3)
        .border({ width: 1.8, color: Skin.text })
      Row()
        .width(9)
        .height(5.5)
        .borderRadius(1)
        .border({ width: 1.6, color: Skin.text })
        .position({ x: 6, y: 1.2 })
      Row()
        .width(11)
        .height(1.8)
        .borderRadius(0.9)
        .backgroundColor(Skin.text)
        .position({ x: 5, y: 14 })
    }
    .width(21)
    .height(21)
  }

  /** 播放行右侧圆钮：同心圆点环（仿图库） */
  @Builder
  focusGlyph(s: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      ForEach([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11], (i: number) => {
        Circle()
          .width(2)
          .height(2)
          .fill(Skin.text)
          .position({
            x: s / 2 + Math.cos(i * Math.PI / 6) * (s / 2 - 1.2) - 1,
            y: s / 2 + Math.sin(i * Math.PI / 6) * (s / 2 - 1.2) - 1
          })
      }, (i: number) => 'fg' + i)
      Circle()
        .width(s * 0.5)
        .height(s * 0.5)
        .fill('#00000000')
        .border({ width: 1.6, color: Skin.text })
        .position({ x: s * 0.25, y: s * 0.25 })
      Circle()
        .width(3.4)
        .height(3.4)
        .fill(Skin.text)
        .position({ x: s / 2 - 1.7, y: s / 2 - 1.7 })
      Circle()
        .width(8)
        .height(8)
        .fill(Skin.card2)
        .border({ width: 1.4, color: Skin.text })
        .position({ x: s - 9.5, y: s - 9.5 })
    }
    .width(s)
    .height(s)
  }

  /** 空态底部胶囊：返回 + 添加视频（未选素材时不显示无意义的轨道工具） */
  @Builder
  startBar() {
    Row() {
      Stack({ alignContent: Alignment.Center }) {
        Row()
          .width(9)
          .height(2)
          .borderRadius(1)
          .backgroundColor(Skin.text)
          .rotate({ angle: -45 })
          .translate({ x: 0, y: -2.8 })
        Row()
          .width(9)
          .height(2)
          .borderRadius(1)
          .backgroundColor(Skin.text)
          .rotate({ angle: 45 })
          .translate({ x: 0, y: 2.8 })
      }
      .width(40)
      .height(40)
      .borderRadius(20)
      .backgroundColor(Skin.card2)
      .onClick(() => {
        router.back();
      })

      Row({ space: 7 }) {
        this.icColor('plus', 20, Theme.onAccent)
        Text('添加视频')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.onAccent)
      }
      .layoutWeight(1)
      .height(44)
      .margin({ left: 10 })
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .borderRadius(22)
      .backgroundColor(Theme.accent)
      .shadow({ radius: 10, color: Theme.tint('33'), offsetX: 0, offsetY: 3 })
      .onClick(() => {
        this.pickMenu = true;
      })
    }
    .width('91%')
    .height(60)
    .padding({ left: 8, right: 8 })
    .borderRadius(30)
    .backgroundColor(Skin.dock)
    .shadow({ radius: 22, color: '#59000000', offsetX: 0, offsetY: 8 })
  }

  /** 根部胶囊：五个入口（系统图库第一段） */
  @Builder
  capsuleBar() {
    Row() {
      Row({ space: 0 }) {
        ForEach(this.dockEnts(), (d: DockEnt) => {
          Column({ space: 2 }) {
            Image(this.icRes(dockIcoAlt(d.kind)))
              .width(25)
              .height(25)
              .objectFit(ImageFit.Contain)
              .fillColor(Skin.text)
            Text(d.label)
              .fontSize(11)
              .fontWeight(FontWeight.Regular)
              .fontColor(Skin.sub)
              .maxLines(1)
          }
          .layoutWeight(1)
          .height(52)
          .margin({ left: 1, right: 1 })
          .borderRadius(16)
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
      .width('91.5%')
      .height(60)
      .padding({ left: 12, right: 12 })
      .borderRadius(30)
      .backgroundColor(Skin.dock)
      .shadow({ radius: 22, color: '#59000000', offsetX: 0, offsetY: 8 })
    }
    .width('100%')
    .height(60)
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
        .fontSize(10.5)
        .fontColor(this.panelColor())
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .flexShrink(0)
    .height(58)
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
        .fontSize(10.5)
        .fontColor(Skin.text)
        .height(16)
        .textAlign(TextAlign.Center)
        .maxLines(1)
    }
    .width(60)
    .flexShrink(0)
    .height(58)
    .justifyContent(FlexAlign.Center)
    .onClick(action)
  }

  /** 音频二级条单元：图标 + 文字（剪映底栏形态） */
  @Builder
  audBtn(k: number, label: string, on: boolean, action: () => void) {
    Column({ space: 3 }) {
      this.audIco(k, on)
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
  audIco(k: number, on: boolean) {
    this.ic(audName(k), 26, on)
  }

  /** 片段二级工具条单元：图标 + 文字（剪映选中片段态） */
  @Builder
  segBtn(k: number, label: string, action: () => void) {
    Column({ space: 3 }) {
      this.segIco(k, Skin.text)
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
      .backgroundColor(Skin.card2)
      .onClick(action)
  }

  /** 选中文字的浮动菜单（编辑/复制/删除） */
  @Builder
  ovFloatMenu(ov: Overlay) {
    Row({ space: 0 }) {
      Text('编辑')
        .fontSize(13.5)
        .fontColor(Skin.text)
        .layoutWeight(1)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.pSet(4);
          this.txtOpen = true;
          this.panelRefresh();
          setTimeout(() => {
            try {
              this.getUIContext().getFocusController().requestFocus('txtInput');
            } catch (e) {
            }
          }, 150);
        })
      Text('复制')
        .fontSize(13.5)
        .fontColor(Skin.text)
        .layoutWeight(1)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.dupOv();
        })
      Text('删除')
        .fontSize(13.5)
        .fontColor(Skin.text)
        .layoutWeight(1)
        .height(40)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.delOverlay();
        })
    }
    .width(178)
    .height(44)
    .borderRadius(22)
    .backgroundColor(Skin.card2)
    .shadow({ radius: 14, color: '#66000000', offsetX: 0, offsetY: 6 })
    .position({ x: this.ovMenuX(ov), y: this.ovMenuY(ov) })
    .zIndex(18)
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