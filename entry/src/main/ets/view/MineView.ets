import { router, promptAction } from '@kit.ArkUI';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common, bundleManager } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { AppStore } from '../store/AppStore';
import { NativeTool } from '../service/NativeTool';
import { Downloader } from '../service/Downloader';
import { AutoClean } from '../service/AutoClean';
import { ParseDiag } from '../service/ParseDiag';
import { StrategyStore } from '../service/StrategyStore';
import { AccentPal, Fmt, StylePal, Theme } from '../common/Theme';

@Component
export struct MineView {
  /** 当前底部 Tab 序号：切到「我的」（3）时重新统计占用空间，避免删除任务后数字不刷新 */
  @Prop @Watch('onCurTab') curTab: number = 0;
  @State customApi: string = '';
  @State cookieDouyin: string = '';
  @State cookieBilibili: string = '';
  @State cookieCsdn: string = '';
  @State cookieXhs: string = '';
  @State cookieKuaishou: string = '';
  @State cookieWeibo: string = '';
  @State cookieXigua: string = '';
  @State concurrency: number = 2;
  @State noWm: boolean = true;
  @State autoClean: boolean = true;
  @State wifiOnly: boolean = false;
  @State pluginVer: string = '';
  // 概览数据
  @State doneCount: number = 0;
  @State runCount: number = 0;
  @State usedBytes: number = 0;
  @State cacheBytes: number = 0;
  @State outputBytes: number = 0;
  @State cacheFiles: number = 0;
  // 高级通道默认收起，避免一进页面满屏输入框
  @State advOpen: boolean = false;
  /** 高级解析通道默认整块隐藏，连点版本号 7 次才出现 */
  @State advUnlocked: boolean = false;
  @State verTap: number = 0;
  /** Cookie 引导：当前展开“怎么获取”的平台；从失败卡片跳来时高亮的平台 */
  @State guideOpen: string = '';
  @State jumpPlat: string = '';
  private scroller: Scroller = new Scroller();
  /** AGC 标准化隐私声明托管链接：仅作为「关于」页的查看入口，未开通托管服务时为空、入口自动隐藏 */
  @State privacyLinks: privacyManager.AppPrivacyLink[] = [];
  /** 版本号从安装包读取，随 AppScope/app.json5 的 versionName / versionCode 自动变化 */
  @State verName: string = '';
  @State verCode: number = 0;
  onScrollDir: (down: boolean) => void = () => {
  };
  private scrollAcc: number = 0;

  /** 滚动方向累积：内容下滑（手指上滑）收起 Dock，下拉时重新露出；轻微抖动不触发 */
  private reportScroll(dy: number): void {
    this.scrollAcc = this.scrollAcc + dy;
    if (this.scrollAcc > 14) {
      this.scrollAcc = 0;
      this.onScrollDir(true);
    } else if (this.scrollAcc < -14) {
      this.scrollAcc = 0;
      this.onScrollDir(false);
    }
  }


  aboutToAppear(): void {
    const s = AppStore.settings;
    this.customApi = s.customApi;
    this.cookieDouyin = s.cookieDouyin;
    this.cookieBilibili = s.cookieBilibili;
    this.cookieCsdn = s.cookieCsdn;
    this.cookieXhs = s.cookieXhs;
    this.cookieKuaishou = s.cookieKuaishou;
    this.cookieWeibo = s.cookieWeibo;
    this.cookieXigua = s.cookieXigua;
    this.concurrency = s.concurrency;
    this.noWm = s.preferNoWatermark;
    this.autoClean = s.autoClean;
    this.wifiOnly = s.wifiOnly;
    this.pluginVer = NativeTool.version();
    try {
      const bi: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.verName = bi.versionName;
      this.verCode = bi.versionCode;
    } catch (e) {
      this.verName = '';
      this.verCode = 0;
    }
    this.refresh();
    /* 隐私声明统一走 AGC 标准化托管：首启同意弹窗由系统托管服务弹出，应用内不自建隐私弹窗；
       这里只查询托管链接，在「关于」里提供查看入口，保持与系统弹窗内容一致 */
    try {
      const info: privacyManager.AppPrivacyMgmtInfo = privacyManager.getAppPrivacyMgmtInfo();
      const arr: privacyManager.AppPrivacyLink[] = info.privacyInfo;
      this.privacyLinks = arr === undefined || arr === null ? [] : arr;
    } catch (e) {
      // 未开通标准化隐私声明托管服务（如本地调试安装）：不展示入口
      this.privacyLinks = [];
    }
  }

  privacyLabel(lk: privacyManager.AppPrivacyLink): string {
    if (lk.type === privacyManager.AppPrivacyLinkType.USER_AGREEMENT_LINK) {
      const n: string | undefined = lk.name;
      return n !== undefined && n.length > 0 ? n : '用户协议';
    }
    return '隐私政策';
  }

  openPrivacyLink(url: string): void {
    if (url.length === 0) {
      promptAction.showToast({ message: '托管链接为空' });
      return;
    }
    try {
      const ctx: common.UIAbilityContext = this.getUIContext().getHostContext() as common.UIAbilityContext;
      ctx.openLink(url, { appLinkingOnly: false }).catch(() => {
        promptAction.showToast({ message: '打开链接失败' });
      });
    } catch (e) {
      promptAction.showToast({ message: '打开链接失败' });
    }
  }

  /** 切到「我的」时重新统计占用空间：删除任务后切回来数字立即变化 */
  onCurTab(): void {
    if (this.curTab === 3) {
      this.refresh();
      this.consumeJump();
    }
  }

  /** 从解析失败卡片的“去填写 Cookie / 去配置解析接口”跳转过来：定位到对应设置 */
  consumeJump(): void {
    const k: string = AppStore.cookieJump;
    if (k.length === 0) {
      return;
    }
    AppStore.cookieJump = '';
    this.jumpPlat = k;
    if (k === 'custom') {
      this.advUnlocked = true;
      promptAction.showToast({ message: '请在下方填写自建解析接口后点「保存配置」', duration: 3000 });
    } else {
      this.guideOpen = k;
      promptAction.showToast({ message: '已定位到 Cookie 设置，填入后点「保存配置」', duration: 3000 });
    }
    setTimeout(() => {
      this.scroller.scrollEdge(Edge.Bottom);
    }, 350);
  }

  /** 各平台 Cookie 获取步骤 */
  cookieGuide(key: string): string {
    if (key === 'douyin') {
      return '获取步骤：① 用电脑浏览器打开 douyin.com 并登录；② 按 F12 打开开发者工具 →「网络」；③ 刷新页面，点开任一请求，复制请求头 Cookie 中 sessionid= 开头的整段内容；④ 回到本页粘贴并点「保存配置」。也可以在解析失败卡片点「弹出页面登录」，App 会自动保存登录态。';
    }
    if (key === 'xhs') {
      return '获取步骤：① 用电脑浏览器打开 xiaohongshu.com 并登录；② 按 F12 →「网络」→ 刷新页面；③ 点开任一请求，复制 Cookie 中 web_session= 开头的整段内容；④ 回到本页粘贴并点「保存配置」。';
    }
    if (key === 'kuaishou') {
      return '获取步骤：① 用电脑浏览器打开 kuaishou.com 并登录；② 按 F12 →「网络」→ 刷新页面；③ 点开任一请求，复制 Cookie 中带 did= 的整段内容；④ 回到本页粘贴并点「保存配置」。';
    }
    if (key === 'weibo') {
      return '获取步骤：① 用电脑浏览器打开 weibo.com 并登录；② 按 F12 →「网络」→ 刷新页面；③ 点开任一请求，复制 Cookie 中带 SUB= 的整段内容；④ 回到本页粘贴并点「保存配置」。也可以直接在解析失败卡片点「弹出页面登录」，App 会自动保存登录态。';
    }
    if (key === 'xigua') {
      return '获取步骤：① 用电脑浏览器打开 ixigua.com 并登录；② 按 F12 →「网络」→ 刷新页面；③ 点开任一请求，复制 Cookie 中带 sessionid= 或 sid_tt= 的整段内容；④ 回到本页粘贴并点「保存配置」。也可以直接在解析失败卡片点「弹出页面登录」，App 会自动保存登录态。';
    }
    if (key === 'bilibili') {
      return '获取步骤：① 用电脑浏览器打开 bilibili.com 并登录；② 按 F12 →「网络」→ 刷新页面；③ 点开任一请求，复制 Cookie 中带 SESSDATA= 的整段内容；④ 回到本页粘贴并点「保存配置」。';
    }
    if (key === 'csdn') {
      return '获取步骤：① 用电脑浏览器打开 csdn.net 并登录；② 按 F12 →「应用 / 存储」→ Cookie；③ 找到 UserToken= 的值复制（可整段粘贴）；④ 回到本页粘贴并点「保存配置」。';
    }
    return '自建解析接口：填入你自己的解析服务地址（返回视频直链 JSON），留空则使用内置解析通道。';
  }

  private jumpBorder(key: string): number {
    return this.jumpPlat === key ? 1.5 : 0;
  }

  /** 本地策略评分摘要：只展示平台与各策略得分，上传/保存均在本机 */
  private strategyDetail(): string {
    const keys: string[] = ['douyin', 'xhs', 'kuaishou', 'weibo', 'xigua', 'bilibili', 'youtube',
      'toutiao', 'twitter', 'tumblr', 'csdn', 'acfun'];
    const names: string[] = ['抖音', '小红书', '快手', '微博', '西瓜', 'B站', 'YouTube',
      '头条', '推特', 'Tumblr', 'CSDN', 'AcFun'];
    const lines: string[] = StrategyStore.detailLines(keys, names);
    if (lines.length === 0) {
      return '暂无策略记录：解析几次后会自动按成功率调整尝试顺序';
    }
    return '已学习 ' + StrategyStore.totalAttempts() + ' 次 · 按本地成功率自动排序（成功 +2 / 失败 -1）\n' + lines.join('\n');
  }

  refresh(): void {
    let done: number = 0;
    let run: number = 0;
    for (const t of AppStore.tasks) {
      if (t.status === 'done') {
        done++;
      } else if (t.status === 'waiting' || t.status === 'downloading') {
        run++;
      }
    }
    this.doneCount = done;
    this.runCount = run;
    this.usedBytes = this.dirSize(AppStore.downloadDir()) + this.dirSize(AppStore.outputDir());
    this.outputBytes = this.dirSize(AppStore.outputDir());
    this.cacheFiles = this.orphanCache().length;
    this.cacheBytes = this.orphanCacheBytes();
  }

  orphanCache(): string[] {
    return AutoClean.orphanCache();
  }

  orphanCacheBytes(): number {
    return AutoClean.orphanCacheBytes();
  }

  confirmClearCache(): void {
    const n: number = this.cacheFiles;
    const bytes: number = this.cacheBytes;
    if (n === 0) {
      promptAction.showToast({ message: '没有可清理的下载缓存' });
      return;
    }
    AlertDialog.show({
      title: '清理下载缓存？',
      message: '将删除 ' + n + ' 个未使用的分片/临时缓存，合计 ' + Fmt.size(bytes) + '，不影响任务列表。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清理',
        fontColor: Theme.red,
        action: () => {
          const files: string[] = this.orphanCache();
          let done: number = 0;
          for (let i = 0; i < files.length; i++) {
            try {
              fs.unlinkSync(files[i]);
              done++;
            } catch (e) {
              // skip
            }
          }
          this.refresh();
          promptAction.showToast({ message: done > 0 ? '已清理 ' + done + ' 个缓存，释放 ' + Fmt.size(bytes) : '清理失败' });
        }
      }
    });
  }

  /** 递归删除目录内文件并返回释放字节数（保留目录本身） */
  wipeDir(dir: string): number {
    let freed: number = 0;
    try {
      if (!fs.accessSync(dir)) {
        return 0;
      }
      const names: string[] = fs.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        const p: string = dir + '/' + names[i];
        try {
          const st: fs.Stat = fs.statSync(p);
          if (st.isDirectory()) {
            freed += this.wipeDir(p);
            try {
              fs.rmdirSync(p);
            } catch (e) {
              // skip
            }
          } else {
            const sz: number = st.size;
            fs.unlinkSync(p);
            freed += sz;
          }
        } catch (e) {
          // skip single file
        }
      }
    } catch (e) {
      // 目录不可读按 0 处理
    }
    return freed;
  }

  confirmClearOutputs(): void {
    const bytes: number = this.outputBytes;
    if (bytes <= 0) {
      promptAction.showToast({ message: '没有历史导出可清理' });
      return;
    }
    AlertDialog.show({
      title: '清理历史导出？',
      message: '将删除 outputs 下的全部导出成片与素材副本，合计 ' + Fmt.size(bytes) + '，删除后无法恢复；已下载任务不受影响。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清理',
        fontColor: Theme.red,
        action: () => {
          /* 清理后任务上的成片路径失效，一并清掉 */
          for (let i = 0; i < AppStore.tasks.length; i++) {
            AppStore.tasks[i].outPaths = [];
          }
          AppStore.save();
          const freed: number = this.wipeDir(AppStore.outputDir());
          this.refresh();
          promptAction.showToast({ message: '已清理历史导出，释放 ' + Fmt.size(freed) });
        }
      }
    });
  }

  private dirSize(path: string): number {
    if (path.length === 0) {
      return 0;
    }
    try {
      if (!fs.accessSync(path)) {
        return 0;
      }
    } catch (e) {
      return 0;
    }
    let total: number = 0;
    try {
      const names: string[] = fs.listFileSync(path);
      for (const n of names) {
        const p: string = path + '/' + n;
        try {
          const st: fs.Stat = fs.statSync(p);
          if (st.isDirectory()) {
            total += this.dirSize(p);
          } else {
            total += st.size;
          }
        } catch (e) {
          // 单个文件读不到就跳过，不影响整体估算
        }
      }
    } catch (e) {
      // 目录不可读按 0 处理
    }
    return total;
  }

  persist(): void {
    const s = AppStore.settings;
    s.customApi = this.customApi.trim();
    s.cookieDouyin = this.cookieDouyin.trim();
    s.cookieBilibili = this.cookieBilibili.trim();
    s.cookieCsdn = this.cookieCsdn.trim();
    s.cookieXhs = this.cookieXhs.trim();
    s.cookieKuaishou = this.cookieKuaishou.trim();
    s.cookieWeibo = this.cookieWeibo.trim();
    s.cookieXigua = this.cookieXigua.trim();
    s.concurrency = this.concurrency;
    s.preferNoWatermark = this.noWm;
    AppStore.save();
  }

  @Builder
  sect(title: string, note: string) {
    Column({ space: 3 }) {
      Text(title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(Theme.sub)
      if (note.length > 0) {
        Text(note).fontSize(10).fontColor(Theme.dim)
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 2, top: 14, bottom: 4 })
  }

  @Builder
  rowItem(label: string, value: string, onTap: () => void) {
    Row() {
      Text(label).fontSize(13).fontColor(Theme.text)
      Blank()
      Text(value).fontSize(11).fontColor(Theme.sub).maxLines(1)
      Text('›').fontSize(15).fontColor(Theme.dim2).margin({ left: 6 })
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 14 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
    .onClick(() => {
      onTap();
    })
  }

  @Builder
  switchRow(label: string, on: boolean, onChange: (v: boolean) => void) {
    Row() {
      Text(label).fontSize(13).fontColor(Theme.text)
      Blank()
      Toggle({ type: ToggleType.Switch, isOn: on })
        .selectedColor(Theme.accent)
        .onChange((v: boolean) => {
          onChange(v);
        })
    }
    .width('100%')
    .height(52)
    .padding({ left: 16, right: 12 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
  }

  @Builder
  fieldRow(label: string, hint: string, value: string, onInput: (v: string) => void) {
    Column({ space: 6 }) {
      Text(label).fontSize(11).fontColor(Theme.sub).width('100%')
      TextInput({ placeholder: hint, text: value })
        .placeholderColor(Theme.dim2)
        .fontColor(Theme.text)
        .fontSize(12)
        .backgroundColor(Theme.sunken)
        .borderRadius(8)
        .height(38)
        .onChange((v: string) => {
          onInput(v);
        })
        .onSubmit(() => {
          this.persist();
        })
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
  }

  @Builder
  cookieRow(key: string, label: string, hint: string, value: string, onInput: (v: string) => void) {
    Column({ space: 6 }) {
      Row() {
        Text(label).fontSize(11).fontColor(Theme.sub)
        Blank()
        Text(this.guideOpen === key ? '收起说明' : '怎么获取')
          .fontSize(10.5)
          .fontColor(Theme.accent)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .onClick(() => {
            this.guideOpen = this.guideOpen === key ? '' : key;
          })
      }
      .width('100%')
      TextInput({ placeholder: hint, text: value })
        .placeholderColor(Theme.dim2)
        .fontColor(Theme.text)
        .fontSize(12)
        .backgroundColor(Theme.sunken)
        .borderRadius(8)
        .height(38)
        .onChange((v: string) => {
          onInput(v);
        })
        .onSubmit(() => {
          this.persist();
        })
      if (this.guideOpen === key) {
        Text(this.cookieGuide(key))
          .fontSize(10.5)
          .lineHeight(16)
          .fontColor(Theme.sub)
          .width('100%')
          .padding(10)
          .backgroundColor(Theme.sunken)
          .borderRadius(8)
      }
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 10, bottom: 10 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
    .border({ width: this.jumpBorder(key), color: Theme.accent })
  }

  @Builder
  statBlock(label: string, value: string, accent: string) {
    Column({ space: 4 }) {
      Text(value)
        .fontSize(19)
        .fontWeight(FontWeight.Medium)
        .fontColor(accent)
        .maxLines(1)
      Text(label).fontSize(10).fontColor(Theme.dim)
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  // 顶部概览：这台设备的工作台状态，不做账号中心
  @Builder
  hero() {
    Column({ space: 0 }) {
      Row() {
        Row({ space: 10 }) {
          Image($r('app.media.app_icon'))
            .width(36)
            .height(36)
            .objectFit(ImageFit.Cover)
            .borderRadius(9)
          Column({ space: 3 }) {
            Text('映刻').fontSize(19).fontWeight(FontWeight.Bold).fontColor(Theme.text)
            Text('本机工作台 · 鸿蒙原生').fontSize(10).fontColor(Theme.dim)
          }
          .alignItems(HorizontalAlign.Start)
        }
        .alignItems(VerticalAlign.Center)

        Blank()

        Text('v' + this.verName)
          .fontSize(10)
          .fontColor(Theme.sub)
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor(Theme.card2)
          .borderRadius(10)
      }
      .width('100%')
      .onClick(() => {
        this.tapVersion();
      })

      Row() {
        this.statBlock('成品', '' + this.doneCount, Theme.text)
        this.statBlock('进行中', '' + this.runCount, this.runCount > 0 ? Theme.accent2 : Theme.text)
        this.statBlock('占用空间', Fmt.size(this.usedBytes), Theme.text)
      }
      .width('100%')
      .margin({ top: 16 })

      Divider().color(Theme.line).margin({ top: 14, bottom: 10 })

      Row() {
        Circle().width(6).height(6).fill(Theme.green)
        Text('只在本机处理，不上传任何作品内容')
          .fontSize(10.5)
          .fontColor(Theme.dim)
          .margin({ left: 6 })
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Theme.card)
    .borderRadius(16)
    .onClick(() => {
      this.refresh();
    })
  }

  @Builder
  segBar() {
    Row({ space: 3 }) {
      ForEach([1, 2, 3, 4], (n: number) => {
        Text('' + n)
          .fontSize(12)
          .fontWeight(this.concurrency === n ? FontWeight.Medium : FontWeight.Normal)
          .fontColor(this.concurrency === n ? '#FFFFFF' : Theme.sub)
          .textAlign(TextAlign.Center)
          .height(30)
          .layoutWeight(1)
          .borderRadius(7)
          .backgroundColor(this.concurrency === n ? Theme.accent : Color.Transparent)
          .onClick(() => {
            this.concurrency = n;
            AppStore.settings.concurrency = n;
            AppStore.save();
            Downloader.pump();
          })
      }, (n: number) => '' + n)
    }
    .padding(3)
    .backgroundColor(Theme.sunken)
    .borderRadius(10)
  }

  /** 风格：整套配色（底色/卡片/文字/强调色）切换 */
  @Builder
  stylePick() {
    Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.SpaceBetween }) {
      ForEach(Theme.styles, (s: StylePal) => {
        Column({ space: 9 }) {
          Stack({ alignContent: Alignment.BottomEnd }) {
            Column({ space: 5 }) {
              Row().width(24).height(4).borderRadius(2).backgroundColor(s.text).opacity(0.85)
              Row().width(46).height(4).borderRadius(2).backgroundColor(s.text).opacity(0.25)
              Row()
                .width('100%')
                .height(16)
                .borderRadius(4)
                .backgroundColor(s.fixedAccent.length > 0 ? s.fixedAccent : Theme.palettes[0].main)
            }
            .width('100%')
            .padding(9)
            .backgroundColor(s.card)
            .borderRadius(8)
            .border({ width: 1, color: s.line })
          }
          .width('100%')
          .height(64)
          .padding(8)
          .backgroundColor(s.bg)
          .borderRadius(10)
          .border({ width: Theme.styleKey() === s.id ? 1.6 : 1, color: Theme.styleKey() === s.id ? Theme.accent : s.line2 })

          Column({ space: 2 }) {
            Text(s.name)
              .fontSize(11.5)
              .fontWeight(Theme.styleKey() === s.id ? FontWeight.Medium : FontWeight.Normal)
              .fontColor(Theme.styleKey() === s.id ? Theme.text : Theme.sub)
            Text(s.desc)
              .fontSize(9)
              .fontColor(Theme.dim)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .alignItems(HorizontalAlign.Center)
          .width('100%')
        }
        /* 四套风格两列铺开，避免挤在一行里文字被压没 */
        .width('48%')
        .margin({ bottom: 10 })
        .onClick(() => {
          this.pickStyle(s.id);
        })
      }, (s: StylePal) => s.id)
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 14, bottom: 12 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
  }

  pickStyle(id: string): void {
    if (Theme.styleKey() === id) {
      return;
    }
    AppStorage.setOrCreate<string>('styleKey', id);
    AppStore.settings.styleKey = id;
    AppStore.save();
    promptAction.showToast({ message: '风格已切换：' + Theme.style().name });
    router.replaceUrl({
      url: 'pages/Index'
    });
  }

  /** 外观：四套主色，只换主色不动深色底 */
  @Builder
  themePick() {
    Row({ space: 10 }) {
      ForEach(Theme.palettes, (p: AccentPal) => {
        Column({ space: 7 }) {
          Stack() {
            Circle().width(34).height(34).fill(p.main)
              .opacity(Theme.accentKey() === p.id ? 1 : 0.62)
            Text(Theme.accentKey() === p.id ? '✓' : '')
              .fontSize(13)
              .fontColor('#FFFFFF')
          }
          .width(34)
          .height(34)
          Text(p.name)
            .fontSize(10)
            .fontColor(Theme.accentKey() === p.id ? Theme.text : Theme.dim)
        }
        .layoutWeight(1)
        .onClick(() => {
          this.pickTheme(p.id);
        })
      }, (p: AccentPal) => p.id)
    }
    .width('100%')
    .padding({ left: 6, right: 6, top: 16, bottom: 14 })
    .backgroundColor(Theme.card)
    .borderRadius(12)
    /* 固定主色的风格下，主色选择置灰，避免看起来可选却点不动 */
    .opacity(Theme.accentLocked() ? 0.4 : 1)
  }

  tapVersion(): void {
    if (this.advUnlocked) {
      return;
    }
    this.verTap++;
    if (this.verTap >= 7) {
      this.advUnlocked = true;
      promptAction.showToast({ message: '高级通道已开启，向下滑动查看' });
    } else if (this.verTap >= 3) {
      promptAction.showToast({ message: '再点 ' + (7 - this.verTap) + ' 次开启高级通道' });
    }
  }

  pickTheme(id: string): void {
    if (Theme.accentLocked()) {
      promptAction.showToast({ message: '当前风格固定主色，切回深蓝夜后可换' });
      return;
    }
    if (Theme.accentKey() === id) {
      return;
    }
    AppStorage.setOrCreate<string>('accentKey', id);
    AppStore.settings.themeKey = id;
    AppStore.save();
    promptAction.showToast({ message: '主色已切换：' + Theme.pal().name });
    // 重建页面以让所有页面重新取色（静态色值变化不会自动触发重绘）
    router.replaceUrl({
      url: 'pages/Index'
    });
  }

  build() {
    Scroll(this.scroller) {
      Column({ space: 8 }) {
        // 页头：与「任务 / 工具」页保持同一居中标题样式
        Row() {
          Text('').width(40)
          Blank()
          Text('我的').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.text)
          Blank()
          Text('').width(40)
        }
        .width('100%')
        .height(44)
        .padding({ top: 6 })

        this.hero()

        // 外观
        this.sect('外观', '风格决定底色与描边，主色只在深色风格下可换')
        this.stylePick()
        if (!Theme.accentLocked()) {
          this.themePick()
        }

        // 下载
        this.sect('下载', '清晰度跟随源片，可在解析页切换')
        this.switchRow('仅 Wi-Fi 下载', this.wifiOnly, (v: boolean) => {
          this.wifiOnly = v;
          AppStore.settings.wifiOnly = v;
          AppStore.save();
          promptAction.showToast({ message: v ? '已开启：蜂窝网络下暂停下载' : '已允许蜂窝下载' });
          Downloader.pump();
        })
        Column({ space: 8 }) {
          Row() {
            Text('同时下载数').fontSize(13).fontColor(Theme.text)
            Blank()
            Text(this.concurrency + ' 个任务并行').fontSize(11).fontColor(Theme.sub)
          }
          .width('100%')
          this.segBar()
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 14, bottom: 14 })
        .backgroundColor(Theme.card)
        .borderRadius(12)
        this.switchRow('优先无水印直链', this.noWm, (v: boolean) => {
          this.noWm = v;
          AppStore.settings.preferNoWatermark = v;
          AppStore.save();
        })

        // 存储
        this.sect('存储', '下载与成品都在应用沙箱')
        this.rowItem('已用空间', Fmt.size(this.usedBytes), () => {
          this.refresh();
          promptAction.showToast({ message: '沙箱 downloads / outputs 合计 ' + Fmt.size(this.usedBytes) });
        })
        this.rowItem('清理下载缓存', Fmt.size(this.cacheBytes), () => {
          this.confirmClearCache();
        })
        this.rowItem('清理历史导出', Fmt.size(this.outputBytes), () => {
          this.confirmClearOutputs();
        })
        Column() {
          this.switchRow('自动清理过期导出（保留 7 天）', this.autoClean, (v: boolean) => {
            this.autoClean = v;
            AppStore.settings.autoClean = v;
            AppStore.save();
            if (v) {
              const r = AutoClean.runOnStart();
              this.refresh();
              if (r.removed > 0) {
                promptAction.showToast({ message: '已清理 ' + r.removed + ' 个过期文件，释放 ' + Fmt.size(r.freed) });
              }
            }
          })
          Text('启动时自动清掉未使用的下载缓存，并删除 7 天前的历史导出')
            .fontSize(10).fontColor(Theme.dim)
            .width('100%')
            .padding({ left: 4, top: 6 })
        }
        .width('100%')
        .margin({ bottom: 8 })
        this.rowItem('解析记录', AppStore.history.length + ' 条', () => {
          if (AppStore.history.length === 0) {
            promptAction.showToast({ message: '还没有解析记录' });
            return;
          }
          AppStore.history = [];
          AppStore.save();
          promptAction.showToast({ message: '已清理解析记录' });
        })
        this.rowItem('解析自动优化', '查看', () => {
          const msg: string = this.strategyDetail();
          promptAction.showToast({ message: msg, duration: 5000 });
        })
        this.rowItem('解析诊断记录', '最近 30 次', () => {
          const ls: string[] = ParseDiag.lines(8);
          const msg: string = ls.length === 0 ? '暂无诊断记录：解析一条链接后这里会显示各策略耗时与原因'
            : ls.join('\n');
          AlertDialog.show({
            title: '最近解析诊断',
            message: msg,
            autoCancel: true,
            alignment: DialogAlignment.Center,
            confirm: {
              value: '知道了',
              action: () => {
              }
            }
          });
        })

        // 登录 Cookie：可选配置，解析提示需要登录时再填
        this.sect('登录 Cookie（可选）', '默认留空即可；解析提示需要登录或 Cookie 失效时，按「怎么获取」填入后保存')
        Column({ space: 8 }) {
          this.cookieRow('douyin', '短视频平台 A Cookie（抖音）', 'sessionid=...', this.cookieDouyin, (v: string) => {
            this.cookieDouyin = v;
            this.jumpPlat = '';
          })
          this.cookieRow('xhs', '图文平台 Cookie（小红书）', 'web_session=...', this.cookieXhs, (v: string) => {
            this.cookieXhs = v;
            this.jumpPlat = '';
          })
          this.cookieRow('kuaishou', '短视频平台 B Cookie（快手）', 'did=...', this.cookieKuaishou, (v: string) => {
            this.cookieKuaishou = v;
            this.jumpPlat = '';
          })
          this.cookieRow('weibo', '社交平台 Cookie（微博）', 'SUB=...', this.cookieWeibo, (v: string) => {
            this.cookieWeibo = v;
            this.jumpPlat = '';
          })
          this.cookieRow('xigua', '中视频平台 Cookie（西瓜）', 'sessionid=...', this.cookieXigua, (v: string) => {
            this.cookieXigua = v;
            this.jumpPlat = '';
          })
          this.cookieRow('bilibili', '中长视频平台 Cookie（B 站）', 'SESSDATA=...', this.cookieBilibili, (v: string) => {
            this.cookieBilibili = v;
            this.jumpPlat = '';
          })
          this.cookieRow('csdn', 'CSDN Cookie', 'UserToken=...', this.cookieCsdn, (v: string) => {
            this.cookieCsdn = v;
            this.jumpPlat = '';
          })
          Text('保存配置')
            .width('100%')
            .height(42)
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.onAccent)
            .textAlign(TextAlign.Center)
            .backgroundColor(Theme.solid)
            .borderRadius(21)
            .onClick(() => {
              this.persist();
              promptAction.showToast({ message: '已保存 Cookie 配置' });
            })
        }
        .width('100%')

        // 高级通道：默认整块隐藏，连点右上角版本号 7 次开启
        if (this.advUnlocked) {
          Column({ space: 8 }) {
            Row() {
              Text('自建解析接口').fontSize(11).fontColor(Theme.sub)
              Blank()
              Text(this.guideOpen === 'custom' ? '收起说明' : '怎么获取')
                .fontSize(10.5)
                .fontColor(Theme.accent)
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.guideOpen = this.guideOpen === 'custom' ? '' : 'custom';
                })
            }
            .width('100%')
            .padding({ left: 14, right: 14, top: 10 })
            this.fieldRow('自建解析接口', 'https://your-server/api/parse', this.customApi, (v: string) => {
              this.customApi = v;
            })
            if (this.guideOpen === 'custom') {
              Text(this.cookieGuide('custom'))
                .fontSize(10.5)
                .lineHeight(16)
                .fontColor(Theme.sub)
                .width('100%')
                .padding(10)
                .backgroundColor(Theme.sunken)
                .borderRadius(8)
            }
            Text('保存配置')
              .width('100%')
              .height(42)
              .fontSize(12.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.onAccent)
              .textAlign(TextAlign.Center)
              .backgroundColor(Theme.solid)
              .borderRadius(21)
              .onClick(() => {
                this.persist();
                promptAction.showToast({ message: '已保存' });
              })
          }
          .width('100%')
        }

        // 关于
        this.sect('关于', '')
        this.rowItem('版本', this.verName + ' (' + this.verCode + ')', () => {
          this.tapVersion();
        })
        this.rowItem('原生媒体引擎', this.pluginVer, () => {
          promptAction.showToast({ message: this.pluginVer });
        })
        // 托管隐私声明/用户协议入口：链接由 AGC 标准化托管服务下发，与应用首启系统弹窗内容一致
        ForEach(this.privacyLinks, (lk: privacyManager.AppPrivacyLink) => {
          this.rowItem(this.privacyLabel(lk), '查看', () => {
            this.openPrivacyLink(lk.url);
          })
        }, (lk: privacyManager.AppPrivacyLink) => lk.url)

        // 免责声明
        Column({ space: 6 }) {
          Text('免责声明').fontSize(11).fontColor(Theme.amber).width('100%')
          Text('本应用仅提供链接解析与本地视频处理工具，不存储、不上传任何作品内容。请仅用于个人备份与学习，遵守各平台服务条款与著作权规定。')
            .fontSize(10)
            .fontColor(Theme.dim)
            .lineHeight(16)
            .width('100%')
        }
        .width('100%')
        .padding(14)
        .backgroundColor(Theme.sunken)
        .borderRadius(12)
        .margin({ top: 10 })

        Text('映刻 ' + this.verName + ' · build ' + this.verCode)
          .fontSize(10)
          .fontColor('#4A4A55')
          .width('100%')
          .textAlign(TextAlign.Center)
          .margin({ top: 10 })

        Blank().height(128)
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .align(Alignment.TopStart)
    .scrollBar(BarState.Off)
    .onDidScroll((xOffset: number, yOffset: number, scrollState: ScrollState) => {
      /* Scroll 组件的 onDidScroll 是 (xOffset, yOffset, scrollState)，纵向取 yOffset */
      this.reportScroll(yOffset);
    })
    .onScrollStop(() => {
      this.scrollAcc = 0;
    })
    /* 切回「我的」页整页重新可见时重算占用：删除任务后数字立即刷新 */
    .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean) => {
      if (isVisible) {
        this.refresh();
        this.consumeJump();
      }
    })
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.bg)
  }
}
