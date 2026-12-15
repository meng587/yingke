import { router, promptAction, display, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Theme, Fmt } from '../common/Theme';
import { AppStore } from '../store/AppStore';
import { Exporter } from '../service/Exporter';
import { NativeTool } from '../service/NativeTool';

/** 预览区上的一个遮盖框（单位 vp，坐标相对预览画面左上角） */
class WBox {
  x: number = 0;
  y: number = 0;
  w: number = 0;
  h: number = 0;
  t0: number = 0;        // 生效起点（毫秒，相对片头）
  t1: number = -1;       // 生效终点（毫秒，-1 = 到片尾）
  track: boolean = false; // 跟随水印位移
}

@Entry
@Component
struct Watermark {
  @State srcPath: string = '';
  @State srcName: string = '';
  @State srcW: number = 0;
  @State srcH: number = 0;
  @State rot: number = 0;
  @State durMs: number = 0;
  @State bitrate: number = 0;
  @State cover: image.PixelMap | null = null;

  @State pvW: number = 375;
  @State slotH: number = 220;     // 预览槽可用高度（自适应）
  @State fitW: number = 0;
  @State fitH: number = 0;
  @State zoom: number = 1;        // 预览缩放倍率（1× 为整幅适配）
  @State tx: number = 0;          // 预览平移（vp）
  @State ty: number = 0;
  private pvWinX: number = 0;   // 预览视口在窗口内的左上角
  private pvWinY: number = 0;
  private cWinX: number = 0;    // 内容层（画面）在窗口内的左上角
  private cWinY: number = 0;
  private pvDirty: boolean = true;
  private hitOnDown: boolean = false;
  private panning: boolean = false;
  private panTx0: number = 0;
  private panTy0: number = 0;
  private downWX: number = 0;
  private downWY: number = 0;
  private tapWX: number = 0;
  private tapWY: number = 0;
  private tapMs: number = 0;    // 上一次轻点的时刻/位置，用于识别双击复位
  private tapX: number = 0;
  private tapY: number = 0;

  @State boxes: WBox[] = [];
  @State tmpBox: WBox | null = null;

  @State fps: number = 30;        // 帧率（帧步进用）
  @State playMs: number = 0;      // 时间轴当前位置（毫秒）
  @State frame: image.PixelMap | null = null;  // 当前时刻的帧
  @State selIdx: number = -1;     // 正在编辑时段的框
  @State tOpen: boolean = false;  // 起止滑块是否展开

  @State mode: number = 2;        // 0 马赛克 1 模糊 2 抹除（默认抹除，最干净）
  @State strength: number = 8;    // 马赛克块 px / 模糊半径 / 抹除柔化
  @State cmp: boolean = false;    // 完成页"按住看原片"

  @State busy: boolean = false;
  @State prog: number = 0;
  @State msg: string = '';

  @State sheet: number = 0;       // 0 无 1 来源 2 完成
  @State resultPath: string = '';
  @State resultSize: number = 0;
  @State lastErr: string = '';


  private pinching: boolean = false;
  private z0: number = 1;
  private tx0: number = 0;
  private ty0: number = 0;
  private pcx: number = 0;
  private pcy: number = 0;
  private px0: number = 0;
  private py0: number = 0;
  private drawing: boolean = false;

  private gen: media.AVImageGenerator | null = null;
  private genFile: fs.File | null = null;
  private genPath: string = '';
  private pendMs: number = 0;
  private pullTimer: number = -1;
  @State statusH: number = 0;      // 沉浸式全屏时的状态栏高度（vp）
  private winObj: window.Window | null = null;
  @State navH: number = 0;         // 底部导航条高度（vp）

  /** 片长（毫秒） */
  totalMs(): number {
    return Math.max(1, Math.round(this.durMs / 1000));
  }

  /** 进入本页：窗口全屏沉浸，画面可用高度更大（鸿蒙 setWindowLayoutFullScreen） */
  async fullScreen(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const w: window.Window = await window.getLastWindow(ctx);
      this.winObj = w;
      await w.setWindowLayoutFullScreen(true);
      /* 背景铺到系统栏区域，但内容按避让区留白：系统栏显示或自动隐藏都不会压住标题 */
      const area: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const na: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(area.topRect.height)));
      this.navH = Math.max(0, Math.round(this.getUIContext().px2vp(na.bottomRect.height)));
      await w.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: Theme.text
      });
      hilog.info(0x0000, 'shiyi', 'fullscreen on status=%{public}d nav=%{public}d', this.statusH, this.navH);
    } catch (err) {
      hilog.warn(0x0000, 'shiyi', 'full screen unsupported');
    }
  }

  /** 离开本页：还原系统栏，回到普通布局 */
  async exitFullScreen(): Promise<void> {
    this.statusH = 0;
    try {
      if (this.winObj === null) {
        return;
      }
      /* 全局已是沉浸式：离开时不退出全屏，只把系统栏恢复成透明、浅色图标 */
      await this.winObj.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: Theme.text,
        navigationBarColor: '#00000000',
        navigationBarContentColor: Theme.text,
        isStatusBarLightIcon: true,
        isNavigationBarLightIcon: true
      });
    } catch (err) {
      hilog.warn(0x0000, 'shiyi', 'restore system bar fail');
    }
  }

  onPageShow(): void {
    this.fullScreen();
  }

  onPageHide(): void {
    this.exitFullScreen();
  }

  aboutToAppear(): void {
    /* 预览区可用宽度 = 屏宽（vp）减两侧留白 */
    try {
      const d: display.Display = display.getDefaultDisplaySync();
      const w: number = d.width / d.densityPixels - 16;
      if (w > 120) {
        this.pvW = w;
      }
    } catch (e) {
      // 用默认值兜底
    }
    const p: Object = router.getParams() as Object;
    if (p !== undefined && p !== null) {
      const src: string = (p as Record<string, Object>)['path'] as string;
      if (src !== undefined && src !== null && src.length > 0) {
        this.loadSrc(src);
      }
    }
  }

  /** 自测用：直接拿沙箱 outputs 里一条视频，免走系统选择器 */
  async debugAdd(): Promise<void> {
    try {
      const dir: string = AppStore.outputDir();
      const names: string[] = fs.listFileSync(dir);
      const cand: string[] = [];
      const candA: string[] = [];
      for (let i = 0; i < names.length; i++) {
        const n: string = names[i];
        if (n.lastIndexOf('.mp4') === n.length - 4 && n.indexOf('去水印_') !== 0) {
          const p: string = dir + '/' + n;
          cand.push(p);
          try {
            const m0 = NativeTool.probe(p);
            if (m0 !== null && m0.hasVideo && m0.hasAudio) {
              candA.push(p);
            }
          } catch (e) {
            // 跳过
          }
        }
      }
      /* 有音轨的优先：覆盖"重编码后合并音频"这条路径 */
      const list: string[] = candA.length > 0 ? candA : cand;
      list.sort((a: string, b: string) => {
        const la: number = a.indexOf('/edit_') >= 0 ? 0 : 1;
        const lb: number = b.indexOf('/edit_') >= 0 ? 0 : 1;
        if (la !== lb) {
          return la - lb;
        }
        try {
          return fs.statSync(a).size - fs.statSync(b).size;
        } catch (e) {
          return 0;
        }
      });
      for (let i = 0; i < list.length; i++) {
        const p: string = list[i];
        try {
          const meta = NativeTool.probe(p);
          if (meta === null || !meta.hasVideo) {
            continue;
          }
          await this.loadSrc(p);
          this.toast('自测载入 ' + meta.width + '×' + meta.height + ' r' + meta.rotation
            + (meta.hasAudio ? ' 有音' : ' 静音'));
          return;
        } catch (e) {
          // 跳过
        }
      }
      this.toast('沙箱里没有可用视频');
    } catch (e) {
      this.toast('自测读取失败');
    }
  }

  toast(m: string): void {
    promptAction.showToast({ message: m, duration: 1600 });
  }

  /** 视频旋转后（手机看到的）画幅宽高 */
  dispW(): number {
    return (this.rot === 90 || this.rot === 270) ? this.srcH : this.srcW;
  }

  dispH(): number {
    return (this.rot === 90 || this.rot === 270) ? this.srcW : this.srcH;
  }

  rot90(): boolean {
    return this.rot === 90 || this.rot === 270;
  }

  recalcFit(): void {
    const dw: number = this.dispW();
    const dh: number = this.dispH();
    if (dw <= 0 || dh <= 0 || this.pvW <= 0) {
      return;
    }
    const boxH: number = this.slotH > 120 ? this.slotH : 220;
    const sc: number = Math.min(this.pvW / dw, boxH / dh);
    this.fitW = dw * sc;
    this.fitH = dh * sc;
    this.clampPan();
    hilog.info(0x0000, 'shiyi', 'fit pvW=%{public}d slot=%{public}d w=%{public}d h=%{public}d',
      Math.round(this.pvW), Math.round(boxH), Math.round(this.fitW), Math.round(this.fitH));
  }

  vwv(): number {
    return this.pvW > 0 ? this.pvW : 320;
  }

  vhv(): number {
    return this.slotH > 120 ? this.slotH : 220;
  }

  zw(): number {
    return (this.fitW > 0 ? this.fitW : 200) * this.zoom;
  }

  zh(): number {
    return (this.fitH > 0 ? this.fitH : 300) * this.zoom;
  }

  oxIn(): number {
    return (this.vwv() - this.zw()) / 2 + this.tx;
  }

  oyIn(): number {
    return (this.vhv() - this.zh()) / 2 + this.ty;
  }

  measurePv(): void {
    try {
      const r = this.getUIContext().getComponentUtils().getRectangleById('wmPv');
      if (r !== null && r !== undefined) {
        this.pvWinX = this.getUIContext().px2vp(r.windowOffset.x);
        this.pvWinY = this.getUIContext().px2vp(r.windowOffset.y);
        const rc = this.getUIContext().getComponentUtils().getRectangleById('wmC');
        if (rc !== null && rc !== undefined) {
          this.cWinX = this.getUIContext().px2vp(rc.windowOffset.x);
          this.cWinY = this.getUIContext().px2vp(rc.windowOffset.y);
        }
        this.pvDirty = false;
        hilog.info(0x0000, 'shiyi', 'pv off=%{public}d,%{public}d size=%{public}d,%{public}d',
          Math.round(this.pvWinX), Math.round(this.pvWinY),
          Math.round(r.size.width), Math.round(r.size.height));
      }
    } catch (err) {
      hilog.info(0x0000, 'shiyi', 'pv measure fail');
    }
  }

  /** 平移夹紧：放大后内容不许拖出视口 */
  clampPan(): void {
    const mx: number = Math.max(0, (this.zw() - this.vwv()) / 2);
    const my: number = Math.max(0, (this.zh() - this.vhv()) / 2);
    this.tx = Math.max(-mx, Math.min(mx, this.tx));
    this.ty = Math.max(-my, Math.min(my, this.ty));
  }

  resetZoom(): void {
    this.zoom = 1;
    this.tx = 0;
    this.ty = 0;
    this.pvDirty = true;
    setTimeout(() => {
      if (this.pvDirty) {
        this.measurePv();
      }
    }, 80);
  }

  /** 屏幕坐标 → 内容层坐标（考虑缩放与平移） */
  /** 窗口坐标 → 画幅归一化坐标(0..1)：以内容层实测左上角为基准，与绘制天然闭环 */
  toContent(wx: number, wy: number): number[] {
    const z: number = this.zoom > 0 ? this.zoom : 1;
    const fw: number = this.fitW > 0 ? this.fitW : 200;
    const fh: number = this.fitH > 0 ? this.fitH : 300;
    const vw: number = this.vwv();
    const vh: number = this.vhv();
    /* 画面左上（窗口坐标）：视口位置 + (视口 - 缩放后画面)/2 + 平移 */
    const cx: number = this.pvWinX + (vw - fw * z) / 2 + this.tx;
    const cy: number = this.pvWinY + (vh - fh * z) / 2 + this.ty;
    return [(wx - cx) / (fw * z), (wy - cy) / (fh * z)];
  }

  async loadSrc(path: string): Promise<void> {
    const meta = NativeTool.probe(path);
    if (meta === null || !meta.hasVideo) {
      this.toast('这不是可用的视频');
      return;
    }
    this.srcPath = path;
    const nm: string = path.substring(path.lastIndexOf('/') + 1);
    this.srcName = nm;
    this.srcW = meta.width;
    this.srcH = meta.height;
    this.rot = meta.rotation;
    this.durMs = meta.duration;
    this.bitrate = meta.videoBitrate;
    this.fps = meta.frameRate > 1 ? meta.frameRate : 30;
    this.mode = AppStore.settings.wmMode;
    this.strength = AppStore.settings.wmStrength;
    this.boxes = [];
    this.selIdx = -1;
    this.recalcFit();
    this.genPath = '';
    const m0: number = Math.floor(this.totalMs() * 0.3);
    await this.pullFrame(m0);
    this.cover = this.frame;
    this.playMs = m0;
  }

  /** 拖动时间轴时的抽帧节流 */
  seekFrame(ms: number): void {
    this.pendMs = ms;
    if (this.pullTimer >= 0) {
      return;
    }
    this.pullTimer = setTimeout(() => {
      this.pullTimer = -1;
      this.pullFrame(this.pendMs);
    }, 70);
  }

  /** 取指定时刻的帧当预览底图（定位水印用） */
  async pullFrame(ms: number): Promise<void> {
    try {
      if (this.gen === null || this.genPath !== this.srcPath) {
        if (this.gen !== null) {
          await this.gen.release();
        }
        if (this.genFile !== null) {
          fs.closeSync(this.genFile);
        }
        const g: media.AVImageGenerator = await media.createAVImageGenerator();
        const f: fs.File = fs.openSync(this.srcPath, fs.OpenMode.READ_ONLY);
        g.fdSrc = { fd: f.fd } as media.AVFileDescriptor;
        this.gen = g;
        this.genFile = f;
        this.genPath = this.srcPath;
      }
      const dw: number = this.dispW();
      const dh: number = this.dispH();
      let cw: number = 720;
      let ch: number = 404;
      if (dw > 0 && dh > 0) {
        if (dw >= dh) {
          cw = 720;
          ch = Math.max(2, Math.round(720 * dh / dw));
        } else {
          ch = 900;
          cw = Math.max(2, Math.round(900 * dw / dh));
        }
      }
      const t: number = Math.max(0, Math.min(this.totalMs() - 1, Math.round(ms)));
      this.frame = await this.gen.fetchFrameByTime(t * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, { width: cw, height: ch });
      const inf: image.ImageInfo = await this.frame.getImageInfo();
      const by: number = this.frame.getPixelBytesNumber();
      hilog.info(0x0000, 'shiyi', 'wm px fmt=%{public}d bytes=%{public}d %{public}dx%{public}d stride-len',
        inf.pixelFormat, by, inf.size.width, inf.size.height);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'wm frame fail ' + ms);
    }
  }

  async pickVideo(kind: number): Promise<void> {
    this.sheet = 0;
    try {
      let uri: string = '';
      if (kind === 0) {
        const pv: picker.PhotoViewPicker = new picker.PhotoViewPicker();
        const opt: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
        opt.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
        opt.maxSelectNumber = 1;
        const res: picker.PhotoSelectResult = await pv.select(opt);
        if (res.photoUris.length > 0) {
          uri = res.photoUris[0];
        }
      } else {
        const dv: picker.DocumentViewPicker = new picker.DocumentViewPicker();
        const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
        opt.maxSelectNumber = 1;
        opt.fileSuffixFilters = ['视频|.mp4,.mov,.m4v'];
        const uris: string[] = await dv.select(opt);
        if (uris.length > 0) {
          uri = uris[0];
        }
      }
      if (uri.length === 0) {
        return;
      }
      this.busy = true;
      this.msg = '导入中…';
      this.prog = 30;
      const nm: string = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dst: string = AppStore.outputDir() + '/wmi_' + Date.now() + '_' + nm;
      const r: string = await Exporter.importTo(uri, dst);
      this.busy = false;
      this.msg = '';
      this.prog = 0;
      if (r.length === 0) {
        this.toast('导入失败');
        return;
      }
      await this.loadSrc(r);
      this.toast('已载入，拖动画面框出水印区域');
    } catch (e) {
      this.busy = false;
      this.msg = '';
      this.prog = 0;
      this.toast('选择视频失败或已取消');
    }
  }

  addBox(b: WBox): void {
    if (b.w * this.fitW < 20 || b.h * this.fitH < 20) {
      return;
    }
    if (this.boxes.length >= 6) {
      this.toast('最多 6 个遮盖框');
      return;
    }
    hilog.info(0x0000, 'shiyi',
      'wm addbox %{public}d,%{public}d %{public}dx%{public}d z=%{public}s off=%{public}s ox=%{public}s oy=%{public}s',
      Math.round(b.x * this.fitW), Math.round(b.y * this.fitH),
      Math.round(b.w * this.fitW), Math.round(b.h * this.fitH), this.zoom.toFixed(2),
      this.pvWinX.toFixed(1) + ',' + this.pvWinY.toFixed(1),
      this.oxIn().toFixed(1), this.oyIn().toFixed(1));
    /* 新框从"当前停的这一帧"开始生效，默认到片尾 */
    b.t0 = this.playMs;
    b.t1 = -1;
    b.track = false;
    const arr: WBox[] = this.boxes.slice();
    arr.push(b);
    this.boxes = arr;
    this.selIdx = -1;
  }

  /** 命中测试：归一化坐标落在哪个框内（留 6vp 容差） */
  hitBox(nx: number, ny: number): number {
    const tx: number = 6 / (this.fitW > 0 ? this.fitW : 200);
    const ty: number = 6 / (this.fitH > 0 ? this.fitH : 300);
    for (let i = 0; i < this.boxes.length; i++) {
      const b: WBox = this.boxes[i];
      if (nx >= b.x - tx && nx <= b.x + b.w + tx && ny >= b.y - ty && ny <= b.y + b.h + ty) {
        return i;
      }
    }
    return -1;
  }

  removeBox(i: number): void {
    const arr: WBox[] = this.boxes.slice();
    arr.splice(i, 1);
    this.boxes = arr;
    if (arr.length === 0) {
      this.selIdx = -1;
    } else if (this.selIdx >= arr.length) {
      this.selIdx = arr.length - 1;
    } else if (this.selIdx > i) {
      this.selIdx = this.selIdx - 1;
    }
  }

  undoBox(): void {
    if (this.boxes.length === 0) {
      return;
    }
    const arr: WBox[] = this.boxes.slice();
    arr.pop();
    this.boxes = arr;
    this.selIdx = arr.length - 1;
  }

  /** 当前选中的框（越界时返回空白对象，避免构建期取空） */
  selBox(): WBox {
    if (this.selIdx >= 0 && this.selIdx < this.boxes.length) {
      return this.boxes[this.selIdx];
    }
    return new WBox();
  }

  /** 轻点画面：按颜色区域生长自动贴合一个框（比手绘快） */
  async autoFit(vx: number, vy: number): Promise<void> {
    const pm: image.PixelMap | null = this.frame;
    hilog.info(0x0000, 'shiyi', 'wm autofit in x=%{public}d y=%{public}d', Math.round(vx), Math.round(vy));
    if (pm === null || this.fitW <= 0 || this.fitH <= 0) {
      this.toast('等这一帧出来再点');
      return;
    }
    try {
      const inf: image.ImageInfo = await pm.getImageInfo();
      const fw: number = Math.floor(inf.size.width);
      const fh: number = Math.floor(inf.size.height);
      const buf: ArrayBuffer = new ArrayBuffer(pm.getPixelBytesNumber());
      await pm.readPixelsToBuffer(buf);
      const d: Uint8Array = new Uint8Array(buf);
      const r: number[] = this.grow(d, fw, fh,
        Math.round(vx * fw), Math.round(vy * fh));
      if (r.length < 4) {
        this.toast('没认出边界，手绘一个框吧');
        return;
      }
      const pad: number = 4;
      const b: WBox = new WBox();
      b.x = Math.max(0, (r[0] - pad) / fw);
      b.y = Math.max(0, (r[1] - pad) / fh);
      b.w = Math.min(1 - b.x, (r[2] + pad * 2) / fw);
      b.h = Math.min(1 - b.y, (r[3] + pad * 2) / fh);
      if (b.w * fw < 20 || b.h * fh < 20) {
        this.toast('区域太小，手绘一个框吧');
        return;
      }
      hilog.info(0x0000, 'shiyi', 'wm auto frame %{public}d,%{public}d %{public}dx%{public}d',
        r[0], r[1], r[2], r[3]);
      this.addBox(b);
      this.toast('已自动贴合，不对就点框上的 ✕');
    } catch (e) {
      this.toast('自动贴合失败，手绘一个框吧');
    }
  }

  /** 颜色区域生长：返回帧坐标 [x,y,w,h]，失败返回 [] */
  grow(d: Uint8Array, w: number, h: number, sx: number, sy: number): number[] {
    if (w < 8 || h < 8 || d.length < w * h * 4) {
      return [];
    }
    const cx: number = sx < 0 ? 0 : (sx >= w ? w - 1 : sx);
    const cy: number = sy < 0 ? 0 : (sy >= h ? h - 1 : sy);
    const o0: number = (cy * w + cx) * 4;
    const r0: number = d[o0];
    const g0: number = d[o0 + 1];
    const b0: number = d[o0 + 2];
    /* 种子 9×9 的局部离散度 → 自适应阈值，纹理重的地方放宽 */
    let s1: number = 0;
    let s2: number = 0;
    let n: number = 0;
    for (let yy: number = cy - 4; yy <= cy + 4; yy++) {
      if (yy < 0 || yy >= h) {
        continue;
      }
      for (let xx: number = cx - 4; xx <= cx + 4; xx++) {
        if (xx < 0 || xx >= w) {
          continue;
        }
        const o: number = (yy * w + xx) * 4;
        const v: number = d[o] * 0.299 + d[o + 1] * 0.587 + d[o + 2] * 0.114;
        s1 += v;
        s2 += v * v;
        n++;
      }
    }
    const mean: number = n > 0 ? s1 / n : 0;
    const sd: number = n > 0 ? Math.sqrt(Math.max(0, s2 / n - mean * mean)) : 0;
    const thr: number = Math.max(14, Math.min(56, sd * 2.4));
    const total: number = w * h;
    const maxArea: number = Math.floor(total * 0.12);
    const seen: Uint8Array = new Uint8Array(total);
    const stk: Int32Array = new Int32Array(total);
    let top: number = 0;
    const tryAdd = (q: number): void => {
      if (q < 0 || q >= total || seen[q] === 1) {
        return;
      }
      const o: number = q * 4;
      const dr: number = d[o] - r0;
      const dg: number = d[o + 1] - g0;
      const db: number = d[o + 2] - b0;
      if (Math.sqrt(dr * dr + dg * dg + db * db) > thr) {
        return;
      }
      seen[q] = 1;
      stk[top] = q;
      top = top + 1;
    };
    seen[cy * w + cx] = 1;
    stk[top] = cy * w + cx;
    top = top + 1;
    let cnt: number = 0;
    let x0: number = cx;
    let x1: number = cx;
    let y0: number = cy;
    let y1: number = cy;
    while (top > 0 && cnt < maxArea) {
      top = top - 1;
      const p: number = stk[top];
      const px: number = p % w;
      const py: number = (p - px) / w;
      cnt++;
      if (px < x0) { x0 = px; }
      if (px > x1) { x1 = px; }
      if (py < y0) { y0 = py; }
      if (py > y1) { y1 = py; }
      if (px > 0) { tryAdd(p - 1); }
      if (px < w - 1) { tryAdd(p + 1); }
      if (py > 0) { tryAdd(p - w); }
      if (py < h - 1) { tryAdd(p + w); }
    }
    /* 面积过大说明这是一整块背景（比如压在纯色上点了一下），交给手绘 */
    if (cnt < total * 0.004 || cnt >= maxArea) {
      return [];
    }
    /* 收边：抗锯齿/压缩噪声会让框比实际水印宽出一圈，按行列填充率往里裁 */
    const bw: number = x1 - x0 + 1;
    const bh: number = y1 - y0 + 1;
    const colCnt: Int32Array = new Int32Array(bw);
    const rowCnt: Int32Array = new Int32Array(bh);
    for (let yy: number = y0; yy <= y1; yy++) {
      for (let xx: number = x0; xx <= x1; xx++) {
        if (seen[yy * w + xx] === 1) {
          colCnt[xx - x0] = colCnt[xx - x0] + 1;
          rowCnt[yy - y0] = rowCnt[yy - y0] + 1;
        }
      }
    }
    let l: number = 0;
    let r: number = bw - 1;
    let tp: number = 0;
    let bt: number = bh - 1;
    const need: number = Math.max(1, Math.floor(bh / 4));
    const need2: number = Math.max(1, Math.floor(bw / 4));
    while (l < r && colCnt[l] < need) { l++; }
    while (r > l && colCnt[r] < need) { r--; }
    while (tp < bt && rowCnt[tp] < need2) { tp++; }
    while (bt > tp && rowCnt[bt] < need2) { bt--; }
    if (r - l < 4 || bt - tp < 4) {
      return [x0, y0, bw, bh];
    }
    return [x0 + l, y0 + tp, r - l + 1, bt - tp + 1];
  }

  /** 预览坐标(vp) → 显示像素坐标串：x,y,w,h,t0ms,t1ms,track */
  rectsParam(): string {
    const dw: number = this.dispW();
    const dh: number = this.dispH();
    if (this.fitW <= 0 || this.fitH <= 0) {
      return '';
    }
    const parts: string[] = [];
    for (let i = 0; i < this.boxes.length; i++) {
      const b: WBox = this.boxes[i];
      const x: number = Math.round(b.x * dw);
      const y: number = Math.round(b.y * dh);
      const w: number = Math.round(b.w * dw);
      const h: number = Math.round(b.h * dh);
      parts.push(x + ',' + y + ',' + w + ',' + h + ',' + Math.round(b.t0) + ',' +
        (b.t1 < 0 ? -1 : Math.round(b.t1)) + ',' + (b.track ? 1 : 0));
    }
    return parts.join(';');
  }

  /** 00:12.3 形式的时间码 */
  mmss(ms: number): string {
    const s: number = Math.max(0, ms) / 1000;
    const m: number = Math.floor(s / 60);
    const ss: number = Math.floor(s - m * 60);
    const d: number = Math.floor((s - Math.floor(s)) * 10);
    return (m < 10 ? '0' + m : '' + m) + ':' + (ss < 10 ? '0' + ss : '' + ss) + '.' + d;
  }

  rangeText(b: WBox): string {
    return this.mmss(b.t0) + (b.t1 < 0 ? '→尾' : '–' + this.mmss(b.t1));
  }

  /** 改某个框的生效时段 / 跟随开关（换新对象触发刷新） */
  updBox(i: number, t0: number, t1: number, track: boolean): void {
    if (i < 0 || i >= this.boxes.length) {
      return;
    }
    const arr: WBox[] = this.boxes.slice();
    const o: WBox = arr[i];
    const nb: WBox = new WBox();
    nb.x = o.x;
    nb.y = o.y;
    nb.w = o.w;
    nb.h = o.h;
    nb.t0 = Math.max(0, Math.min(this.totalMs() - 10, Math.round(t0)));
    nb.t1 = t1 < 0 ? -1 : Math.min(this.totalMs(), Math.round(t1));
    if (nb.t1 >= 0 && nb.t1 <= nb.t0 + 10) {
      nb.t1 = Math.min(this.totalMs(), nb.t0 + 10);
    }
    nb.track = track;
    arr[i] = nb;
    this.boxes = arr;
  }

  async run(): Promise<void> {
    if (this.busy || this.srcPath.length === 0) {
      return;
    }
    if (this.boxes.length === 0) {
      this.toast('先在画面上框出水印区域');
      return;
    }
    const rects: string = this.rectsParam();
    if (rects.length === 0) {
      this.toast('框选区域无效，请重新框选');
      return;
    }
    const dst: string = AppStore.outputDir() + '/去水印_' + Date.now() + '.mp4';
    this.busy = true;
    this.prog = 0;
    this.msg = '处理中…';
    this.lastErr = '';
    try {
      const r: string = await NativeTool.maskVideo(this.srcPath, dst, rects, this.rot,
        this.mode, this.strength, this.bitrate, this.srcW, this.srcH, (p: number) => {
          this.prog = p;
        });
      this.busy = false;
      this.msg = '';
      this.prog = 100;
      if (r.length > 0) {
        this.lastErr = r;
        this.toast(r === 'cancelled' ? '已取消' : ('处理失败：' + r));
        return;
      }
      this.resultPath = dst;
      this.resultSize = NativeTool.fileSize(dst);
      this.sheet = 2;
    } catch (err) {
      this.busy = false;
      this.msg = '';
      const em: string = err as string;
      this.lastErr = '处理失败：' + em;
      this.toast('处理失败：' + em);
    }
  }

  async saveAs(): Promise<void> {
    if (this.resultPath.length === 0) {
      return;
    }
    try {
      const nm: string = this.resultPath.substring(this.resultPath.lastIndexOf('/') + 1);
      const r: string = await Exporter.saveAs(this.resultPath, nm);
      this.toast(r.length > 0 ? '已另存' : '已取消');
    } catch (e) {
      this.toast('保存失败');
    }
  }

  @Builder
  navBar() {
    Row() {
      Text('‹')
        .fontSize(24)
        .fontColor(Theme.text)
        .width(44)
        .height(44)
        .textAlign(TextAlign.Center)
        .borderRadius(22)
        .onClick(() => {
          if (!this.busy) {
            router.back();
          }
        })
      Text('去水印')
        .fontSize(16.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .layoutWeight(1)
        .textAlign(TextAlign.Center)
        .gesture(LongPressGesture({ duration: 800 })
          .onAction(() => {
            this.debugAdd();
          }))
      if (this.srcPath.length > 0 && !this.busy) {
        Text('换一条')
          .fontSize(12)
          .fontColor(Theme.dim)
          .width(52)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.sheet = 1;
          })
      } else {
        Blank().width(52)
      }
    }
    .width('100%')
    .height(50 + this.statusH)
    .padding({ left: 12, right: 12, top: this.statusH })
  }

  @Builder
  emptyView() {
    Column({ space: 12 }) {
      Column({ space: 10 }) {
        Text('▨')
          .fontSize(22)
          .fontColor(Theme.sub)
          .width(52)
          .height(52)
          .textAlign(TextAlign.Center)
          .borderRadius(26)
          .backgroundColor(Theme.card2)
        Text('添加一段视频')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
          .margin({ top: 4 })
        Text('框出水印位置，用马赛克 / 模糊 / 抹除盖住')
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
        Text('去水印要点').fontSize(11).fontColor(Theme.dim).margin({ bottom: 2 })
        Text('· 点一下水印位置，自动贴合，可加多处')
          .fontSize(11.5).fontColor(Theme.sub).lineHeight(17)
        Text('· 要精确就按住拖一个框，改起止只对这一段生效')
          .fontSize(11.5).fontColor(Theme.sub).lineHeight(17)
        Text('· 马赛克 / 模糊 / 抹除三种遮盖，强度可调')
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

  /** 这一帧上该框是否生效 */
  inRange(b: WBox): boolean {
    return this.playMs >= b.t0 && (b.t1 < 0 || this.playMs <= b.t1);
  }

  @Builder
  boxLayer(b: WBox, i: number, on: boolean) {
    Stack({ alignContent: Alignment.TopEnd }) {
      Row()
        .width(b.w * this.fitW)
        .height(b.h * this.fitH)
        .border({
          width: on ? 1.4 : 1,
          color: on ? Theme.accent : Theme.tint('66'),
          style: BorderStyle.Dashed
        })
        .backgroundColor(on ? Theme.tint('26') : Theme.tint('12'))
      if (on) {
        Text('✕')
          .fontSize(11)
          .fontColor(Theme.text)
          .width(20)
          .height(20)
          .textAlign(TextAlign.Center)
          .borderRadius(10)
          .backgroundColor('#CC000000')
          .margin({ top: -2, right: -2 })
          .scale({ x: 1 / (this.zoom > 0 ? this.zoom : 1), y: 1 / (this.zoom > 0 ? this.zoom : 1) })
          .onClick(() => {
            this.removeBox(i);
          })
      }
    }
    .id('wmB' + i)
    .width(b.w * this.fitW)
    .height(b.h * this.fitH)
    .position({ x: b.x * this.fitW, y: b.y * this.fitH })
  }

  @Builder
  boxStack() {
    Stack() {
        Stack() {
          if ((this.frame !== null || this.cover !== null) && this.fitW > 0 && this.fitH > 0) {
            Image(this.frame !== null ? this.frame : this.cover)
              .objectFit(ImageFit.Fill)
              .width(this.rot90() ? (this.fitH > 0 ? this.fitH : 300) : (this.fitW > 0 ? this.fitW : 200))
              .height(this.rot90() ? (this.fitW > 0 ? this.fitW : 200) : (this.fitH > 0 ? this.fitH : 300))
              .rotate({ angle: this.rot })
          }
          ForEach(this.boxes, (b: WBox, i: number) => {
            this.boxLayer(b, i, this.inRange(b))
          }, (b: WBox, i: number) => 'b' + i + '_' + Math.round(b.x * 1000) + '_' + Math.round(b.y * 1000) + '_' +
            Math.round(b.w * 1000) + '_' + Math.round(b.h * 1000) + '_' + b.t0 + '_' + b.t1 + '_' +
            (b.track ? 1 : 0) + '_' + (this.inRange(b) ? 1 : 0))
          if (this.tmpBox !== null) {
            Row()
              .width(this.tmpBox.w * this.fitW)
              .height(this.tmpBox.h * this.fitH)
              .border({ width: 1.4, color: Theme.text, style: BorderStyle.Dashed })
              .backgroundColor('#33FFFFFF')
              .position({ x: this.tmpBox.x * this.fitW, y: this.tmpBox.y * this.fitH })
          }
        }
        .width(this.fitW > 0 ? this.fitW : 200)
        .height(this.fitH > 0 ? this.fitH : 300)
        .scale({ x: this.zoom, y: this.zoom })
        .id('wmC')
        .position({ x: (this.vwv() - (this.fitW > 0 ? this.fitW : 200)) / 2 + this.tx,
          y: (this.vhv() - (this.fitH > 0 ? this.fitH : 300)) / 2 + this.ty })

      if (this.zoom > 1.05) {
        Text(this.zoom.toFixed(1) + '× · 双击复位')
          .fontSize(11)
          .fontColor(Theme.text)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .backgroundColor('#CC000000')
          .position({ x: Math.max(8, this.pvW - 104), y: 8 })
          .onClick(() => {
            this.resetZoom();
          })
      }
    }
    .id('wmPv')
    .width(this.pvW > 0 ? this.pvW : 320)
    .height(this.slotH > 120 ? this.slotH : 220)
    .clip(true)
    .backgroundColor(Theme.sunken)
    .gesture(
      GestureGroup(GestureMode.Parallel,
        PinchGesture({ fingers: 2 })
          .onActionStart((e: GestureEvent) => {
            this.pinching = true;
            this.drawing = false;
            this.tmpBox = null;
            this.z0 = this.zoom;
            this.tx0 = this.tx;
            this.ty0 = this.ty;
            this.pcx = e.pinchCenterX;
            this.pcy = e.pinchCenterY;
          })
          .onActionUpdate((e: GestureEvent) => {
            const sc: number = e.scale > 0 ? e.scale : 1;
            let z: number = this.z0 * sc;
            z = Math.max(1, Math.min(3, z));
            if (Math.abs(z - this.zoom) > 0.008) {
              this.zoom = z;
            }
          })
          .onActionEnd(() => {
            this.pinching = false;
            if (this.zoom < 1.05) {
              this.resetZoom();
            } else {
              this.clampPan();
              this.pvDirty = true;
              setTimeout(() => {
                if (this.pvDirty) {
                  this.measurePv();
                }
              }, 80);
            }
          })
      )
    )
    .onTouch((e: TouchEvent) => {
      if (this.busy || this.pinching) {
        return;
      }
      const t = e.touches.length > 0 ? e.touches[0] : (e.changedTouches.length > 0 ? e.changedTouches[0] : undefined);
      if (t === undefined || t === null) {
        return;
      }
      if (e.touches.length > 1) {
        this.drawing = false;
        this.tmpBox = null;
        return;
      }
      if (t.type === TouchType.Down && this.pvDirty) {
        this.measurePv();
      }
      const pt: number[] = this.toContent(t.windowX, t.windowY);
      const x: number = Math.max(0, Math.min(1, pt[0]));
      const y: number = Math.max(0, Math.min(1, pt[1]));
      if (e.type !== TouchType.Move) {
        hilog.info(0x0000, 'shiyi', 'wm touch type=%{public}d x=%{public}d y=%{public}d fw=%{public}d fh=%{public}d',
          e.type, Math.round(x * this.fitW), Math.round(y * this.fitH),
          Math.round(this.fitW), Math.round(this.fitH));
      }
      if (e.type === TouchType.Down) {
        /* 按在已有框里 = 选中该框（改起止/跟随），不进入拖框 */
        const hit: number = this.hitBox(x, y);
        if (hit >= 0) {
          this.selIdx = hit;
          this.drawing = false;
          this.hitOnDown = true;
          this.px0 = x;
          this.py0 = y;
          this.downWX = t.windowX;
          this.downWY = t.windowY;
          return;
        }
        this.hitOnDown = false;
        this.px0 = x;
        this.py0 = y;
        this.downWX = t.windowX;
        this.downWY = t.windowY;
        if (this.zoom > 1.02) {
          /* 放大态：单指拖空处 = 平移画面（像剪映），不画框 */
          this.panning = true;
          this.panTx0 = this.tx;
          this.panTy0 = this.ty;
          this.drawing = false;
        } else {
          this.panning = false;
          this.drawing = true;
        }
      } else if (e.type === TouchType.Move && this.panning) {
        const dx: number = t.windowX - this.downWX;
        const dy: number = t.windowY - this.downWY;
        this.tx = this.panTx0 + dx;
        this.ty = this.panTy0 + dy;
        this.clampPan();
      } else if (e.type === TouchType.Move && this.drawing) {
        if (Math.abs(x - this.px0) * this.fitW > 9 || Math.abs(y - this.py0) * this.fitH > 9) {
          const b: WBox = new WBox();
          b.x = Math.min(this.px0, x);
          b.y = Math.min(this.py0, y);
          b.w = Math.abs(x - this.px0);
          b.h = Math.abs(y - this.py0);
          this.tmpBox = b;
        }
      } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
        const moved: boolean = Math.abs(t.windowX - this.downWX) > 6 || Math.abs(t.windowY - this.downWY) > 6;
        const tb: WBox | null = this.tmpBox;
        const wasDraw: boolean = this.drawing;
        this.tmpBox = null;
        this.drawing = false;
        this.panning = false;
        if (moved) {
          if (tb !== null && wasDraw) {
            this.addBox(tb);
          }
        } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
          const now: number = Date.now();
          if (now - this.tapMs < 560 &&
            Math.abs(t.windowX - this.tapWX) < 8 && Math.abs(t.windowY - this.tapWY) < 8) {
            /* 双击：复位到 1× */
            this.tapMs = 0;
            this.tapWX = 0;
            this.tapWY = 0;
            if (this.zoom > 1.02) {
              this.resetZoom();
              this.toast('已回到 1×');
            }
          } else {
            /* 单击：延迟 300ms，等第二击判定后再自动贴合 */
            this.tapMs = now;
            this.tapWX = t.windowX;
            this.tapWY = t.windowY;
            const ax: number = this.px0;
            const ay: number = this.py0;
            const stamp: number = now;
            const zAtUp: number = this.zoom;
            /* 只在 1× 整幅适配时自动贴合；放大态是"细看"，轻点不该改框 */
            if (e.type === TouchType.Up && !this.hitOnDown && zAtUp <= 1.05) {
              setTimeout(() => {
                if (this.tapMs === stamp) {
                  this.autoFit(ax, ay);
                }
              }, 620);
            }
          }
        }
      }
    })
  }

  /** 复制当前框的矩形，在当前位置追加一段（多时间段不用重画） */
  dupBox(): void {
    const b: WBox = this.selBox();
    const nb: WBox = new WBox();
    nb.x = b.x;
    nb.y = b.y;
    nb.w = b.w;
    nb.h = b.h;
    this.addBox(nb);
    this.toast('已加一段：' + this.mmss(this.playMs) + ' → 片尾');
  }

  /** 单帧步进（长按连发） */
  stepFrame(dir: number): void {
    const st: number = Math.max(8, Math.round(1000 / (this.fps > 1 ? this.fps : 30)));
    const v: number = Math.max(0, Math.min(this.totalMs() - 1, this.playMs + dir * st));
    this.playMs = v;
    this.seekFrame(v);
  }

  @Builder
  timeBar() {
    Row({ space: 2 }) {
      Text('‹')
        .fontSize(18)
        .fontColor(Theme.sub)
        .width(24)
        .height(30)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.stepFrame(-1);
        })
        .gesture(LongPressGesture({ repeat: true, duration: 260 })
          .onAction(() => {
            this.stepFrame(-1);
          }))
      Text(this.mmss(this.playMs))
        .fontSize(11)
        .fontColor(Theme.sub)
        .width(40)
      Slider({ value: this.playMs, min: 0, max: this.totalMs(), step: 1, style: SliderStyle.OutSet })
        .trackColor(Theme.line)
        .selectedColor(Theme.accent)
        .blockColor(Theme.text)
        .layoutWeight(1)
        .onChange((v: number) => {
          this.playMs = Math.round(v);
          this.seekFrame(this.playMs);
        })
      Text(this.mmss(this.totalMs()))
        .fontSize(11)
        .fontColor(Theme.dim)
        .width(40)
        .textAlign(TextAlign.End)
      Text('›')
        .fontSize(18)
        .fontColor(Theme.sub)
        .width(24)
        .height(30)
        .textAlign(TextAlign.Center)
        .onClick(() => {
          this.stepFrame(1);
        })
        .gesture(LongPressGesture({ repeat: true, duration: 260 })
          .onAction(() => {
            this.stepFrame(1);
          }))
    }
    .width('100%')
    .padding({ left: 8, right: 8 })
  }

  @Builder
  boxChips() {
    Scroll() {
      Row({ space: 8 }) {
        ForEach(this.boxes, (b: WBox, i: number) => {
          Row({ space: 6 }) {
            Text('' + (i + 1))
              .fontSize(11)
              .fontColor(Theme.accent)
              .width(11)
            Text(this.rangeText(b))
              .fontSize(11)
              .fontColor(this.selIdx === i ? Theme.text : Theme.sub)
            if (b.track) {
              Text('跟')
                .fontSize(9)
                .fontColor(Theme.accent)
            }
          }
          .height(28)
          .padding({ left: 9, right: 10 })
          .borderRadius(14)
          .backgroundColor(this.selIdx === i ? Theme.tint('26') : Theme.card2)
          .border({ width: 1, color: this.selIdx === i ? Theme.accent : '#00000000' })
          .onClick(() => {
            const n: number = (this.selIdx === i) ? -1 : i;
            this.selIdx = n;
            this.tOpen = false;
            if (n >= 0) {
              this.playMs = Math.max(0, Math.min(this.totalMs() - 1, this.boxes[n].t0));
              this.seekFrame(this.playMs);
            }
          })
        }, (b: WBox, i: number) => 'c' + i + '_' + b.t0 + '_' + b.t1 + '_' +
          (b.track ? 1 : 0) + '_' + this.selIdx)
      }
      .padding({ left: 16, right: 16 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .height(32)
  }

  @Builder
  qChip(label: string, kind: number) {
    Text(label)
      .fontSize(11)
      .fontColor(Theme.sub)
      .height(26)
      .padding({ left: 10, right: 10 })
      .borderRadius(13)
      .backgroundColor(Theme.card2)
      .onClick(() => {
        const b: WBox = this.selBox();
        if (kind === 0) {
          this.updBox(this.selIdx, 0, -1, b.track);
        } else if (kind === 1) {
          this.updBox(this.selIdx, this.playMs, -1, b.track);
        } else {
          this.updBox(this.selIdx, b.t0 < this.playMs ? b.t0 : 0, this.playMs, b.track);
        }
      })
  }

  @Builder
  selPanel() {
    Column({ space: 2 }) {
      Row({ space: 6 }) {
        this.qChip('整条', 0)
        this.qChip('此刻起', 1)
        this.qChip('此刻止', 2)
        Blank()
        Text('+ 加一段')
          .fontSize(11)
          .fontColor(Theme.accent)
          .height(26)
          .padding({ left: 10, right: 10 })
          .borderRadius(13)
          .backgroundColor(Theme.tint('26'))
          .onClick(() => {
            this.dupBox();
          })
      }
      .width('100%')

      Row({ space: 8 }) {
        Text(this.selBox().t0 <= 0 && this.selBox().t1 < 0
          ? '整条生效'
          : (this.mmss(this.selBox().t0) + ' → ' + (this.selBox().t1 < 0 ? '尾' : this.mmss(this.selBox().t1))))
          .fontSize(11)
          .fontColor(Theme.sub)
        Text(this.tOpen ? '收起' : '改起止')
          .fontSize(11)
          .fontColor(Theme.accent)
          .height(24)
          .padding({ left: 10, right: 10 })
          .borderRadius(12)
          .backgroundColor(Theme.tint('26'))
          .onClick(() => {
            this.tOpen = !this.tOpen;
          })
        Blank()
        Text('水印跑位时自动跟住')
          .fontSize(9)
          .fontColor(Theme.dim2)
        Toggle({ type: ToggleType.Switch, isOn: this.selBox().track })
          .selectedColor(Theme.accent)
          .width(38)
          .height(19)
          .onChange((on: boolean) => {
            const b: WBox = this.selBox();
            this.updBox(this.selIdx, b.t0, b.t1, on);
          })
      }
      .width('100%')

      if (this.tOpen) {
        Row({ space: 8 }) {
          Text('起')
            .fontSize(11)
          .fontColor(Theme.dim)
          .width(16)
        Slider({
          value: this.selBox().t0,
          min: 0,
          max: this.totalMs() - 10,
          step: 10,
          style: SliderStyle.OutSet
        })
          .trackColor(Theme.line)
          .selectedColor(Theme.accent)
          .blockColor(Theme.text)
          .layoutWeight(1)
          .onChange((v: number) => {
            const b: WBox = this.selBox();
            this.updBox(this.selIdx, v, b.t1, b.track);
            this.playMs = Math.round(v);
            this.seekFrame(this.playMs);
          })
        Text(this.mmss(this.selBox().t0))
          .fontSize(11)
          .fontColor(Theme.sub)
          .width(42)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('止')
          .fontSize(11)
          .fontColor(Theme.dim)
          .width(16)
        Slider({
          value: this.selBox().t1 < 0 ? this.totalMs() : this.selBox().t1,
          min: 10,
          max: this.totalMs(),
          step: 10,
          style: SliderStyle.OutSet
        })
          .trackColor(Theme.line)
          .selectedColor(Theme.accent)
          .blockColor(Theme.text)
          .layoutWeight(1)
          .onChange((v: number) => {
            const b: WBox = this.selBox();
            const nv: number = Math.round(v);
            /* 拉到最右就是"到片尾" */
            this.updBox(this.selIdx, b.t0, nv >= this.totalMs() ? -1 : nv, b.track);
            this.playMs = nv >= this.totalMs() ? this.totalMs() - 1 : nv;
            this.seekFrame(this.playMs);
          })
        Text(this.selBox().t1 < 0 ? '片尾' : this.mmss(this.selBox().t1))
          .fontSize(11)
          .fontColor(Theme.sub)
          .width(42)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      }

    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 4, bottom: 4 })
  }

  @Builder
  modeChip(label: string, v: number) {
    Text(label)
      .fontSize(12)
      .fontColor(this.mode === v ? Theme.accent : Theme.sub)
      .fontWeight(this.mode === v ? FontWeight.Medium : FontWeight.Normal)
      .height(32)
      .width(56)
      .textAlign(TextAlign.Center)
      .borderRadius(10)
      .backgroundColor(this.mode === v ? Theme.bg2 : Theme.card)
      .border({ width: 1, color: this.mode === v ? Theme.accent : Theme.card2 })
      .onClick(() => {
        this.mode = v;
        /* 每种遮盖的力度量纲不同，切换时给一个合适的默认值 */
        this.strength = v === 0 ? 24 : (v === 1 ? 24 : 8);
        AppStore.settings.wmMode = this.mode;
        AppStore.settings.wmStrength = this.strength;
        AppStore.save();
      })
  }

  strengthMin(): number {
    return this.mode === 2 ? 4 : 6;
  }

  strengthMax(): number {
    return this.mode === 0 ? 64 : (this.mode === 1 ? 60 : 16);
  }

  strengthText(): string {
    if (this.mode === 0) {
      return this.strength + 'px';
    }
    return this.mode === 1 ? ('r' + this.strength) : ('柔' + this.strength);
  }

  modeText(): string {
    return this.mode === 0 ? '马赛克' : (this.mode === 1 ? '模糊' : '抹除');
  }

  @Builder
  bottomBar() {
    Column({ space: 8 }) {
      /* 遮盖方式与强度并成一行，把省下的高度让给预览 */
      Row({ space: 8 }) {
        Row({ space: 4 }) {
          this.modeChip('马赛克', 0)
          this.modeChip('模糊', 1)
          this.modeChip('抹除', 2)
        }
        Slider({
          value: this.strength,
          min: this.strengthMin(),
          max: this.strengthMax(),
          step: 2,
          style: SliderStyle.OutSet
        })
          .trackColor(Theme.line)
          .selectedColor(Theme.accent)
          .blockColor(Theme.text)
          .layoutWeight(1)
          .onChange((v: number, m: SliderChangeMode) => {
            this.strength = Math.round(v);
            if (m === SliderChangeMode.End) {
              AppStore.settings.wmStrength = this.strength;
              AppStore.save();
            }
          })
        Text(this.strengthText())
          .fontSize(11)
          .fontColor(Theme.sub)
          .width(34)
          .textAlign(TextAlign.End)
      }
      .width('100%')

      Row() {
        Text(this.boxes.length > 0 ? ('已框 ' + this.boxes.length + ' 处') : '点一下水印即可自动贴合')
          .fontSize(11)
          .fontColor(Theme.dim2)
          .layoutWeight(1)
        if (this.boxes.length > 0 && !this.busy) {
          Text('撤销')
            .fontSize(11)
            .fontColor(Theme.sub)
            .padding({ left: 8, right: 8 })
            .onClick(() => {
              this.undoBox();
            })
          Text('清空')
            .fontSize(11)
            .fontColor(Theme.sub)
            .padding({ left: 8, right: 8 })
            .onClick(() => {
              this.boxes = [];
            })
        }
      }
      .width('100%')

      if (this.busy) {
        Column({ space: 6 }) {
          Row({ space: 8 }) {
            Text(this.msg.length > 0 ? this.msg : '处理中…').fontSize(12).fontColor(Theme.text)
            Blank()
            Text(this.prog + '%').fontSize(12).fontColor(Theme.accent)
          }
          .width('100%')
          Progress({ value: this.prog, total: 100, type: ProgressType.Linear })
            .color(Theme.accent)
            .backgroundColor(Theme.line)
            .width('100%')
            .height(3)
        }
        .width('100%')
      } else {
        Text('开始去水印')
          .fontSize(14.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.boxes.length > 0 ? Theme.onAccent : Theme.dim2)
          .width('100%')
          .height(48)
          .textAlign(TextAlign.Center)
          .borderRadius(12)
          .backgroundColor(this.boxes.length > 0 ? Theme.solid : Theme.card)
          .border({
            width: 1,
            color: this.boxes.length > 0 ? Theme.accent : Theme.line
          })
          .onClick(() => {
            this.run();
          })
        Text('整条重新编码，耗时随片长增加')
          .fontSize(11)
          .fontColor(Theme.dim2)
          .width('100%')
          .textAlign(TextAlign.Center)
      }
    }
    .width('100%')
    .padding({ left: 24, right: 24, top: 12, bottom: 18 })
    .backgroundColor(Theme.sunken)
    .borderRadius({ topLeft: 18, topRight: 18 })
  }

  @Builder
  sheetMask() {
    Row()
      .width('100%')
      .height('100%')
      .backgroundColor('#000000AA')
      .onClick(() => {
        this.sheet = 0;
      })
  }

  @Builder
  pickSheet() {
    Column({ space: 10 }) {
      Text('添加视频')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.text)
        .margin({ top: 22, bottom: 6 })
      Row({ space: 12 }) {
        Column({ space: 6 }) {
          Text('图库').fontSize(14).fontColor(Theme.text)
          Text('从手机相册选一段').fontSize(11).fontColor(Theme.dim)
        }
        .layoutWeight(1)
        .height(64)
        .justifyContent(FlexAlign.Center)
        .borderRadius(14)
        .backgroundColor(Theme.card)
        .border({ width: 1, color: Theme.card2 })
        .onClick(() => {
          this.pickVideo(0);
        })
        Column({ space: 6 }) {
          Text('文件').fontSize(14).fontColor(Theme.text)
          Text('从文件管理里选').fontSize(11).fontColor(Theme.dim)
        }
        .layoutWeight(1)
        .height(64)
        .justifyContent(FlexAlign.Center)
        .borderRadius(14)
        .backgroundColor(Theme.card)
        .border({ width: 1, color: Theme.card2 })
        .onClick(() => {
          this.pickVideo(1);
        })
      }
      .width('100%')
      .padding({ left: 20, right: 20 })
      Blank().height(24)
    }
    .width('100%')
    .padding({ bottom: 10 })
    .backgroundColor(Theme.bg)
    .borderRadius({ topLeft: 18, topRight: 18 })
    .position({ x: 0, y: '58%' })
  }

  @Builder
  infoChip(label: string, hi: boolean) {
    Text(label)
      .fontSize(11)
      .fontColor(hi ? Theme.accent : Theme.sub)
      .padding({ left: 10, right: 10, top: 5, bottom: 5 })
      .borderRadius(12)
      .backgroundColor(hi ? Theme.tint('26') : Theme.card2)
  }

  /** 完成页预览卡宽度（vp）：按比例算出能放进可用区域的尺寸 */
  previewBoxW(): number {
    const vpW: number = px2vp(display.getDefaultDisplaySync().width) - 40;
    const vpH: number = px2vp(display.getDefaultDisplaySync().height);
    const ar: number = this.previewAr();
    const maxH: number = vpH * 0.5;
    return Math.min(vpW, maxH * ar);
  }

  /** 完成页预览卡高度（vp） */
  previewBoxH(): number {
    return this.previewBoxW() / this.previewAr();
  }

  /** 完成页预览卡比例：成片显示比例的宽高比，异常时退回 16:9 */
  previewAr(): number {
    const w: number = this.dispW();
    const h: number = this.dispH();
    if (w <= 0 || h <= 0) {
      return 16 / 9;
    }
    return w / h;
  }

  @Builder
  doneSheet() {
    Column() {
      /* 顶栏 */
      Row() {
        Text('‹')
          .fontSize(22)
          .fontColor(Theme.text)
          .width(44)
          .onClick(() => {
            this.cmp = false;
            this.sheet = 0;
          })
        Blank()
        Text('去水印完成')
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
        Blank()
        Text('按住对比')
          .fontSize(11)
          .fontColor(this.cmp ? Theme.accent : Theme.dim2)
          .width(44)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .height(50 + this.statusH)
      .padding({ left: 8, right: 20, top: this.statusH })

      /* 整组内容垂直居中：预览卡 + 成片信息 + 操作 */
      Column({ space: 12 }) {
        Stack({ alignContent: Alignment.Center }) {
          Video({ src: 'file://' + this.resultPath })
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .autoPlay(true)
            .loop(true)
            .controls(true)
          if (this.cmp && this.cover !== null) {
            Image(this.cover)
              .width('100%')
              .height('100%')
              .objectFit(ImageFit.Contain)
              .backgroundColor('#000000')
          }
        }
        .width(this.previewBoxW())
        .height(this.previewBoxH())
        .backgroundColor(Theme.bg2)
        .borderRadius(14)
        .border({ width: 1, color: Theme.card2 })
        .clip(true)
        .onTouch((e: TouchEvent) => {
          if (e.type === TouchType.Down) {
            this.cmp = true;
          } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
            this.cmp = false;
          }
        })

        Text('按住画面看原片')
          .fontSize(11)
          .fontColor(Theme.dim2)

        /* 成片信息卡 */
        Column({ space: 10 }) {
          Row({ space: 8 }) {
            this.infoChip('已覆盖 ' + this.boxes.length + ' 处', true)
            this.infoChip(this.modeText() + ' ' + this.strength, false)
            this.infoChip(Fmt.size(this.resultSize), false)
            Blank()
          }
          .width('100%')

          Text(this.srcName + ' · ' + Fmt.secs(this.durMs / 1000000) + ' · ' +
            this.dispW() + '×' + this.dispH())
            .fontSize(11)
            .fontColor(Theme.dim2)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(Theme.card)
        .borderRadius(14)

        Row({ space: 12 }) {
          Text('另存到文件')
            .fontSize(14)
            .fontColor(Theme.sub)
            .layoutWeight(1)
            .height(48)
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
            .height(48)
            .textAlign(TextAlign.Center)
            .borderRadius(12)
            .backgroundColor(Theme.bg2)
            .border({ width: 1, color: Theme.accent })
            .onClick(() => {
              this.cmp = false;
              this.sheet = 0;
            })
        }
        .width('100%')
        .margin({ top: 4 })
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
      .padding({ left: 16, right: 16, bottom: 20 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.sunken)
  }


  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.navBar()
        if (this.srcPath.length === 0) {
          this.emptyView()
          Blank()
          Column() {
            Text('选择视频')
              .fontSize(14.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.onAccent)
              .width('100%')
              .height(48)
              .textAlign(TextAlign.Center)
              .borderRadius(12)
              .backgroundColor(Theme.solid)
              .border({ width: 1, color: Theme.accent })
              .onClick(() => {
                this.sheet = 1;
              })
          }
          .width('100%')
          .padding({ left: 20, right: 20, bottom: 16 })
        } else {
          Column({ space: 6 }) {
            Row() {
              Text(this.srcName)
                .fontSize(12)
                .fontColor(Theme.sub)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
              Text(Fmt.secs(Math.floor(this.durMs / 1000000)) + ' · ' +
                (this.rot90() ? (this.srcH + '×' + this.srcW) : (this.srcW + '×' + this.srcH)))
                .fontSize(11)
                .fontColor(Theme.dim)
            }
            .width('100%')
            .padding({ left: 20, right: 20 })

            Column() {
              this.boxStack()
            }
            .width('100%')
            .layoutWeight(1)
            .justifyContent(FlexAlign.Center)
            .onAreaChange((_o: Area, n: Area) => {
              const h: number = Number(n.height);
              const w: number = Number(n.width);
              let dirty: boolean = false;
              if (h > 90 && Math.abs(h - this.slotH) > 3) {
                this.slotH = h;
                dirty = true;
              }
              if (w > 120 && Math.abs(w - this.pvW) > 1) {
                this.pvW = w;
                dirty = true;
              }
              if (dirty) {
                this.recalcFit();
              }
              setTimeout(() => {
                this.measurePv();
              }, 60);
            })

            this.timeBar()

            if (this.selIdx >= 0 && this.selIdx < this.boxes.length) {
              this.boxChips()
            }

            if (this.selIdx >= 0 && this.selIdx < this.boxes.length) {
              this.selPanel()
            } else {
              Text(this.boxes.length === 0
                ? '点一下水印自动贴合；要精确就按住拖一个框'
                : ('新框从 ' + this.mmss(this.playMs) + ' 生效到片尾，点框可改起止、加一段'))
                .fontSize(11)
                .fontColor(Theme.dim2)
                .width('100%')
                .textAlign(TextAlign.Center)
            }

            if (this.lastErr.length > 0) {
              Text(this.lastErr).fontSize(11).fontColor(Theme.red).width('100%')
                .textAlign(TextAlign.Center)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .margin({ top: 4 })
          this.bottomBar()
        }
      }
      .width('100%')
      .height('100%')
      .padding({ bottom: this.navH })
      .backgroundColor(Theme.bg)

      if (this.sheet > 0) {
        this.sheetMask()
      }
      if (this.sheet === 1) {
        this.pickSheet()
      }
      if (this.sheet === 2) {
        this.doneSheet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
