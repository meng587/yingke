import { UIAbility, AbilityConstant, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AppStore } from '../store/AppStore';
import { SelfTest } from '../service/SelfTest';
import { Downloader } from '../service/Downloader';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    AppStore.init(this.context);
    AppStorage.setOrCreate<string>('accentKey', AppStore.settings.themeKey);
    AppStorage.setOrCreate<string>('styleKey', AppStore.settings.styleKey);
    hilog.info(0x0000, 'shiyi', 'EntryAbility onCreate');
    let u: string = '';
    const ps: Record<string, Object> | undefined = want.parameters;
    if (ps !== undefined) {
      const v: Object | undefined = ps['yturl'];
      if (v !== undefined && v !== null) {
        u = v.toString();
      }
    }
    let g: string = '';
    if (ps !== undefined) {
      const gv: Object | undefined = ps['gear'];
      if (gv !== undefined && gv !== null) {
        g = gv.toString();
      }
      if (u.length > 0) {
        const x: Object | undefined = ps['yturl'];
        if (x !== undefined) {
          u = x.toString();
        }
      }
    }
    SelfTest.kick(u, g);
    // 上次没下完的任务已经置回 waiting，开机 0.6s 后自动接着排
    setTimeout(() => {
      Downloader.pump();
    }, 600);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'shiyi', 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      windowStage.getMainWindow((err2, win) => {
        if (err2.code) {
          return;
        }
        try {
          // 应用窗口铺满整屏：状态栏与手势条区域改由页面背景绘制，上下不再有系统黑条
          win.setWindowLayoutFullScreen(true);
          win.setWindowSystemBarProperties({
            // 与页面背景同色：上下不留色带，视觉上像铺满整屏
            statusBarColor: '#00000000',
            navigationBarColor: '#00000000',
            statusBarContentColor: '#FFFFFF',
            navigationBarContentColor: '#FFFFFF',
            isStatusBarLightIcon: true,
            isNavigationBarLightIcon: true,
          });
        } catch (e) {
          hilog.warn(0x0000, 'shiyi', 'system bar props unsupported');
        }
      });
    });
  }
}
