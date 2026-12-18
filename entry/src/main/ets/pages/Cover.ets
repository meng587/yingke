import { router, promptAction, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { AppStore } from '../store/AppStore';
import { Cover } from '../service/Cover';
import { Exporter } from '../service/Exporter';
import { NativeTool } from '../service/NativeTool';
import { MediaMeta } from '../model/Types';
import { Theme } from '../common/Theme';
import { NavChevron } from '../common/NavChevron';
import { image } from '@kit.ImageKit';

@Entry
@Component
struct CoverPage {
  @State srcPath: string = '';
  @State srcName: string = '视频';
  @State durMs: number = 0;
  @State atMs: number = 0;
  @State outPath: string = '';
  @State busy: boolean = false;
  @State msg: string = '';
  @State statusH: number = 0;
  @State navH: number = 0;
  @State pvAr: number = 16 / 9;   // 抽出帧的真实宽高比，竖片按竖的排
  @State vw: number = 390;        // 窗口宽（vp）
  @State vh: number = 844;        // 窗口高（vp）

  async aboutToAppear(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const w: window.Window = await window.getLastWindow(ctx);
      await w.setWindowLayoutFullScreen(true);
      const area: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const na: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(area.topRect.height)));
      this.navH = Math.max(0, Math.round(this.getUIContext().px2vp(na.bottomRect.height)));
      this.vw = this.getUIContext().px2vp(w.getWindowProperties().windowRect.width);
      this.vh = this.getUIContext().px2vp(w.getWindowProperties().windowRect.height);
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

  /** 默认带出最近一个成品，省一次选文件 */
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
      this.srcPath = best;
      this.srcName = best.substring(best.lastIndexOf('/') + 1);
      const m: MediaMeta | null = NativeTool.probe(best);
      this.durMs = m !== null ? Math.round(m.duration / 1000) : 0;
    } catch (e) {
      // ignore
    }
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
        return;
      }
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e) {
        // ignore
      }
      const name: string = uris[0].substring(uris[0].lastIndexOf('/') + 1);
      const dst: string = dir + '/cover_src_' + Date.now() + '_' + name;
      /* importTo 成功返回落地路径，失败才抛异常，这里按「有没有拿到路径」判断 */
      const local: string = await Exporter.importTo(uris[0], dst);
      if (local.length === 0) {
        this.msg = '读取视频失败';
        return;
      }
      this.srcPath = local;
      this.srcName = name;
      this.outPath = '';
      this.pvAr = 16 / 9;
      this.msg = '';
      const m: MediaMeta | null = NativeTool.probe(local);
      this.durMs = m !== null ? Math.round(m.duration / 1000) : 0;
      this.atMs = 0;
    } catch (e) {
      const er = e as Error;
      this.msg = er.message !== undefined ? er.message : '选择视频失败';
    }
  }

  atLabel(): string {
    if (this.durMs <= 0) {
      return '0.0s';
    }
    return (this.atMs / 1000).toFixed(1) + 's';
  }

  async grab(): Promise<void> {
    if (this.srcPath.length === 0 || this.busy) {
      return;
    }
    this.busy = true;
    this.msg = '正在抽帧…';
    const dst: string = AppStore.outputDir() + '/cover_' + Date.now() + '.png';
    try {
      const r: string = await Cover.grab(this.srcPath, this.atMs, dst);
      if (r.length > 0) {
        this.msg = '抽帧失败：' + r;
        this.outPath = '';
      } else {
        this.outPath = dst;
        this.pvAr = this.readAr(dst);
        this.msg = '已抽到一帧，可保存';
      }
    } catch (e) {
      const er = e as Error;
      this.msg = er.message !== undefined ? er.message : '抽帧失败';
    }
    this.busy = false;
  }

  /** 读 PNG 的真实宽高比，失败就退回 16:9 */
  readAr(path: string): number {
    try {
      const src: image.ImageSource = image.createImageSource(path);
      const info: image.ImageInfo = src.getImageInfoSync();
      const w: number = info.size.width;
      const h: number = info.size.height;
      src.release();
      if (w > 0 && h > 0) {
        return w / h;
      }
    } catch (e) {
      // 读不到就按横片处理
    }
    return 16 / 9;
  }

  /** 预览卡宽高：按帧比例装进「可用宽 × 屏高 42%」，竖片就是窄高卡，不越过底部按钮 */
  pvCardW(): number {
    const maxW: number = Math.max(120, this.vw - 32);
    const maxH: number = Math.max(140, this.vh * 0.42);
    const ar: number = this.pvAr > 0.1 && this.pvAr < 10 ? this.pvAr : 16 / 9;
    return Math.round(Math.min(maxW, maxH * ar));
  }

  pvCardH(): number {
    const ar: number = this.pvAr > 0.1 && this.pvAr < 10 ? this.pvAr : 16 / 9;
    return Math.round(this.pvCardW() / ar);
  }

  async save(): Promise<void> {
    if (this.outPath.length === 0) {
      return;
    }
    const name: string = 'cover_' + Date.now();
    try {
      const ok: number = await Exporter.saveToAlbum(this.outPath, name, 'png');
      if (ok > 0) {
        promptAction.showToast({ message: '已保存到相册' });
      }
    } catch (e) {
      const er = e as Error;
      promptAction.showToast({ message: er.message !== undefined ? er.message : '保存失败' });
    }
  }

  @Builder
  chip(label: string, v: number, on: boolean) {
    Text(label)
      .fontSize(12)
      .fontColor(!on ? Theme.line2 : (this.atMs === v ? Theme.accent : Theme.sub))
      .textAlign(TextAlign.Center)
      .height(40)
      .layoutWeight(1)
      .borderRadius(10)
      .backgroundColor(this.atMs === v && on ? Theme.bg2 : Theme.card)
      .border({
        width: 1,
        color: this.atMs === v && on ? Theme.accent : Theme.card2
      })
      .enabled(on)
      .onClick(() => {
        this.atMs = v;
        this.outPath = '';
      })
  }

  build() {
    Column() {
      // 固定头部：返回 + 标题（不随内容滚动，也不受滚动容器干扰）
      Row() {
        NavChevron({ colorStr: Theme.text })
          .width(44)
          .height(44)
          .onClick(() => {
            router.back();
          })
        Blank()
        Text('导出封面').fontSize(16.5).fontWeight(FontWeight.Medium).fontColor(Theme.text)
        Blank()
        Text('').width(38)
      }
      .width('100%')
      .height(50)
      .padding({ left: 12, right: 12 })

      Column() {
      Text('从视频里抽一帧，存成 PNG，发布时直接当封面。')
        .fontSize(11)
        .fontColor(Theme.dim)
        .width('100%')
        .margin({ bottom: 12 })

      // 源视频卡
      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text(this.srcPath.length > 0 ? this.srcName : '还没选视频')
            .fontSize(13)
            .fontColor(this.srcPath.length > 0 ? Theme.text : Theme.dim)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.MARQUEE })
            .marqueeOptions({ start: true, step: 1, loop: -1, delay: 800 })
          Text(this.durMs > 0 ? ('时长 ' + (this.durMs / 1000).toFixed(1) + ' 秒 · 最近成品') : '支持 mp4 / mov / mkv / ts')
            .fontSize(10.5)
            .fontColor(Theme.dim)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text(this.srcPath.length > 0 ? '换一个' : '选择')
          .fontSize(11.5)
          .fontColor(Theme.sub)
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .backgroundColor(Theme.card2)
          .borderRadius(8)
          .onClick(() => {
            this.pickVideo();
          })
      }
      .width('100%')
      .padding(14)
      .backgroundColor(Theme.card)
      .borderRadius(14)

      // 时间点
      Row() {
        Text('取哪一帧').fontSize(11).fontColor(Theme.dim)
        Blank()
        Text(this.srcPath.length > 0 ? this.atLabel() : '未选视频').fontSize(11).fontColor(Theme.sub)
      }
      .width('100%')
      .margin({ top: 16, bottom: 8 })

      Row({ space: 6 }) {
        this.chip('首帧', 0, true)
        this.chip('1s', 1000, true)
        this.chip('中间', this.durMs > 0 ? Math.round(this.durMs / 2) : 0, this.durMs > 0)
        this.chip('末帧', this.durMs > 0 ? Math.max(0, this.durMs - 1000) : 0, this.durMs > 0)
      }
      .width('100%')

      Button(this.busy ? '抽帧中…' : '抽取这一帧')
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
        .margin({ top: 16 })
        .onClick(() => {
          this.grab();
        })

      // 预览区：占满剩余高度，未抽帧时是占位提示
      Stack({ alignContent: Alignment.Center }) {
        if (this.outPath.length === 0) {
          Column({ space: 8 }) {
            Text('▣').fontSize(22).fontColor(Theme.line2)
            Text('抽帧后在这里预览').fontSize(11).fontColor(Theme.dim2)
          }
        } else {
          Image('file://' + this.outPath)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
        }
      }
      .width(this.pvCardW())
      .height(this.pvCardH())
      .backgroundColor(Theme.dark ? Theme.bg2 : Theme.card2)
      .borderRadius(14)
      .border({ width: 1, color: Theme.line })
      .clip(true)
      .margin({ top: 16 })

      // 保存：与其余工具页一致的深底金边主按钮
      Text('保存到相册')
        .fontSize(14.5)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.outPath.length > 0 ? Theme.onAccent : Theme.dim2)
        .width('100%')
        .height(48)
        .textAlign(TextAlign.Center)
        .borderRadius(12)
        .backgroundColor(this.outPath.length > 0 ? Theme.solid : Theme.card)
        .border({
          width: 1,
          color: this.outPath.length > 0 ? Theme.accent : Theme.line
        })
        .margin({ top: 12 })
        .onClick(() => {
          this.save();
        })

      if (this.msg.length > 0) {
        Text(this.msg)
          .fontSize(11)
          .fontColor(Theme.sub)
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 10 })
      }

    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Start)
    .padding({ left: 16, right: 16, top: 6, bottom: this.navH + 16 })
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.statusH })
    .backgroundColor(Theme.bg)
  }
}
