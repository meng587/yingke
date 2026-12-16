import { ParseView } from '../view/ParseView';
import { TaskView } from '../view/TaskView';
import { ToolView } from '../view/ToolView';
import { MineView } from '../view/MineView';
import { Theme } from '../common/Theme';
import { curves, promptAction, router, window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { AutoClean } from '../service/AutoClean';
import { Fmt } from '../common/Theme';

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
  /** dock 实测宽度（vp），用于选中胶囊滑动定位 */
  @State dockW: number = 0;
  /** 列表下滑时收起悬空 Dock，上滑/切页时重新露出 */
  @State dockHidden: boolean = false;

  aboutToAppear(): void {
    this.readSafeArea();
    /* 启动后稍等首屏渲染再自动清理，避免卡顿 */
    setTimeout(() => {
      const r = AutoClean.runOnStart();
      if (r.removed > 0) {
        promptAction.showToast({ message: '已自动清理 ' + r.removed + ' 个文件，释放 ' + Fmt.size(r.freed) });
      }
    }, 1200);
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
    this.dockHidden = false;
    this.controller.changeIndex(i);
  }

  /** 子页滚动方向通知：down=true 内容下滑（手指上滑）收起 Dock，false 下拉时露出 */
  onPageScroll(down: boolean): void {
    if (this.dockHidden !== down) {
      this.dockHidden = down;
    }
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

  /** 悬空 tab 的单项（点击切页；选中用主色） */
  @Builder
  dockItem(i: number, iconOn: Resource, iconOff: Resource, label: string) {
    Column({ space: 3 }) {
      Image(this.curTab === i ? iconOn : iconOff)
        .width(24)
        .height(24)
        .objectFit(ImageFit.Contain)
        .scale({ x: this.curTab === i ? 1.1 : 1, y: this.curTab === i ? 1.1 : 1 })
        .animation({ curve: curves.springMotion(0.28, 0.68) })
      Text(label)
        .fontSize(11)
        .lineHeight(13)
        .fontColor(this.curTab === i ? Theme.accent : Theme.dim)
        .fontWeight(this.curTab === i ? FontWeight.Medium : FontWeight.Regular)
        .animation({ duration: 200, curve: Curve.FastOutSlowIn })
    }
    .layoutWeight(1)
    .height(58)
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
              },
              onGoMine: () => {
                this.goTab(3);
              },
              onScrollDir: (down: boolean) => {
                this.onPageScroll(down);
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
            },
            onScrollDir: (down: boolean) => {
              this.onPageScroll(down);
            }
          }) }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }

        TabContent() {
          Stack() {
            ToolView({
              extPath: this.editPath,
              extName: this.editName,
              extTick: this.editTick,
              onScrollDir: (down: boolean) => {
                this.onPageScroll(down);
              }
            })
          }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }

        TabContent() {
          Stack() { MineView({
            curTab: this.curTab,
            onScrollDir: (down: boolean) => {
              this.onPageScroll(down);
            }
          }) }
            .width('100%')
            .height('100%')
            .alignContent(Alignment.TopStart)
          .padding({ bottom: 0 })
        }
      }
      .barHeight(0)
      .barMode(BarMode.Fixed)
      .animationDuration(220)
      .scrollable(true)
      /* 滑动/点击切换动画一开始就同步 dock 选中态，胶囊不再等页面切完才追 */
      .onAnimationStart((index: number, targetIndex: number, extraInfo: TabsAnimationEvent) => {
        this.dockHidden = false;
        if (targetIndex >= 0 && targetIndex < 4 && targetIndex !== this.curTab) {
          this.curTab = targetIndex;
        }
      })
      .onChange((index: number) => {
        this.curTab = index;
      })
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.bg)
      .padding({ top: this.topH })
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])

      /* 悬空 tab：磨砂玻璃 + 顶部高光 + 描边 + 双层投影，内容从下方穿过时被模糊 */
      Row() {
        Stack({ alignContent: Alignment.TopStart }) {
          Row()
            .width('100%')
            .height(58)
            .borderRadius(29)
            .backgroundColor(Theme.glass)
            .backgroundBlurStyle(BlurStyle.COMPONENT_THICK,
              { colorMode: Theme.dark ? ThemeColorMode.DARK : ThemeColorMode.LIGHT })
            .border({ width: 1, color: Theme.hairline })
            .shadow({ radius: 8, color: Theme.dark ? '#59000000' : '#0F7A6A4A', offsetX: 0, offsetY: 3 })
            .shadow({ radius: 24, color: Theme.dockShadow, offsetX: 0, offsetY: 12 })

          /* 顶部玻璃高光，贴边渐隐 */
          Row()
            .width('100%')
            .height(58)
            .borderRadius(29)
            .linearGradient({
              angle: 180,
              colors: Theme.dark
                ? [['#14FFFFFF', 0], ['#04FFFFFF', 0.42], ['#00FFFFFF', 1]]
                : [['#66FFFFFF', 0], ['#14FFFFFF', 0.42], ['#00FFFFFF', 1]]
            })
            .hitTestBehavior(HitTestMode.None)

          Stack({ alignContent: Alignment.TopStart }) {
            if (this.dockW > 0) {
              /* 选中胶囊：随 curTab 平移，带淡主色底与细描边 */
              Row()
                .width(this.dockW / 4 - 8)
                .height(48)
                .borderRadius(24)
                .backgroundColor(Theme.soft('33'))
                .border({ width: 1, color: Theme.dark ? Theme.tint('55') : Theme.tint('30') })
                .position({ x: this.dockW / 4 * this.curTab + 4, y: 5 })
                .animation({ curve: curves.springMotion(0.26, 0.86) })
            }
            Row({ space: 0 }) {
              this.dockItem(0, this.iconOn(0), $rawfile('tab/parse_off.svg'), '解析')
              this.dockItem(1, this.iconOn(1), $rawfile('tab/tasks_off.svg'), '任务')
              this.dockItem(2, this.iconOn(2), $rawfile('tab/tools_off.svg'), '工具')
              this.dockItem(3, this.iconOn(3), $rawfile('tab/mine_off.svg'), '我的')
            }
            .width('100%')
            .height(58)
          }
          .width('100%')
          .height(58)
          .borderRadius(29)
          .clip(true)
          .onAreaChange((oldValue: Area, newValue: Area) => {
            const w: number = Number(newValue.width);
            if (!isNaN(w) && w > 0 && Math.abs(w - this.dockW) > 0.5) {
              this.dockW = w;
            }
          })
        }
        .width('92%')
        .height(58)
        .borderRadius(29)
      }
      .width('100%')
      .justifyContent(FlexAlign.Center)
      .margin({ bottom: this.navH + 6 })
      .translate({ y: this.dockHidden ? 96 : 0 })
      .opacity(this.dockHidden ? 0 : 1)
      .hitTestBehavior(this.dockHidden ? HitTestMode.None : HitTestMode.Default)
      .animation({ curve: curves.springMotion(0.26, 0.86) })

    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }
}
