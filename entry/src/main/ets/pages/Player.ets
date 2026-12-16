import { router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Theme, Fmt } from '../common/Theme';

/**
 * 成品预览播放页（独立页）
 * 从任务页「播放」进来：全宽播放器 + 系统控件，支持拖动进度、暂停、全屏。
 */
@Entry
@Component
struct Player {
  @State srcPath: string = '';
  @State title: string = '';
  @State sizeText: string = '';
  @State statusH: number = 0;
  @State navH: number = 0;
  @State err: string = '';
  private vc: VideoController = new VideoController();

  /** 路径含中文等字符时直接拼 file:// 会被判为无效源，逐段编码 */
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

  async aboutToAppear(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const w: window.Window = await window.getLastWindow(ctx);
      await w.setWindowLayoutFullScreen(true);
      const area: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const na: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(area.topRect.height)));
      this.navH = Math.max(0, Math.round(this.getUIContext().px2vp(na.bottomRect.height)));
      await w.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: Theme.text
      });
    } catch (e) {
      this.statusH = 0;
      this.navH = 0;
    }
    const p: Object = router.getParams() as Object;
    if (p !== undefined && p !== null) {
      const rec: Record<string, Object> = p as Record<string, Object>;
      const path: string = rec['path'] as string;
      const t: string = rec['title'] as string;
      if (t !== undefined && t.length > 0) {
        this.title = t;
      }
      if (path !== undefined && path.length > 0) {
        this.srcPath = path;
        try {
          if (fs.accessSync(path)) {
            this.sizeText = Fmt.size(fs.statSync(path).size);
          } else {
            this.err = '成品文件已不在本机';
          }
        } catch (e) {
          this.err = '读取文件信息失败';
        }
      } else {
        this.err = '找不到本地成品文件';
      }
    }
  }

  aboutToDisappear(): void {
    try {
      this.vc.pause();
    } catch (e) {
      // ignore
    }
  }

  build() {
    Column() {
      // 导航栏
      Row() {
        Text('‹')
          .fontSize(24)
          .fontColor(Theme.text)
          .width(44)
          .height(44)
          .textAlign(TextAlign.Center)
          .borderRadius(22)
          .onClick(() => {
            router.back();
          })
        Text(this.title.length > 0 ? this.title : '播放')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(Theme.text)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.sizeText)
          .fontSize(11)
          .fontColor(Theme.dim)
          .width(52)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height(50 + this.statusH)
      .padding({ left: 12, right: 12, top: this.statusH })

      // 播放区
      if (this.err.length > 0) {
        Column({ space: 8 }) {
          Text('无法播放').fontSize(14).fontColor(Theme.text)
          Text(this.err).fontSize(11.5).fontColor(Theme.dim).textAlign(TextAlign.Center)
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Column() {
          Video({ src: this.fileUri(this.srcPath), controller: this.vc })
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
            .autoPlay(true)
            .controls(true)
            .loop(false)
            .onError((e?: BusinessError) => {
              this.err = '播放失败（错误码 ' + (e === undefined ? -1 : e.code) + '），文件可能已损坏或编码不受支持';
            })
        }
        .width('100%')
        .layoutWeight(1)
        .backgroundColor('#000000')
      }

      // 底部留白避让导航条
      Row().height(this.navH + 8).width('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }
}