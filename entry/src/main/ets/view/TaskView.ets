import { promptAction, router } from '@kit.ArkUI';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { TaskItem, cloneTask } from '../model/Types';
import { AppStore } from '../store/AppStore';
import { Downloader } from '../service/Downloader';
import { Exporter } from '../service/Exporter';
import { Theme, Fmt, PlatformStyle, IconColor } from '../common/Theme';

@Component
export struct TaskView {
  @State tasks: TaskItem[] = [];
  /** 0=进行中 1=已完成 */
  @State tab: number = 0;
  /** 沙箱里已导入过的本地素材，空态时可直接点开再剪 */
  @State locals: string[] = [];
  /** 左滑「编辑」→ 带着成品跳到工具页剪辑 */
  onEdit: (path: string, name: string) => void = () => {
  };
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
    this.tasks = AppStore.tasks.slice(0);
    this.scanLocals();
    Downloader.onChange = (list: TaskItem[]) => {
      this.tasks = list.map((x: TaskItem) => cloneTask(x));
    };
    Downloader.pump();
  }

  aboutToDisappear(): void {
    Downloader.onChange = null;
  }

  percent(t: TaskItem): number {
    if (t.segTotal > 0 && t.status !== 'done') {
      return Math.min(100, Math.floor(t.segDone * 100 / t.segTotal));
    }
    if (t.totalBytes <= 0) {
      return t.status === 'done' ? 100 : 0;
    }
    return Math.min(100, Math.floor(t.downloadedBytes * 100 / t.totalBytes));
  }

  statusText(t: TaskItem): string {
    if (t.status === 'waiting') {
      return '等待中';
    }
    if (t.status === 'downloading') {
      return (t.stage.length > 0 ? t.stage + ' ' : '下载中 ') + this.percent(t) + '%';
    }
    if (t.status === 'muxing') {
      return t.stage.length > 0 ? t.stage : '合流中';
    }
    if (t.status === 'paused') {
      return '已暂停';
    }
    if (t.status === 'done') {
      return '已完成';
    }
    return '失败';
  }

  statusColor(t: TaskItem): string {
    if (t.status === 'done') {
      return Theme.green;
    }
    if (t.status === 'failed') {
      return Theme.red;
    }
    if (t.status === 'paused') {
      return Theme.amber;
    }
    return Theme.accent;
  }

  /** 图片任务：新版本看 kind，老版本 cloneTask 已按地址兜底识别 */
  isImage(t: TaskItem): boolean {
    return t.kind === 'image';
  }

  taskKindLabel(t: TaskItem): string {
    if (this.isImage(t)) {
      return '图片';
    }
    return this.platformLabel(t.platform);
  }

  /** 卡片上的平台徽标只写内容类别，不出现平台名 */
  platformLabel(p: string): string {
    if (p === 'youtube') {
      return '长视频';
    }
    if (p === 'douyin' || p === 'kuaishou') {
      return '短视频';
    }
    if (p === 'xhs') {
      return '图文';
    }
    if (p === 'bilibili') {
      return '中长视频';
    }
    if (p === 'weibo' || p === 'twitter' || p === 'tumblr') {
      return '社交';
    }
    if (p === 'csdn') {
      return '课程';
    }
    return '视频';
  }

  platformMark(p: string): string {
    if (p === 'douyin') {
      return '抖';
    }
    if (p === 'xhs') {
      return '书';
    }
    if (p === 'bilibili') {
      return 'B';
    }
    if (p === 'youtube') {
      return 'Y';
    }
    if (p === 'kuaishou') {
      return '快';
    }
    if (p === 'weibo') {
      return '微';
    }
    if (p === 'twitter') {
      return 'X';
    }
    if (p === 'tumblr') {
      return 'T';
    }
    if (p === 'csdn') {
      return '课';
    }
    return '视';
  }

  /** 有没有还能被「全部暂停」的任务 */
  hasActive(): boolean {
    for (let i = 0; i < this.tasks.length; i++) {
      const st: string = this.tasks[i].status;
      if (st === 'downloading' || st === 'waiting') {
        return true;
      }
    }
    return false;
  }

  pauseAll(): void {
    let n: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (t.status === 'downloading' || t.status === 'waiting') {
        Downloader.pause(t);
        n++;
      }
    }
    promptAction.showToast({ message: n > 0 ? '已暂停 ' + n + ' 个任务' : '没有正在下载的任务' });
  }

  resumeAll(): void {
    let n: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (t.status === 'paused' || t.status === 'failed') {
        Downloader.resume(t);
        n++;
      }
    }
    promptAction.showToast({ message: n > 0 ? '已继续 ' + n + ' 个任务' : '没有可继续的任务' });
  }

  barHeight(t: TaskItem): number {
    return t.status === 'done' ? 4 : 6;
  }

  barColor(t: TaskItem): string {
    return t.status === 'done' ? Theme.green : this.statusColor(t);
  }

  /** 单条删除前确认：会连本地文件一起删，删了找不回 */
  confirmRemove(t: TaskItem): void {
    const hasFile: boolean = t.filePath.length > 0 && t.downloadedBytes > 0;
    const msg: string = hasFile
      ? '会同时删掉本机已下载的文件（' + Fmt.size(t.downloadedBytes) + '），删除后无法恢复。'
      : '这条任务还没下完，删除会丢掉已下的部分。';
    AlertDialog.show({
      title: '删除这条任务？',
      message: msg,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: Theme.red,
        action: () => {
          Downloader.remove(t);
        }
      }
    });
  }

  /** 清理已完成前确认：条数 + 合计体积一次说清 */
  confirmClear(): void {
    let n: number = 0;
    let bytes: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (t.status !== 'waiting' && t.status !== 'downloading' && t.status !== 'paused') {
        n++;
        bytes += t.downloadedBytes;
      }
    }
    if (n === 0) {
      promptAction.showToast({ message: '没有已完成的任务' });
      return;
    }
    AlertDialog.show({
      title: '清理 ' + n + ' 条已完成任务？',
      message: '会连同本地文件一起删除，合计 ' + Fmt.size(bytes) + '，删除后无法恢复。',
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
          Downloader.clearFinished();
        }
      }
    });
  }

  /** 扫 outputDir 下导入过的素材，最多列 6 个最近的 */
  scanLocals(): void {
    const dir: string = AppStore.outputDir();
    const out: string[] = [];
    try {
      if (!fs.accessSync(dir)) {
        this.locals = [];
        return;
      }
      const names: string[] = fs.listFileSync(dir);
      for (let i = names.length - 1; i >= 0 && out.length < 6; i--) {
        const n: string = names[i];
        if (n.indexOf('src_') === 0 && n.toLowerCase().endsWith('.mp4')) {
          out.push(dir + '/' + n);
        }
      }
    } catch (e) {
      // 读不到就当没有
    }
    this.locals = out;
  }

  /** 没有任务时也能直接剪本地视频：选片 → 拷进沙箱 → 进编辑页 */
  async pickLocalEdit(): Promise<void> {
    try {
      const ctx = AppStore.context;
      if (ctx === null) {
        return;
      }
      const dp: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
      const opt: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
      opt.maxSelectNumber = 1;
      opt.fileSuffixFilters = ['.mp4', '.mov', '.m4v', '.mkv', '.ts'];
      const uris: string[] = await dp.select(opt);
      if (uris.length === 0) {
        return;
      }
      const name: string = uris[0].substring(uris[0].lastIndexOf('/') + 1);
      const dir: string = AppStore.outputDir();
      try {
        if (!fs.accessSync(dir)) {
          fs.mkdirSync(dir, true);
        }
      } catch (e) {
        // ignore
      }
      const dst: string = dir + '/src_' + Date.now() + '.mp4';
      const local: string = await Exporter.importTo(uris[0], dst);
      if (local.length > 0) {
        this.scanLocals();
        router.pushUrl({ url: 'pages/Editor', params: { path: local, name: name } });
      } else {
        promptAction.showToast({ message: '读取视频失败' });
      }
    } catch (e) {
      promptAction.showToast({ message: '选择文件失败' });
    }
  }

  /** 导出前选去处：图库或文件 */
  exportTask(t: TaskItem): void {
    if (t.status !== 'done') {
      promptAction.showToast({ message: '还没下载完成' });
      return;
    }
    AlertDialog.show({
      title: '导出到哪里？',
      message: this.isImage(t) ? '保存到系统图库，或另存为文件。' : '保存到系统图库，或另存为文件。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '保存到图库',
        action: () => {
          this.exportToAlbum(t);
        }
      },
      secondaryButton: {
        value: '另存为文件',
        action: () => {
          this.exportToFile(t);
        }
      }
    });
  }

  /** 保存到系统图库（图片/视频） */
  async exportToAlbum(t: TaskItem): Promise<void> {
    if (t.filePath.length === 0) {
      promptAction.showToast({ message: '找不到本地成品文件' });
      return;
    }
    try {
      if (!fs.accessSync(t.filePath)) {
        promptAction.showToast({ message: '成品文件已不在本机' });
        return;
      }
    } catch (e) {
      promptAction.showToast({ message: '成品文件已不在本机' });
      return;
    }
    try {
      const rawName: string = t.fileName.length > 0 ? t.fileName : ('yingke_' + Date.now());
      let ext: string = 'jpg';
      let base: string = rawName;
      const dot: number = rawName.lastIndexOf('.');
      if (dot > 0) {
        base = rawName.substring(0, dot);
        ext = rawName.substring(dot + 1).toLowerCase();
      }
      // 旧版图片任务文件名被错误存成 .mp4，实际内容是图片，按 jpg 写入图库
      if (this.isImage(t) && (ext.length === 0 || ext === 'mp4' || ext === 'm4v')) {
        ext = 'jpg';
      }
      if (!this.isImage(t) && (ext.length === 0 || ext === 'image')) {
        ext = 'mp4';
      }
      const ok: number = await Exporter.saveToAlbum(t.filePath, base, ext, this.isImage(t) ? 'image' : 'video');
      if (ok > 0) {
        promptAction.showToast({ message: '已保存到图库' });
      }
    } catch (e) {
      const er = e as Error;
      promptAction.showToast({ message: '保存失败：' + (er.message !== undefined ? er.message : '未知错误') });
    }
  }

  /** 另存为文件（系统保存对话框） */
  async exportToFile(t: TaskItem): Promise<void> {
    try {
      const uri: string = await Exporter.saveAs(t.filePath, t.fileName);
      if (uri.length > 0) {
        promptAction.showToast({ message: '已导出到所选位置' });
      }
    } catch (e) {
      promptAction.showToast({ message: '导出失败：' + JSON.stringify(e) });
    }
  }

  /** 左滑「编辑」：成品直接带去工具页剪辑，不用再选一次文件 */
  editTask(t: TaskItem): void {
    if (this.isImage(t)) {
      promptAction.showToast({ message: '图片不支持剪辑' });
      return;
    }
    if (t.status !== 'done') {
      promptAction.showToast({ message: '还没下载完成，成品出来后再编辑' });
      return;
    }
    if (t.filePath.length === 0) {
      promptAction.showToast({ message: '找不到本地成品文件' });
      return;
    }
    try {
      if (!fs.accessSync(t.filePath)) {
        promptAction.showToast({ message: '成品文件已不在本机' });
        return;
      }
    } catch (e) {
      promptAction.showToast({ message: '成品文件已不在本机' });
      return;
    }
    const name: string = t.fileName.length > 0 ? t.fileName : (t.title + '.mp4');
    router.pushUrl({ url: 'pages/Editor', params: { path: t.filePath, name: name, taskId: t.id } });
  }

  /** 查看图片：成品直接进图片查看页 */
  viewTask(t: TaskItem): void {
    if (t.status !== 'done') {
      promptAction.showToast({ message: '还没下载完成，成品出来后再查看' });
      return;
    }
    if (t.filePath.length === 0) {
      promptAction.showToast({ message: '找不到本地成品文件' });
      return;
    }
    try {
      if (!fs.accessSync(t.filePath)) {
        promptAction.showToast({ message: '成品文件已不在本机' });
        return;
      }
    } catch (e) {
      promptAction.showToast({ message: '成品文件已不在本机' });
      return;
    }
    router.pushUrl({ url: 'pages/ImageViewer', params: { path: t.filePath, title: t.title } });
  }

  /** 预览播放：成品直接进播放页看一遍 */
  playTask(t: TaskItem): void {
    if (this.isImage(t)) {
      this.viewTask(t);
      return;
    }
    if (t.status !== 'done') {
      promptAction.showToast({ message: '还没下载完成，成品出来后再预览' });
      return;
    }
    if (t.filePath.length === 0) {
      promptAction.showToast({ message: '找不到本地成品文件' });
      return;
    }
    try {
      if (!fs.accessSync(t.filePath)) {
        promptAction.showToast({ message: '成品文件已不在本机' });
        return;
      }
    } catch (e) {
      promptAction.showToast({ message: '成品文件已不在本机' });
      return;
    }
    router.pushUrl({ url: 'pages/Player', params: { path: t.filePath, title: t.title } });
  }

  /** 左滑露出的操作按钮：编辑 / 导出 / 删除（未完成只给删除） */
  @Builder
  swipeBtns(t: TaskItem) {
    Row() {
      if (t.status === 'done') {
        if (!this.isImage(t)) {
          Column() {
            Text('编辑').fontSize(12).fontColor(Theme.text)
          }
          .width(62)
          .height('100%')
          .justifyContent(FlexAlign.Center)
          .backgroundColor(Theme.card2)
          .borderRadius(12)
          .border({ width: 1, color: Theme.line })
          .margin({ right: 6 })
          .onClick(() => {
            this.editTask(t);
          })
        }

        Column() {
          Text('导出').fontSize(12).fontColor(Theme.onAccent)
        }
        .width(62)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Theme.green)
        .borderRadius(12)
        .margin({ right: 6 })
        .onClick(() => {
          this.exportTask(t);
        })
      }

      Column() {
        Text('删除').fontSize(12).fontColor(Theme.onAccent)
      }
      .width(62)
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .backgroundColor(Theme.red)
      .borderRadius(12)
      .onClick(() => {
        this.confirmRemove(t);
      })
    }
    .height('100%')
  }

  activeCount(): number {
    let n: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      if (this.tasks[i].status !== 'done') {
        n++;
      }
    }
    return n;
  }

  doneCount(): number {
    return this.tasks.length - this.activeCount();
  }

  doneBytes(): number {
    let b: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (t.status === 'done') {
        b += (t.totalBytes > 0 ? t.totalBytes : t.downloadedBytes);
      }
    }
    return b;
  }

  cacheBytes(): number {
    let b: number = 0;
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (t.status !== 'done') {
        b += t.downloadedBytes;
      }
    }
    return b;
  }

  visibleTasks(): TaskItem[] {
    const out: TaskItem[] = [];
    for (let i = 0; i < this.tasks.length; i++) {
      const t: TaskItem = this.tasks[i];
      if (this.tab === 0 && t.status !== 'done') {
        out.push(t);
      }
      if (this.tab === 1 && t.status === 'done') {
        out.push(t);
      }
    }
    return out;
  }

  /** 统计数值紧凑显示：去掉无意义的 .0，避免长数值把卡片撑高换行 */
  statSize(bytes: number): string {
    return Fmt.size(bytes).replace('.0 ', ' ');
  }

  statVal(bytes: number): string {
    const s: string = this.statSize(bytes);
    const i: number = s.indexOf(' ');
    return i > 0 ? s.substring(0, i) : s;
  }

  statUnit(bytes: number): string {
    const s: string = this.statSize(bytes);
    const i: number = s.indexOf(' ');
    return i > 0 ? s.substring(i + 1) : '';
  }

  build() {
    Column({ space: 12 }) {
      // 导航栏
      Row() {
        Text('').width(40)
        Blank()
        Text('任务').fontSize(16).fontWeight(FontWeight.Medium).fontColor(Theme.text)
        Blank()
        Text('清空')
          .fontSize(12)
          .fontColor(this.tasks.length > 0 ? Theme.sub : Theme.dim2)
          .padding({ left: 4 })
          .onClick(() => {
            if (this.tasks.length > 0) {
              this.confirmClear();
            }
          })
      }
      .width('100%')
      .height(44)
      .padding({ top: 6 })

      // 统计三卡
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text('进行中').fontSize(11).fontColor(Theme.sub)
          Text('' + this.activeCount())
            .maxFontSize(20)
            .minFontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .height(84)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Start)
        .padding(14)
        .backgroundColor(Theme.card)
        .borderRadius(12)

        Column({ space: 4 }) {
          Text('已完成').fontSize(11).fontColor(Theme.sub)
          Text('' + this.doneCount())
            .maxFontSize(20)
            .minFontSize(12)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
        .layoutWeight(1)
        .height(84)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Start)
        .padding(14)
        .backgroundColor(Theme.card)
        .borderRadius(12)

        Column({ space: 4 }) {
          Text('占用').fontSize(11).fontColor(Theme.sub)
          Row({ space: 3 }) {
            Text(this.statVal(this.doneBytes() + this.cacheBytes()))
              .fontSize(20)
              .fontWeight(FontWeight.Medium)
              .fontColor(Theme.text)
              .maxLines(1)
            Text(this.statUnit(this.doneBytes() + this.cacheBytes()))
              .fontSize(11)
              .fontColor(Theme.sub)
              .margin({ bottom: 2 })
          }
          .width('100%')
          .alignItems(VerticalAlign.Bottom)
          .height(24)
        }
        .layoutWeight(1)
        .height(84)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Start)
        .padding(14)
        .backgroundColor(Theme.card)
        .borderRadius(12)
      }
      .width('100%')

      // 分段
      Row({ space: 8 }) {
        Text('进行中')
          .fontSize(12)
          .fontWeight(this.tab === 0 ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.tab === 0 ? Theme.accent : Theme.sub)
          .layoutWeight(1)
          .height(40)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.tab === 0 ? Theme.soft('33') : Theme.card)
          .borderRadius(20)
          .border({ width: 1, color: this.tab === 0 ? Theme.tint('66') : Theme.line })
          .onClick(() => {
            this.tab = 0;
          })
        Text('已完成')
          .fontSize(12)
          .fontWeight(this.tab === 1 ? FontWeight.Medium : FontWeight.Regular)
          .fontColor(this.tab === 1 ? Theme.accent : Theme.sub)
          .layoutWeight(1)
          .height(40)
          .textAlign(TextAlign.Center)
          .backgroundColor(this.tab === 1 ? Theme.soft('33') : Theme.card)
          .borderRadius(20)
          .border({ width: 1, color: this.tab === 1 ? Theme.tint('66') : Theme.line })
          .onClick(() => {
            this.tab = 1;
          })
      }
      .width('100%')

      if (this.visibleTasks().length === 0) {
        Column({ space: 8 }) {
          Text(this.tab === 0 ? '没有进行中的任务' : '还没有完成的任务')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.text)
          Text(this.tab === 0 ? '在「解析」页粘贴链接就会出现在这里' : '下载完成的成品可以随时剪辑或导出')
            .fontSize(11)
            .fontColor(Theme.dim)
            .textAlign(TextAlign.Center)
        }
        .width('100%')
        .padding({ top: 40, bottom: 40 })
        .backgroundColor(Theme.bg2)
        .borderRadius(12)
      }

      List({ space: 10 }) {
        ForEach(this.visibleTasks(), (t: TaskItem) => {
          ListItem() {
            Row({ space: 12 }) {
              // 封面
              Stack() {
                if (t.cover !== undefined && t.cover !== null && t.cover.length > 0) {
                  Image(t.cover).width(80).height(80).objectFit(ImageFit.Cover).borderRadius(8)
                } else {
                  Text(this.isImage(t) ? '图' : this.platformMark(t.platform))
                    .fontSize(18)
                    .fontColor(this.isImage(t) ? IconColor.content('image') : PlatformStyle.color(t.platform))
                    .width(80)
                    .height(80)
                    .textAlign(TextAlign.Center)
                    .backgroundColor(this.isImage(t) ? IconColor.tint(IconColor.content('image'), '22')
                      : IconColor.tint(PlatformStyle.color(t.platform), '22'))
                    .borderRadius(8)
                }
              }
              .width(80)
              .height(80)
              .clip(true)

              Column({ space: 6 }) {
                Text(t.title.length > 0 ? t.title : '未命名作品')
                  .fontSize(13)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(Theme.text)
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')

                Text(this.taskKindLabel(t) + ' · ' +
                  (t.totalBytes > 0 ? Fmt.size(t.totalBytes) : (t.downloadedBytes > 0 ? Fmt.size(t.downloadedBytes) : '等待获取大小')))
                  .fontSize(10.5)
                  .fontColor(Theme.dim)
                  .width('100%')

                Text(this.statusText(t))
                  .fontSize(12)
                  .fontColor(this.statusColor(t))
                  .width('100%')

                if (t.status !== 'done') {
                  Stack({ alignContent: Alignment.Start }) {
                    Row()
                      .width('100%')
                      .height(4)
                      .backgroundColor(Theme.line)
                      .borderRadius(2)
                    Row()
                      .width(this.percent(t) + '%')
                      .height(4)
                      .backgroundColor(this.statusColor(t))
                      .borderRadius(2)
                  }
                  .width('100%')
                }

                if (t.status === 'downloading' || t.status === 'paused' || t.status === 'failed' || t.status === 'waiting') {
                  Row() {
                    Text(t.status === 'downloading' || t.status === 'waiting' ? '暂停' : (t.status === 'failed' ? '重试' : '继续'))
                      .fontSize(10.5)
                      .fontColor(Theme.sub)
                      .padding({ left: 8, right: 8, top: 3, bottom: 3 })
                      .borderRadius(8)
                      .border({ width: 1, color: Theme.line })
                      .onClick(() => {
                        if (t.status === 'downloading' || t.status === 'waiting') {
                          Downloader.pause(t);
                        } else {
                          Downloader.resume(t);
                        }
                      })
                    Blank()
                    if (t.status === 'downloading') {
                      Text(this.percent(t) + '%').fontSize(10.5).fontColor(Theme.accent)
                    }
                  }
                  .width('100%')
                }

                if (t.error.length > 0) {
                  Text('失败原因：' + t.error)
                    .fontSize(10)
                    .fontColor(Theme.red)
                    .maxLines(3)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                    .width('100%')
                }
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)

              if (t.status === 'done') {
                Column({ space: 6 }) {
                  Text(this.isImage(t) ? '查看' : '播放')
                    .fontSize(11)
                    .fontColor('#FFFFFF')
                    .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                    .borderRadius(8)
                    .backgroundColor(Theme.solid)
                    .border({ width: 1, color: Theme.solid })
                    .onClick(() => {
                      if (this.isImage(t)) {
                        this.viewTask(t);
                      } else {
                        this.playTask(t);
                      }
                    })
                  if (!this.isImage(t)) {
                    Text('剪辑')
                      .fontSize(11)
                      .fontColor(Theme.accent)
                      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
                      .borderRadius(8)
                      .border({ width: 1, color: Theme.dark ? Theme.tint('66') : Theme.line2 })
                      .onClick(() => {
                        this.editTask(t);
                      })
                  }
                }
              }
            }
            .width('100%')
            .padding(12)
            .backgroundColor(Theme.card)
            .borderRadius(12)
            .alignItems(VerticalAlign.Top)
          }
          .swipeAction({ end: this.swipeBtns(t), edgeEffect: SwipeEdgeEffect.Spring })
        }, (t: TaskItem) => t.id + '|' + t.status + '|' + Math.floor(this.percent(t) / 5) + '|' + t.segDone + '|' + t.error.length)
        // 列表延伸到悬浮 Dock 下方（滚动时内容从 Dock 底下穿过），尾部留白保证最后一条能滑到 Dock 上方
        ListItem() {
          Row().height(112).width('100%')
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .onDidScroll((scrollOffset: number, scrollState: ScrollState) => {
        this.reportScroll(scrollOffset);
      })
      .onScrollStop(() => {
        this.scrollAcc = 0;
      })

    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16 })
  }
}
