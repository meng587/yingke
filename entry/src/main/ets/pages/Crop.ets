import { router, promptAction, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { AppStore } from '../store/AppStore';
import { Cover } from '../service/Cover';
import { Exporter } from '../service/Exporter';
import { NativeTool, OutFormat } from '../service/NativeTool';
import { MediaMeta } from '../model/Types';
import { Theme } from '../common/Theme';
import { NavChevron } from '../common/NavChevron';

/**
 * 裁剪画幅（独立页）
 * 与编辑页导出面板不同：这里只有"选画幅 → 看裁切范围 → 导出"一条线，
 * 预览上直接画出保留区与压暗的裁掉区域，所见即所得。
 */
@Entry
@Component
struct CropPage {
  @State srcPath: string = '';
  @State srcName: string = '';
  @State durMs: number = 0;
  @State hasAudio: boolean = false;
  @State pvPath: string = '';
  @State pngW: number = 0;
  @State pngH: number = 0;
  /** 目标画幅（显示方向）：0 表示跟随源 */
  @State ar: number = 0.5625;
  @State busy: boolean = false;
  @State prog: number = 0;
  @State msg: string = '';
  @State outPath: string = '';
  @State statusH: number = 0;
  @State navH: number = 0;
  /** 预览容器高度（vp），按源比例算，限制在 200 ~ 屏高 44% */
  @State pvH: number = 260;
  @State scrH: number = 800;
  @State pageW: number = 336;

  /* 预览容器尺寸与几何（vp），由 onAreaChange 驱动 */
  @State boxW: number = 0;
  @State boxH: number = 0;
  @State dX: number = 0;
  @State dY: number = 0;
  @State dW: number = 0;
  @State dH: number = 0;
  @State offX: number = 0.5;
  @State offY: number = 0.5;
  @State dragOX: number = 0.5;
  @State dragOY: number = 0.5;
  @State dragging: boolean = false;
  @State kX: number = 0;
  @State kY: number = 0;
  @State kW: number = 0;
  @State kH: number = 0;

  private ratios: number[] = [0, 0.5625, 1, 1.7778];
  private ratioNames: string[] = ['原画', '9:16', '1:1', '16:9'];
  private previewPng: string = '';

  async aboutToAppear(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const w: window.Window = await window.getLastWindow(ctx);
      await w.setWindowLayoutFullScreen(true);
      const area: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const na: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(area.topRect.height)));
      this.navH = Math.max(0, Math.round(this.getUIContext().px2vp(na.bottomRect.height)));
      try {
        const prop = w.getWindowProperties();
        this.scrH = Math.round(this.getUIContext().px2vp(prop.windowRect.height));
        this.pageW = Math.round(this.getUIContext().px2vp(prop.windowRect.width)) - 24;
      } catch (e) {
        // ignore
      }
      await w.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: Theme.text
      });
    } catch (e) {
      this.statusH = 0;
      this.navH = 0;
    }
    this.useLatest();
  }

  aboutToDisappear(): void {
    this.dropPreview();
  }

  private dropPreview(): void {
    if (this.previewPng.length > 0) {
      try {
        fs.unlinkSync(this.previewPng);
      } catch (e) {
        // ignore
      }
      this.previewPng = '';
      this.pvPath = '';
    }
  }

  /** 默认带出最近一个成品，省一步选文件 */
  useLatest(): void {
    try {
      const dir: string = AppStore.outputDir();
      if (!fs.accessSync(dir)) {
        return;
      }
      const names: string[] = fs.listFileSync(dir);
      let best: string = '';
      let bestT: number = 0;
      for (const n of names) {
        const low: string = n.toLowerCase();
        if (!low.endsWith('.mp4') && !low.endsWith('.mov') && !low.endsWith('.mkv')) {
          continue;
        }
        const full: string = dir + '/' + n;
        let t: number = 0;
        try {
          t = fs.statSync(full).mtime;
        } catch (e) {
          t = 0;
        }
        if (t >= bestT) {
          bestT = t;
          best = full;
        }
      }
      if (best.length === 0) {
        return;
      }
      this.loadSrc(best, best.substring(best.lastIndexOf('/') + 1));
    } catch (e) {
      // ignore
    }
  }

  /** 去掉导入时的临时前缀，只留下原文件名 */
  private stripName(n: string): string {
    const pre: string = 'crop_src_';
    if (n.startsWith(pre)) {
      const i: number = n.indexOf('_', pre.length);
      if (i > 0) {
        return n.substring(i + 1);
      }
    }
    return n;
  }

  async loadSrc(path: string, name: string): Promise<void> {
    this.srcPath = path;
    this.srcName = this.stripName(name);
    this.outPath = '';
    const m: MediaMeta | null = NativeTool.probe(path);
    this.durMs = m !== null ? Math.round(m.duration / 1000) : 0;
    this.hasAudio = m !== null ? m.hasAudio : false;
    this.msg = '正在读取首帧…';
    this.dropPreview();
    const png: string = AppStore.outputDir() + '/crop_pv_' + Date.now() + '.png';
    try {
      const r: string = await Cover.grab(path, 0, png);
      if (r.length > 0) {
        this.msg = '';
        return;
      }
      let iw: number = 0;
      let ih: number = 0;
      try {
        const isrc: image.ImageSource = image.createImageSource(png);
        const info: image.ImageInfo = await isrc.getImageInfo();
        iw = info.size.width;
        ih = info.size.height;
        try {
          isrc.release();
        } catch (e) {
          // ignore
        }
      } catch (e) {
        iw = 0;
        ih = 0;
      }
      if (iw <= 0 || ih <= 0) {
        iw = m !== null ? m.width : 0;
        ih = m !== null ? m.height : 0;
      }
      this.previewPng = png;
      this.pngW = iw;
      this.pngH = ih;
      this.pvPath = 'file://' + png;
      this.msg = '';
      this.pvH = this.calcPvH();
      this.relayout();
    } catch (e) {
      const er = e as Error;
      this.msg = er.message !== undefined ? er.message : '读取首帧失败';
    }
  }

  /** 选源：kind 0=图库 1=文件夹 */
  async pickVideo(kind: number): Promise<void> {
    try {
      let uri: string = '';
      if (kind === 0) {
        const pv: picker.PhotoViewPicker = new picker.PhotoViewPicker();
        const po: picker.PhotoSelectOptions = new picker.PhotoSelectOptions();
        po.MIMEType = picker.PhotoViewMIMETypes.VIDEO_TYPE;
        po.maxSelectNumber = 1;
        const res: picker.PhotoSelectResult = await pv.select(po);
        if (res.photoUris.length === 0) {
          return;
        }
        uri = res.photoUris[0];
      } else {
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
          return;
        }
        uri = uris[0];
      }
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e) {
        // ignore
      }
      const name: string = decodeURIComponent(uri.substring(uri.lastIndexOf('/') + 1));
      const dst: string = dir + '/crop_src_' + Date.now() + '_' + name;
      try {
        await Exporter.importTo(uri, dst);
      } catch (e2) {
        const er2 = e2 as Error;
        this.msg = '读取视频失败：' + (er2.message !== undefined ? er2.message : '无法访问该视频');
        return;
      }
      await this.loadSrc(dst, name);
    } catch (e) {
      const er = e as Error;
      this.msg = er.message !== undefined ? er.message : '选择视频失败';
    }
  }

  effAr(): number {
    if (this.ar > 0) {
      return this.ar;
    }
    return this.srcAr();
  }

  /** 源视频显示比例 */
  srcAr(): number {
    if (this.pngW > 0 && this.pngH > 0) {
      return this.pngW / this.pngH;
    }
    return 1;
  }

  /** 预览高度：按源比例，保底 200、封顶屏高 44% */
  calcPvH(): number {
    const iar: number = this.srcAr();
    let h: number = this.pageW / iar;
    if (h < 180) {
      h = 180;
    }
    if (h > this.scrH * 0.34) {
      h = this.scrH * 0.34;
    }
    return Math.round(h);
  }

  /** 预览几何：图片 contain 区域 + 保留框 */
  relayout(): void {
    const cw: number = this.boxW;
    const ch: number = this.boxH;
    if (cw <= 0 || ch <= 0) {
      return;
    }
    let iar: number = 1;
    if (this.pngW > 0 && this.pngH > 0) {
      iar = this.pngW / this.pngH;
    }
    let dw: number = cw;
    let dh: number = ch;
    if (cw / ch > iar) {
      dw = ch * iar;
    } else {
      dh = cw / iar;
    }
    const dx: number = (cw - dw) / 2;
    const dy: number = (ch - dh) / 2;
    const tar: number = this.effAr();
    let kw: number = dw;
    let kh: number = dh;
    if (dw / dh > tar) {
      kw = dh * tar;
    } else {
      kh = dw / tar;
    }
    const mx: number = Math.max(0, dw - kw);
    const my: number = Math.max(0, dh - kh);
    const kx: number = dx + mx * this.offX;
    const ky: number = dy + my * this.offY;

    this.dX = dx;
    this.dY = dy;
    this.dW = dw;
    this.dH = dh;
    this.kX = kx;
    this.kY = ky;
    this.kW = kw;
    this.kH = kh;
  }

  /** 目标成片尺寸（长边 1920，16 对齐） */
  outSize(): number[] {
    const long: number = 1920;
    const tar: number = this.effAr();
    let w: number = long;
    let h: number = long;
    if (tar >= 1) {
      w = long;
      h = Math.round(long / tar / 2) * 2;
    } else {
      h = long;
      w = Math.round(long * tar / 2) * 2;
    }
    return [w, h];
  }

  sizeText(): string {
    const s: number[] = this.outSize();
    return s[0] + '×' + s[1];
  }

  /** 源视频显示尺寸文案 */
  srcSizeText(): string {
    if (this.pngW > 0 && this.pngH > 0) {
      return this.pngW + '×' + this.pngH;
    }
    return '读取中';
  }

  qualityLabel(): string {
    if (this.ar === 0) {
      return '原画';
    }
    const nm: string = this.nameOf(this.ar);
    return nm.length > 0 ? nm : this.sizeText();
  }

  private nameOf(v: number): string {
    if (v === 0.5625) {
      return '9:16';
    }
    if (v === 1) {
      return '1:1';
    }
    if (v > 1.7) {
      return '16:9';
    }
    return '';
  }

  private tagOf(v: number): string {
    if (v === 0) {
      return 'orig';
    }
    if (v < 0.7) {
      return '9x16';
    }
    if (v === 1) {
      return '1x1';
    }
    return '16x9';
  }

  async doExport(): Promise<void> {
    if (this.srcPath.length === 0 || this.busy) {
      return;
    }
    this.busy = true;
    this.prog = 0;
    this.outPath = '';
    this.msg = '准备中…';
    const dir: string = AppStore.outputDir();
    try {
      if (!fs.accessSync(dir)) {
        fs.mkdirSync(dir, true);
      }
    } catch (e) {
      // ignore
    }
    const stamp: number = Date.now();
    this.msg = '开始裁切…';
    try {
      const meta: MediaMeta | null = NativeTool.probe(this.srcPath);
      if (meta === null || !meta.hasVideo) {
        throw new Error('无法读取视频');
      }
      const sw: number = meta.width;
      const sh: number = meta.height;
      const rot: number = (((meta.rotation % 360) + 360) % 360);
      const dst: string = dir + '/裁切_' + stamp + '_' + this.tagOf(this.ar) + '.mp4';

      if (this.ar <= 0) {
        /* 跟随源：原样转封装，不重编码 */
        const r0: string = await NativeTool.remux(this.srcPath, dst, 0, 0, OutFormat.MP4,
          (p: number) => {
            this.prog = p;
            this.msg = '转封装 ' + Math.round(p) + '%';
          });
        if (r0 === 'cancelled') {
          this.msg = '已取消';
          this.busy = false;
          return;
        }
        if (r0.length > 0) {
          throw new Error('导出失败：' + r0);
        }
        this.finish(dst, '原画');
        return;
      }

      const arStore: number = (rot === 90 || rot === 270) ? 1 / this.ar : this.ar;
      let cwv: number = sw;
      let chv: number = sh;
      if (sw / sh > arStore) {
        cwv = Math.round(sh * arStore);
      } else {
        chv = Math.round(sw / arStore);
      }
      cwv = Math.min(sw - (sw % 16), Math.max(16, Math.round(cwv / 16) * 16));
      chv = Math.min(sh - (sh % 16), Math.max(16, Math.round(chv / 16) * 16));
      /* 按预览里拖动出来的位置换算（显示坐标，旋转交给 native 处理） */
      const dispW0: number = (rot === 90 || rot === 270) ? sh : sw;
      const dispH0: number = (rot === 90 || rot === 270) ? sw : sh;
      const kwD: number = dispW0 * Math.min(1, this.kW / Math.max(1, this.dW));
      const khD: number = dispH0 * Math.min(1, this.kH / Math.max(1, this.dH));
      let fx: number = Math.max(0, dispW0 - kwD) * this.offX;
      let fy: number = Math.max(0, dispH0 - khD) * this.offY;
      fx = Math.max(0, Math.min(dispW0 - 2, Math.round(fx / 2) * 2));
      fy = Math.max(0, Math.min(dispH0 - 2, Math.round(fy / 2) * 2));
      const fw: number = Math.min(dispW0 - fx, Math.max(2, Math.round(kwD / 2) * 2));
      const fh: number = Math.min(dispH0 - fy, Math.max(2, Math.round(khD / 2) * 2));
      const sz: number[] = this.outSize();

      /* 音轨单独抽出，裁完再并回 */
      let aac: string = '';
      if (meta.hasAudio) {
        this.msg = '抽离原音…';
        const aOut: string = dir + '/裁切_' + stamp + '_a.m4a';
        const ra: string = await NativeTool.remuxAudio(this.srcPath, aOut, (p: number) => {
        });
        if (ra.length === 0) {
          aac = aOut;
        }
      }

      const tmpV: string = dir + '/裁切_' + stamp + '_v.mp4';
      const rc: string = await NativeTool.cropVideo(this.srcPath, tmpV, fx, fy, fw, fh,
        sz[0], sz[1], 6000000, (p: number) => {
          this.prog = p;
          this.msg = '裁切编码 ' + Math.round(p) + '%';
        });
      if (rc === 'cancelled') {
        this.cleanup([tmpV, aac]);
        this.msg = '已取消';
        this.busy = false;
        return;
      }
      if (rc.length > 0) {
        this.cleanup([tmpV, aac]);
        if (rc.indexOf('encoder') >= 0 || rc.indexOf('编码器') >= 0) {
          throw new Error('当前设备没有可用的编码器，无法导出');
        }
        throw new Error('裁切失败：' + rc);
      }

      if (aac.length > 0) {
        this.msg = '合回原音…';
        const rg: string = await NativeTool.merge(tmpV, aac, dst, (p: number) => {
          this.prog = 90 + p * 0.1;
        });
        this.cleanup([tmpV, aac]);
        if (rg.length > 0) {
          throw new Error('音画合流失败：' + rg);
        }
      } else {
        try {
          fs.renameSync(tmpV, dst);
        } catch (e) {
          try {
            fs.copyFileSync(tmpV, dst);
            this.cleanup([tmpV]);
          } catch (e2) {
            this.cleanup([tmpV]);
            const er2 = e2 as Error;
            throw new Error('保存失败：' + (er2.message !== undefined ? er2.message : ''));
          }
        }
      }

      const fin: MediaMeta | null = NativeTool.probe(dst);
      if (fin === null || !fin.hasVideo) {
        throw new Error('产物校验失败');
      }
      this.finish(dst, this.nameOf(this.ar));
    } catch (e) {
      const er = e as Error;
      this.msg = er.message !== undefined ? er.message : '导出失败';
      this.busy = false;
    }
  }

  private finish(dst: string, label: string): void {
    this.prog = 100;
    this.busy = false;
    this.outPath = dst;
    const name: string = dst.substring(dst.lastIndexOf('/') + 1);
    this.msg = '已存到成品：' + name + '（' + label + ' · ' + this.fmtSize(NativeTool.fileSize(dst)) + '）';
    promptAction.showToast({ message: '裁切完成' });
  }

  private cleanup(paths: string[]): void {
    for (const p of paths) {
      if (p.length === 0) {
        continue;
      }
      try {
        if (fs.accessSync(p)) {
          fs.unlinkSync(p);
        }
      } catch (e) {
        // ignore
      }
    }
  }

  fmtSize(b: number): string {
    if (b <= 0) {
      return '0 B';
    }
    if (b < 1024 * 1024) {
      return (b / 1024).toFixed(0) + ' KB';
    }
    return (b / 1024 / 1024).toFixed(1) + ' MB';
  }

  @Builder
  ratioCard(v: number, name: string) {
    Column({ space: 8 }) {
      Stack() {
        Column()
          .width(this.fitW(v))
          .height(this.fitH(v))
          .backgroundColor(this.ar === v
            ? (Theme.dark ? Theme.tint('4D') : Theme.card) : Theme.line)
          .border({
            width: this.ar === v ? 1.5 : 1,
            color: this.ar === v ? Theme.accent : Theme.line2
          })
          .borderRadius(2)
      }
      .width(62)
      .height(62)
      .backgroundColor(Theme.bg2)
      .borderRadius(9)

      Text(name)
        .fontSize(13)
        .fontWeight(this.ar === v ? FontWeight.Medium : FontWeight.Normal)
        .fontColor(this.ar === v ? Theme.accent : Theme.text)
      Text(v === 0 ? '跟随源' : this.cardSize(v))
        .fontSize(10)
        .fontColor(this.ar === v ? Theme.accent : Theme.dim2)
    }
    .layoutWeight(1)
    .height(148)
    .justifyContent(FlexAlign.Center)
    .backgroundColor(this.ar === v ? Theme.soft('33') : Theme.card)
    .border({
      width: 1,
      color: this.ar === v ? Theme.accent : Theme.card2
    })
    .borderRadius(13)
    .onClick(() => {
      if (this.busy) {
        return;
      }
      this.ar = v;
      this.offX = 0.5;
      this.offY = 0.5;
      this.outPath = '';
      this.relayout();
    })
  }

  /** 54 取景框内按比例等比缩放 */
  private fitW(v: number): number {
    const tar: number = v > 0 ? v : this.srcAr();
    if (tar >= 1) {
      return 42;
    }
    return Math.max(10, Math.round(42 * tar));
  }

  private fitH(v: number): number {
    const tar: number = v > 0 ? v : this.srcAr();
    if (tar >= 1) {
      return Math.max(10, Math.round(42 / tar));
    }
    return 42;
  }

  private cardSize(v: number): string {
    const long: number = 1920;
    let w: number = long;
    let h: number = long;
    if (v >= 1) {
      w = long;
      h = Math.round(long / v / 2) * 2;
    } else {
      h = long;
      w = Math.round(long * v / 2) * 2;
    }
    return w + '×' + h;
  }

  build() {
    Column() {
      /* 顶栏 */
      Row() {
        NavChevron({ colorStr: Theme.text })
          .width(38)
          .height(38)
          .onClick(() => {
            router.back();
          })
        Blank()
        Text('裁剪画幅')
          .fontSize(16.5)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
        Blank()
        Text('重置')
          .fontSize(11.5)
          .fontColor(this.ar > 0 ? Theme.accent : Theme.dim2)
          .width(38)
          .textAlign(TextAlign.End)
          .onClick(() => {
            if (this.busy || this.ar === 0) {
              return;
            }
            this.ar = 0;
            this.offX = 0.5;
            this.offY = 0.5;
            this.outPath = '';
            this.relayout();
          })
      }
      .width('100%')
      .height(50)
      .padding({ left: 12, right: 16 })

      /* 画布预览 */
      Stack() {
        if (this.pvPath.length > 0) {
          Image(this.pvPath)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .interpolation(ImageInterpolation.High)

          /* 压暗只作用在画面本身，画面外的信箱区交给页面底色 */
          Column()
            .width(this.dW)
            .height(Math.max(0, this.kY - this.dY))
            .position({ x: this.dX, y: this.dY })
            .backgroundColor('#A6000000')
          Column()
            .width(this.dW)
            .height(Math.max(0, this.dY + this.dH - this.kY - this.kH))
            .position({ x: this.dX, y: this.kY + this.kH })
            .backgroundColor('#A6000000')
          Column()
            .width(Math.max(0, this.kX - this.dX))
            .height(this.kH)
            .position({ x: this.dX, y: this.kY })
            .backgroundColor('#A6000000')
          Column()
            .width(Math.max(0, this.dX + this.dW - this.kX - this.kW))
            .height(this.kH)
            .position({ x: this.kX + this.kW, y: this.kY })
            .backgroundColor('#A6000000')

          /* 保留区框 */
          Column()
            .width(this.kW)
            .height(this.kH)
            .position({ x: this.kX, y: this.kY })
            .border({ width: 1.5, color: Theme.accent })
            .borderRadius(3)
            .backgroundColor('#00000000')
        } else if (this.srcPath.length === 0) {
          Column({ space: 12 }) {
            Text('+')
              .fontSize(24)
              .fontColor(Theme.dim2)
            Text('选一段视频来裁画幅')
              .fontSize(12)
              .fontColor(Theme.sub)
            Row({ space: 8 }) {
              Text('从图库选')
                .fontSize(12)
                .fontColor(Theme.text)
                .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                .backgroundColor(Theme.line)
                .borderRadius(9)
                .onClick(() => {
                  if (!this.busy) {
                    this.pickVideo(0);
                  }
                })
              Text('从文件夹选')
                .fontSize(12)
                .fontColor(Theme.sub)
                .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                .backgroundColor(Theme.card)
                .borderRadius(9)
                .onClick(() => {
                  if (!this.busy) {
                    this.pickVideo(1);
                  }
                })
            }
            if (this.msg.length > 0) {
              Text(this.msg).fontSize(10.5).fontColor(Theme.dim2).maxLines(2)
            }
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        } else {
          Column({ space: 8 }) {
            LoadingProgress().width(26).height(26).color(Theme.dim)
            Text(this.msg.length > 0 ? this.msg : '正在准备预览')
              .fontSize(11)
              .fontColor(Theme.dim)
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.Center)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .margin({ top: 6 })
      .gesture(
        PanGesture({ fingers: 1, distance: 2 })
          .onActionStart((e: GestureEvent) => {
            if (this.busy) {
              return;
            }
            this.dragOX = this.offX;
            this.dragOY = this.offY;
            this.dragging = true;
          })
          .onActionUpdate((e: GestureEvent) => {
            if (this.busy) {
              return;
            }
            const mx: number = Math.max(1, this.dW - this.kW);
            const my: number = Math.max(1, this.dH - this.kH);
            const ox: number = this.dragOX + e.offsetX / mx;
            const oy: number = this.dragOY + e.offsetY / my;
            this.offX = Math.min(1, Math.max(0, ox));
            this.offY = Math.min(1, Math.max(0, oy));
            this.relayout();
          })
          .onActionEnd(() => {
            this.dragging = false;
          })
      )
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const wv: number = Number(newValue.width);
        const hv: number = Number(newValue.height);
        if (wv > 0 && hv > 0 && (Math.abs(wv - this.boxW) > 0.5 || Math.abs(hv - this.boxH) > 0.5)) {
          this.boxW = wv;
          this.boxH = hv;
          this.relayout();
        }
      })

      /* 源信息卡 */
      Column() {
        Row({ space: 8 }) {
          Text(this.srcPath.length > 0 ? this.srcName : '还没选视频')
            .fontSize(12)
            .fontColor(this.srcPath.length > 0 ? Theme.text : Theme.dim)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.MARQUEE })
            .marqueeOptions({ start: true, step: 1, loop: -1, delay: 800 })
            .layoutWeight(1)
          Text(this.srcPath.length > 0 ? (this.srcSizeText() + ' · ' + this.durText()) : '')
            .fontSize(10.5)
            .fontColor(Theme.dim2)
        }
        .width('100%')

        Row({ space: 8 }) {
          Text('图库')
            .fontSize(11.5)
            .fontColor(Theme.sub)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor(Theme.card2)
            .borderRadius(8)
            .onClick(() => {
              if (!this.busy) {
                this.pickVideo(0);
              }
            })
          Text('文件')
            .fontSize(11.5)
            .fontColor(Theme.sub)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor(Theme.card2)
            .borderRadius(8)
            .onClick(() => {
              if (!this.busy) {
                this.pickVideo(1);
              }
            })
          Blank()
          Text(this.srcPath.length > 0 ? '换一段' : '从图库或文件夹选')
            .fontSize(10)
            .fontColor(Theme.dim2)
        }
        .width('100%')
        .margin({ top: 10 })
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .backgroundColor(Theme.card)
      .borderRadius(14)
      .margin({ top: 12, left: 16, right: 16 })

      /* 画幅 */
      Row() {
        Text('画幅')
          .fontSize(11)
          .fontColor(Theme.dim)
        Blank()
        Text('拖动框选保留位置')
          .fontSize(10.5)
          .fontColor(Theme.dim2)
      }
      .width('100%')
      .padding({ left: 18, right: 18 })
      .margin({ top: 18, bottom: 10 })

      Row({ space: 8 }) {
        ForEach(this.ratios, (v: number, i: number) => {
          this.ratioCard(v, this.ratioNames[i])
        }, (v: number) => v.toString())
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      Row({ space: 5 }) {
        Text('◎')
          .fontSize(10)
          .fontColor(Theme.dim2)
        Text('只裁画面，原音、帧率、时长不变')
          .fontSize(10)
          .fontColor(Theme.dim2)
      }
      .padding({ left: 11, right: 13, top: 7, bottom: 7 })
      .backgroundColor(Theme.card)
      .borderRadius(999)
      .margin({ top: 12, bottom: 12 })

      Blank()

      /* 导出卡 */
      Column() {
        Column() {
          Row() {
            Text(this.outPath.length > 0 ? '已导出' : '成片')
              .fontSize(11.5)
              .fontColor(Theme.dim)
            Blank()
            Text(this.ar > 0 ? (this.sizeText() + ' · 约 6 Mbps') : '与原片一致')
              .fontSize(12)
              .fontColor(this.ar > 0 ? Theme.text : Theme.dim2)
            if (this.outPath.length > 0) {
              Text('存相册')
                .fontSize(10.5)
                .fontColor(Theme.accent)
                .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                .backgroundColor(Theme.tint('1F'))
                .borderRadius(7)
                .margin({ left: 10 })
                .onClick(() => {
                  this.saveAs();
                })
            }
          }
          .width('100%')

          if (this.busy) {
            Row() {
              Column()
                .width((this.prog > 0 ? this.prog : 2) + '%')
                .height(3)
                .backgroundColor(Theme.accent)
                .borderRadius(2)
            }
            .width('100%')
            .height(3)
            .backgroundColor(Theme.bg2)
            .borderRadius(2)
            .margin({ top: 10 })
          }

          if (this.msg.length > 0) {
            Text(this.msg)
              .fontSize(10.5)
              .fontColor(this.outPath.length > 0 ? Theme.green : Theme.sub)
              .width('100%')
              .margin({ top: 8 })
              .maxLines(2)
          }

          Button(this.busy ? ('裁切中 ' + Math.round(this.prog) + '%') :
            (this.outPath.length > 0 ? '再裁一版' : '导出裁切视频'))
            .width('100%')
            .height(48)
            .fontSize(14.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(this.srcPath.length > 0 && !this.busy ? Theme.onAccent : Theme.dim2)
            .backgroundColor(this.srcPath.length > 0 && !this.busy ? Theme.solid : Theme.card)
            .border({
              width: 1,
              color: this.srcPath.length > 0 && !this.busy ? Theme.accent : Theme.line
            })
            .borderRadius(12)
            .enabled(this.srcPath.length > 0 && !this.busy)
            .margin({ top: 12 })
            .onClick(() => {
              this.doExport();
            })
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 12, bottom: 12 })
        .backgroundColor(Theme.card)
        .borderRadius(16)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      Blank().height(this.navH > 0 ? this.navH : 16)
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.statusH })
    .backgroundColor(Theme.bg)
  }

  private fitLabel(): string {
    return '保留 ' + this.sizeText() + '，两侧裁掉';
  }

  private durText(): string {
    if (this.durMs <= 0) {
      return '';
    }
    const s: number = Math.round(this.durMs / 1000);
    if (s < 60) {
      return s + ' 秒';
    }
    return Math.floor(s / 60) + ':' + (s % 60 < 10 ? '0' : '') + (s % 60);
  }

  async saveAs(): Promise<void> {
    if (this.outPath.length === 0) {
      return;
    }
    const name: string = this.outPath.substring(this.outPath.lastIndexOf('/') + 1);
    try {
      const uri: string = await Exporter.saveAs(this.outPath, name);
      if (uri.length > 0) {
        promptAction.showToast({ message: '已另存' });
      }
    } catch (e) {
      const er = e as Error;
      promptAction.showToast({ message: er.message !== undefined ? er.message : '保存失败' });
    }
  }
}
