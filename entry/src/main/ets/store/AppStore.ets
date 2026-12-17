import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { TaskItem, cloneTask } from '../model/Types';
import { StrategyStore } from '../service/StrategyStore';
import { ParseDiag } from '../service/ParseDiag';
import { CookieVault } from '../service/CookieVault';

export class Settings {
  customApi: string = '';
  cookieDouyin: string = '';
  cookieXhs: string = '';
  cookieWeibo: string = '';
  cookieXigua: string = '';
  cookieKuaishou: string = '';
  cookieBilibili: string = '';
  cookieCsdn: string = '';
  concurrency: number = 2;
  preferNoWatermark: boolean = true;
  autoSaveAlbum: boolean = false;
  wifiOnly: boolean = false;
  autoClean: boolean = true;
  wmMode: number = 2;
  wmStrength: number = 8;
  themeKey: string = 'gold';
  styleKey: string = 'night';
}

const PREF_NAME: string = 'shiyi_store';

export class AppStore {
  static context: common.UIAbilityContext | null = null;
  static settings: Settings = new Settings();
  static tasks: TaskItem[] = [];
  static history: string[] = [];
  /** 从解析失败卡片跳转到「我的」时带过去的平台标识：douyin/xhs/kuaishou/bilibili/csdn/custom */
  static cookieJump: string = '';
  private static pref: preferences.Preferences | null = null;

  static init(ctx: common.UIAbilityContext): void {
    AppStore.context = ctx;
    try {
      const options: preferences.Options = { name: PREF_NAME };
      AppStore.pref = preferences.getPreferencesSync(ctx, options);
      AppStore.load();
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'pref init failed %{public}s', JSON.stringify(e));
    }
  }

  static filesDir(): string {
    if (AppStore.context === null) {
      return '';
    }
    return AppStore.context.filesDir;
  }

  static downloadDir(): string {
    return AppStore.filesDir() + '/downloads';
  }

  static outputDir(): string {
    return AppStore.filesDir() + '/outputs';
  }

  /** 老版本存盘缺字段时补默认值，避免 undefined.length 崩溃 */
  private static merge(o: Settings): Settings {
    const d: Settings = new Settings();
    if (o.customApi !== undefined && o.customApi !== null) {
      d.customApi = o.customApi;
    }
    if (o.cookieDouyin !== undefined && o.cookieDouyin !== null) {
      d.cookieDouyin = o.cookieDouyin;
    }
    if (o.cookieXhs !== undefined && o.cookieXhs !== null) {
      d.cookieXhs = o.cookieXhs;
    }
    if (o.cookieWeibo !== undefined && o.cookieWeibo !== null) {
      d.cookieWeibo = o.cookieWeibo;
    }
    if (o.cookieXigua !== undefined && o.cookieXigua !== null) {
      d.cookieXigua = o.cookieXigua;
    }
    if (o.cookieKuaishou !== undefined && o.cookieKuaishou !== null) {
      d.cookieKuaishou = o.cookieKuaishou;
    }
    if (o.cookieBilibili !== undefined && o.cookieBilibili !== null) {
      d.cookieBilibili = o.cookieBilibili;
    }
    if (o.cookieCsdn !== undefined && o.cookieCsdn !== null) {
      d.cookieCsdn = o.cookieCsdn;
    }
    if (o.concurrency !== undefined && o.concurrency !== null) {
      d.concurrency = o.concurrency;
    }
    if (o.preferNoWatermark !== undefined && o.preferNoWatermark !== null) {
      d.preferNoWatermark = o.preferNoWatermark;
    }
    if (o.autoSaveAlbum !== undefined && o.autoSaveAlbum !== null) {
      d.autoSaveAlbum = o.autoSaveAlbum;
    }
    if (o.autoClean !== undefined && o.autoClean !== null) {
      d.autoClean = o.autoClean;
    }
    if (o.wifiOnly !== undefined && o.wifiOnly !== null) {
      d.wifiOnly = o.wifiOnly;
    }
    if (o.wmMode !== undefined && o.wmMode !== null) {
      d.wmMode = o.wmMode;
    }
    if (o.wmStrength !== undefined && o.wmStrength !== null) {
      d.wmStrength = o.wmStrength;
    }
    if (o.themeKey !== undefined && o.themeKey !== null && o.themeKey.length > 0) {
      d.themeKey = o.themeKey;
    }
    if (o.styleKey !== undefined && o.styleKey !== null && o.styleKey.length > 0) {
      d.styleKey = o.styleKey;
    }
    return d;
  }

  private static load(): void {
    const pref = AppStore.pref;
    if (pref === null) {
      return;
    }
    try {
      const s: string = pref.getSync('settings', '{}') as string;
      if (s.length > 2) {
        AppStore.settings = AppStore.merge(JSON.parse(s) as Settings);
      }
      // Cookie 优先从系统加密存储读取；旧版明文偏好里的值自动迁移过去
      const ckMig: Settings = AppStore.settings;
      const ckKeys: string[] = ['douyin', 'xhs', 'weibo', 'xigua', 'kuaishou', 'bilibili', 'csdn'];
      let ckDirty: boolean = false;
      for (let ci = 0; ci < ckKeys.length; ci++) {
        const k: string = ckKeys[ci];
        const oldVal: string = AppStore.getCookieByKey(ckMig, k);
        const v: string = CookieVault.get(k);
        if (v.length > 0) {
          AppStore.setCookieByKey(ckMig, k, v);
        } else if (oldVal.length > 0) {
          CookieVault.put(k, oldVal);
          ckDirty = true;
        }
      }
      if (ckDirty) {
        AppStore.save();
      }
      const t: string = pref.getSync('tasks', '[]') as string;
      if (t.length > 2) {
        AppStore.tasks = (JSON.parse(t) as TaskItem[]).map((x: TaskItem) => cloneTask(x));
        // 上次进程被杀时还停在「下载中/合流中」的任务，重启后要重新排队，否则 UI 会一直卡住
        for (const tk of AppStore.tasks) {
          if (tk.status === 'downloading' || tk.status === 'muxing') {
            tk.status = 'waiting';
            tk.stage = '重新排队';
            tk.error = '';
          } else if (tk.status === 'failed') {
            // 上次因瞬时网络错误失败的任务：重启后自动重新排队续传，永久性错误保持失败
            const er: string = tk.error !== undefined && tk.error !== null ? tk.error : '';
            let transient: boolean = false;
            const mc: RegExpExecArray | null = /^下载失败 code=([0-9]+)$/.exec(er);
            if (mc !== null) {
              const c: number = Number(mc[1]);
              transient = c !== 400 && c !== 401 && c !== 403 && c !== 404 && c !== 410;
            } else if (er.indexOf('超时') >= 0 || er.indexOf('timeout') >= 0 ||
              er.indexOf('网络') >= 0 || er.indexOf('连接') >= 0 || er.indexOf('异常中断') >= 0) {
              transient = true;
            }
            if (transient) {
              tk.status = 'waiting';
              tk.stage = '断点续传重新排队';
              tk.error = '';
            }
          }
        }
      }
      const h: string = pref.getSync('history', '[]') as string;
      if (h.length > 2) {
        AppStore.history = JSON.parse(h) as string[];
        if (AppStore.history.length > 5) {
          AppStore.history = AppStore.history.slice(0, 5);
        }
      }
      const ps: string = pref.getSync('parse_stats', '[]') as string;
      StrategyStore.load(ps);
      const pd: string = pref.getSync('parse_diag', '[]') as string;
      ParseDiag.load(pd);
      // 一次性清理微博旧策略记录（历史 web 抢在 page 前导致元数据缺失）
      const mig: number = pref.getSync('strategy_mig', 0) as number;
      if (mig < 1) {
        StrategyStore.resetPlatform('weibo');
        pref.putSync('strategy_mig', 1);
      }
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'load failed %{public}s', JSON.stringify(e));
    }
  }

  private static getCookieByKey(st: Settings, k: string): string {
    if (k === 'douyin') {
      return st.cookieDouyin;
    }
    if (k === 'xhs') {
      return st.cookieXhs;
    }
    if (k === 'weibo') {
      return st.cookieWeibo;
    }
    if (k === 'xigua') {
      return st.cookieXigua;
    }
    if (k === 'kuaishou') {
      return st.cookieKuaishou;
    }
    if (k === 'bilibili') {
      return st.cookieBilibili;
    }
    if (k === 'csdn') {
      return st.cookieCsdn;
    }
    return '';
  }

  private static setCookieByKey(st: Settings, k: string, v: string): void {
    if (k === 'douyin') {
      st.cookieDouyin = v;
    } else if (k === 'xhs') {
      st.cookieXhs = v;
    } else if (k === 'weibo') {
      st.cookieWeibo = v;
    } else if (k === 'xigua') {
      st.cookieXigua = v;
    } else if (k === 'kuaishou') {
      st.cookieKuaishou = v;
    } else if (k === 'bilibili') {
      st.cookieBilibili = v;
    } else if (k === 'csdn') {
      st.cookieCsdn = v;
    }
  }

  private static saveCookiesToVault(): void {
    const st: Settings = AppStore.settings;
    const keys: string[] = ['douyin', 'xhs', 'weibo', 'xigua', 'kuaishou', 'bilibili', 'csdn'];
    for (let i = 0; i < keys.length; i++) {
      CookieVault.put(keys[i], AppStore.getCookieByKey(st, keys[i]).trim());
    }
  }

  /** 持久化到普通偏好时剥离 Cookie 明文，只保留安全存储的加密副本 */
  private static buildSafeSettings(): Settings {
    const src: Settings = AppStore.settings;
    const d: Settings = new Settings();
    d.customApi = src.customApi;
    d.concurrency = src.concurrency;
    d.preferNoWatermark = src.preferNoWatermark;
    d.autoSaveAlbum = src.autoSaveAlbum;
    d.wifiOnly = src.wifiOnly;
    d.autoClean = src.autoClean;
    d.wmMode = src.wmMode;
    d.wmStrength = src.wmStrength;
    d.themeKey = src.themeKey;
    d.styleKey = src.styleKey;
    return d;
  }

  static save(): void {
    const pref = AppStore.pref;
    if (pref === null) {
      return;
    }
    try {
      AppStore.saveCookiesToVault();
      pref.putSync('settings', JSON.stringify(AppStore.buildSafeSettings()));
      pref.putSync('tasks', JSON.stringify(AppStore.tasks));
      pref.putSync('history', JSON.stringify(AppStore.history));
      pref.putSync('parse_stats', StrategyStore.dump());
      pref.putSync('parse_diag', ParseDiag.dump());
      /* 用同步落盘：异步 flush 在 force-stop / 杀进程时会被打断，主题等设置会丢 */
      pref.flushSync();
    } catch (e) {
      hilog.error(0x0000, 'shiyi', 'save failed %{public}s', JSON.stringify(e));
    }
  }

  static clearHistory(): void {
    AppStore.history = [];
    AppStore.save();
  }

  static removeHistory(link: string): void {
    const idx: number = AppStore.history.indexOf(link);
    if (idx >= 0) {
      AppStore.history.splice(idx, 1);
      AppStore.save();
    }
  }

  static addHistory(link: string): void {
    if (link.length === 0) {
      return;
    }
    const idx: number = AppStore.history.indexOf(link);
    if (idx >= 0) {
      AppStore.history.splice(idx, 1);
    }
    AppStore.history.unshift(link);
    if (AppStore.history.length > 5) {
      AppStore.history = AppStore.history.slice(0, 5);
    }
    AppStore.save();
  }
}
