import { router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { Fmt } from '../common/Theme';
import { NavChevron } from '../common/NavChevron';

/**
 * 图片查看页（独立页）
 * 从任务页「查看」进来：全屏黑底自适应显示，支持双指缩放与拖动。
 */
@Entry
@Component
struct ImageViewer {
  @State srcPath: string = '';
  @State title: string = '';
  @State sizeText: string = '';
  @State statusH: number = 0;
  @State err: string = '';
  @State zoom: number = 1;
  @State offsetX: number = 0;
  @State offsetY: number = 0;
  private pinchBase: number = 1;
  private panBaseX: number = 0;
  private panBaseY: number = 0;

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
      this.statusH = Math.max(0, Math.round(this.getUIContext().px2vp(area.topRect.height)));
      await w.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        statusBarContentColor: '#FFFFFF',
        navigationBarColor: '#000000',
        navigationBarContentColor: '#FFFFFF'
      });
    } catch (e) {
      this.statusH = 0;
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
            this.err = '图片文件已不在本机';
          }
        } catch (e) {
          this.err = '读取图片信息失败';
        }
      } else {
        this.err = '找不到本地图片文件';
      }
    }
  }

  resetZoom(): void {
    this.zoom = 1;
    this.offsetX = 0;
    this.offsetY = 0;
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.err.length > 0) {
        Column({ space: 8 }) {
          Text('无法查看').fontSize(15).fontColor('#FFFFFF')
          Text(this.err).fontSize(12).fontColor('#B8B8B8')
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      } else {
        Image(this.fileUri(this.srcPath))
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .scale({ x: this.zoom, y: this.zoom })
          .translate({ x: this.offsetX, y: this.offsetY })
          .gesture(
            GestureGroup(GestureMode.Parallel,
              PinchGesture({ fingers: 2 })
                .onActionStart(() => {
                  this.pinchBase = this.zoom;
                })
                .onActionUpdate((event: GestureEvent) => {
                  const next: number = this.pinchBase * event.scale;
                  this.zoom = next < 1 ? 1 : (next > 4 ? 4 : next);
                  if (this.zoom <= 1) {
                    this.offsetX = 0;
                    this.offsetY = 0;
                  }
                }),
              PanGesture({ fingers: 1 })
                .onActionStart(() => {
                  this.panBaseX = this.offsetX;
                  this.panBaseY = this.offsetY;
                })
                .onActionUpdate((event: GestureEvent) => {
                  if (this.zoom > 1) {
                    this.offsetX = this.panBaseX + event.offsetX;
                    this.offsetY = this.panBaseY + event.offsetY;
                  }
                })
            )
          )
          .onClick(() => {
            this.resetZoom();
          })
      }

      // 顶部导航浮层
      Row() {
        Stack({ alignContent: Alignment.Center }) {
          NavChevron({ colorStr: '#FFFFFF' })
        }
        .width(44)
        .height(44)
        .borderRadius(22)
        .backgroundColor('#66000000')
        .onClick(() => {
          router.back();
        })
        Text(this.title.length > 0 ? this.title : '图片')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .padding({ left: 8, right: 8 })
        Text(this.sizeText)
          .fontSize(11)
          .fontColor('#E0E0E0')
          .width(44)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .height(50 + this.statusH)
      .padding({ left: 12, right: 12, top: this.statusH })
      .backgroundColor('#33000000')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}
