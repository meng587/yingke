import { ParseView } from '../view/ParseView';
import { TaskView } from '../view/TaskView';
import { ToolView } from '../view/ToolView';
import { MineView } from '../view/MineView';
import { Theme } from '../common/Theme';
import { router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';

@Entry
@Component
struct Index {
  @State curTab: number = 0;
  /** 全局沉浸式：状态栏高度（vp），内容整体下移，避免被状态栏压住 */
  @State topH: number = 0;
  /** 底部手势条高度（vp），dock 上移，避免贴到物理底边 */
  @State navH: number = 0;
  /** 任务页左滑「编辑」带来的成品，转交给工具页 */
  @State editPath: string = '';
  @State editName: string = '';
  @State editTick: number = 0;
  private controller: TabsController = new TabsController();

  aboutToAppear(): void {
    this.readSafeArea();
  }

  /** 读系统避让区：窗口全屏后，内容按避让区让位，背景仍然铺满整屏 */
  async readSafeArea(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const w: window.Window = await window.getLastWindow(ctx);
      const sys: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const nav: window.AvoidArea = w.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      const t: number = Math.max(0, Math.round(this.getUIContext().px2vp(sys.topRect.height)));
      const n: number = Math.max(0, Math.round(this.getUIContext().px2vp(nav.bottomRect.height)));
      this.topH = t;
      this.navH = n;
      /* 浅底风格下状态栏/手势条文字要转深，否则白字压在米白上看不见 */
      const fg: string = Theme.dark ? '#F2F3F7' : '#1C2B24';
      await w.setWindowSystemBarProperties({
        statusBarContentColor: fg,
        navigationBarContentColor: fg
      });
    } catch (e) {
    }
  }

  goTab(i: number): void {
    this.curTab = i;
    this.controller.changeIndex(i);
  }

  /** 选中态图标随主题换色：不同主色配不同 svg（$rawfile 只认字面量） */
  iconOn(i: number): Resource {
    if (Theme.styleKey() === 'amber') {
      if (i === 0) {
        return $rawfile('tab/parse_on_amber.svg');
      }
      if (i === 1) {
        return $rawfile('tab/tasks_on_amber.svg');
      }
      if (i === 2) {
        return $rawfile('tab/tools_on_amber.svg');
      }
      return $rawfile('tab/mine_on_amber.svg');
    }
    if (!Theme.dark) {
      const red: boolean = Theme.styleKey() === 'paper';
      if (i === 0) {
        return red ? $rawfile('tab/parse_on_red.svg') : $rawfile('tab/parse_on_ink.svg');
      }
      if (i === 1) {
        return red ? $rawfile('tab/tasks_on_red.svg') : $rawfile('tab/tasks_on_ink.svg');
      }
      if (i === 2) {
        return red ? $rawfile('tab/tools_on_red.svg') : $rawfile('tab/tools_on_ink.svg');
      }
      return red ? $rawfile('tab/mine_on_red.svg') : $rawfile('tab/mine_on_ink.svg');
    }
    const k: string = Theme.accentKey();
    if (i === 0) {
      if (k === 'teal') {
        return $rawfile('tab/parse_on_teal.svg');
      }
      if (k === 'blue') {
        return $rawfile('tab/parse_on_blue.svg');
      }
      if (k === 'mag') {
        return $rawfile('tab/parse_on_mag.svg');
      }
      return $rawfile('tab/parse_on.svg');
    }
    if (i === 1) {
      if (k === 'teal') {
        return $rawfile('tab/tasks_on_teal.svg');
      }
      if (k === 'blue') {
        return $rawfile('tab/tasks_on_blue.svg');
      }
      if (k === 'mag') {
        return $rawfile('tab/tasks_on_mag.svg');
      }
      return $rawfile('tab/tasks_on.svg');
    }
    if (i === 2) {
      if (k === 'teal') {
        return $rawfile('tab/tools_on_teal.svg');
      }
      if (k === 'blue') {
        return $rawfile('tab/tools_on_blue.svg');
      }
      if (k === 'mag') {
        return $rawfile('tab/tools_on_mag.svg');
      }
      return $rawfile('tab/tools_on.svg');
    }
    if (k === 'teal') {
      return $rawfile('tab/mine_on_teal.svg');
    }
    if (k === 'blue') {
      return $rawfile('tab/mine_on_blue.svg');
    }
    if (k === 'mag') {
      return $rawfile('tab/mine_on_mag.svg');
    }
    return $rawfile('tab/mine_on.svg');
  }

  /** 悬空 tab 的单项（点击切页；选中品红） */
  @Builder
  dockItem(i: number, iconOn: Resource, iconOff: Resource, label: string) {
    Column({ space: 4 }) {
      Image(this.curTab === i ? iconOn : iconOff)
        .width(23)
        .height(23)
        .objectFit(ImageFit.Contain)
        .scale({ x: this.curTab === i ? 1.08 : 1, y: this.curTab === i ? 1.08 : 1 })
        .animation({ duration: 220, curve: Curve.FastOutSlowIn })
      Text(label)
        .fontSize(10.5)
        .lineHeight(12)
        .fontColor(this.curTab === i ? Theme.accent : Theme.dim)
        .fontWeight(this.curTab === i ? FontWeight.Medium : FontWeight.Regular)
        .animation({ duration: 220, curve: Curve.FastOutSlowIn })
      Row()
        .width(14)
        .height(3)
        .borderRadius(2)
        .margin({ top: 1 })
        .backgroundColor(this.curTab === i ? Theme.accent : '#00000000')
        .animation({ duration: 220, curve: Curve.FastOutSlowIn })
    }
    .layoutWeight(1)
    .height(56)
    .justifyContent(FlexAlign.Center)
    .onClick(() => {
      this.goTab(i);
    })
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Tabs({ barPosition: BarPosition.End, index: this.curTab, controller: this.controller }) {
        TabContent() {
          Stack() {
            ParseView({
              onGoTasks: () => {
                this.goTab(1);
              }
            })
          }
          .width('100%')
          .height('100%')
          .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }

        TabContent() {
          Stack() { TaskView({
            onEdit: (path: string, name: string) => {
              /* 直接进编辑器，不再绕道工具页（工具页各功能自己选片） */
              router.pushUrl({ url: 'pages/Editor', params: { path: path, name: name } });
            }
          }) }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }

        TabContent() {
          Stack() {
            ToolView({ extPath: this.editPath, extName: this.editName, extTick: this.editTick })
          }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }

        TabContent() {
          Stack() { MineView() }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }
      }
      .barHeight(0)
      .barMode(BarMode.Fixed)
      .animationDuration(280)
      .scrollable(false)
      .onChange((index: number) => {
        this.curTab = index;
      })
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.bg)
      .padding({ top: this.topH })
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])

      /* 悬空 tab：深灰磨砂玻璃 + 描边 + 投影，内容从下方穿过时被模糊 */
      Row() {
        Stack({ alignContent: Alignment.TopStart }) {
          Row()
            .width('100%')
            .height(56)
            .borderRadius(28)
            .backgroundColor(Theme.glass)
            .backgroundBlurStyle(BlurStyle.COMPONENT_THICK,
              { colorMode: Theme.dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT })
            .border({ width: 1, color: Theme.hairline })
            .shadow({ radius: 22, color: Theme.dockShadow, offsetX: 0, offsetY: 10 })

          Stack({ alignContent: Alignment.TopStart }) {
            Row({ space: 0 }) {
              this.dockItem(0, this.iconOn(0), $rawfile('tab/parse_off.svg'), '解析')
              this.dockItem(1, this.iconOn(1), $rawfile('tab/tasks_off.svg'), '任务')
              this.dockItem(2, this.iconOn(2), $rawfile('tab/tools_off.svg'), '工具')
              this.dockItem(3, this.iconOn(3), $rawfile('tab/mine_off.svg'), '我的')
            }
            .width('100%')
            .height(56)
          }
          .width('100%')
          .height(56)
          .borderRadius(28)
          .clip(true)
        }
        .width('90%')
        .height(56)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ bottom: this.navH + 6 })

    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }
}
