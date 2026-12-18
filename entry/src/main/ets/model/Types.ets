/**
 * 数据模型
 */

export class MediaVariant {
  label: string = '';
  url: string = '';
}

/** 合集/多P 里的单集条目（目前 B 站合集与分P 使用） */
export class CollectionPart {
  title: string = '';
  bvid: string = '';
  cid: string = '';
  aid: string = '';
  page: number = 0;
  durationSec: number = 0;
  cover: string = '';
}

export class MediaItem {
  platform: string = '';          // douyin / xhs / kuaishou / bilibili / weibo / xigua / custom
  platformName: string = '未知';
  shareText: string = '';         // 用户原始输入
  sourceUrl: string = '';         // 解析使用的链接
  title: string = '';
  author: string = '';
  cover: string = '';
  durationSec: number = 0;
  videoUrl: string = '';
  /** B站 DASH 音轨（音画分离时需要后续合流） */
  audioUrl: string = '';
  images: string[] = [];
  variants: MediaVariant[] = [];
  /** 文档类解析结果（百度文库等）的正文文本 */
  textContent: string = '';
  noWatermark: boolean = true;
  referer: string = 'https://www.douyin.com/';
  createdAt: number = 0;
  rawHint: string = '';
  /** 合集名（B站 ugc_season 标题 / 多P 标题） */
  collectionTitle: string = '';
  /** 所属合集全部单集；length > 1 时才当作合集展示与批量下载 */
  collection: CollectionPart[] = [];
}

export class TaskItem {
  id: string = '';
  title: string = '';
  platform: string = 'douyin';
  platformName: string = '视频';
  /** 内容类型：video=视频，image=图片 */
  kind: string = 'video';
  url: string = '';
  /** DASH 音轨地址：非空表示音画分离，下载后需合流 */
  audioUrl: string = '';
  /** 当前阶段文案：下载视频轨 / 下载音频轨 / 合流中 */
  stage: string = '';
  referer: string = '';
  filePath: string = '';
  fileName: string = '';
  totalBytes: number = 0;
  downloadedBytes: number = 0;
  /** HLS 分片进度：已完成片数 / 总片数（HLS 拿不到总字节，用片数算百分比） */
  segDone: number = 0;
  segTotal: number = 0;
  /** 封面缩略图地址：解析结果里带的封面，用于任务卡左侧缩略图 */
  cover: string = '';
  status: string = 'waiting';     // waiting / downloading / paused / done / failed
  error: string = '';
  createdAt: number = 0;
  /** 基于本任务剪辑导出到 outputs 的成片路径，删除任务时一并清理 */
  outPaths: string[] = [];
  /** 原始作品页链接：直链签名失效时用于重新解析刷新 */
  sourcePage: string = '';
  /** 备选清晰度直链：当前直链失效且刷新失败时自动降级尝试 */
  altUrls: string[] = [];

  /** 浅拷贝：刷新列表时换新对象，才能触发 ForEach 重绘 */
  copy(): TaskItem {
    const o: TaskItem = new TaskItem();
    o.id = this.id;
    o.title = this.title;
    o.platform = this.platform;
    o.platformName = this.platformName;
    o.kind = this.kind;
    o.url = this.url;
    o.audioUrl = this.audioUrl;
    o.stage = this.stage;
    o.referer = this.referer;
    o.filePath = this.filePath;
    o.fileName = this.fileName;
    o.totalBytes = this.totalBytes;
    o.downloadedBytes = this.downloadedBytes;
    o.segDone = this.segDone;
    o.segTotal = this.segTotal;
    o.cover = this.cover;
    o.status = this.status;
    o.error = this.error;
    o.createdAt = this.createdAt;
    o.outPaths = this.outPaths.slice(0);
    o.sourcePage = this.sourcePage;
    o.altUrls = this.altUrls.slice(0);
    return o;
  }
}

export class MediaMeta {
  duration: number = 0;           // 毫秒
  width: number = 0;
  height: number = 0;
  rotation: number = 0;
  videoBitrate: number = 0;
  audioBitrate: number = 0;
  frameRate: number = 0;
  videoMime: string = '';
  audioMime: string = '';
  hasVideo: boolean = false;
  hasAudio: boolean = false;
}

export class ToolJob {
  id: string = '';
  kind: string = 'clip';          // clip / compress / convert
  srcPath: string = '';
  dstPath: string = '';
  label: string = '';
  progress: number = 0;
  status: string = 'running';     // running / done / failed / cancelled
  message: string = '';
}

/** 从持久化数据反序列化出来的任务对象没有原型方法，统一用函数克隆 */
export function cloneTask(src: TaskItem): TaskItem {
  const o: TaskItem = new TaskItem();
  o.id = src.id;
  o.title = src.title;
  o.platform = src.platform;
  o.platformName = src.platformName;
  const rawKind: string = (src.kind === undefined || src.kind === null) ? '' : src.kind;
  if (rawKind.length > 0) {
    o.kind = rawKind;
  } else {
    // 旧版本任务没存 kind：根据图片地址特征兜底识别，避免历史图片任务继续当成视频
    const probe: string = ((src.url === undefined ? '' : src.url) + ' ' +
      (src.fileName === undefined ? '' : src.fileName)).toLowerCase();
    const looksImage: boolean = probe.indexOf('toutiaoimg.com') >= 0 || probe.indexOf('.jpg') >= 0
      || probe.indexOf('.jpeg') >= 0 || probe.indexOf('.png') >= 0 || probe.indexOf('.webp') >= 0
      || probe.indexOf('.image') >= 0 || probe.indexOf('.gif') >= 0;
    o.kind = looksImage ? 'image' : 'video';
  }
  o.url = src.url;
  o.audioUrl = src.audioUrl;
  o.stage = src.stage;
  o.referer = src.referer;
  o.filePath = src.filePath;
  o.fileName = src.fileName;
  o.totalBytes = src.totalBytes;
  o.segDone = src.segDone;
  o.segTotal = src.segTotal;
  o.downloadedBytes = src.downloadedBytes;
  o.cover = (src.cover === undefined || src.cover === null) ? '' : src.cover;
  o.status = src.status;
  o.error = src.error;
  o.createdAt = src.createdAt;
  // 旧版本存盘可能缺 outPaths：判空兜住，否则删除任务时清理不到剪辑导出的成片
  o.sourcePage = (src.sourcePage === undefined || src.sourcePage === null) ? '' : src.sourcePage;
  o.altUrls = (src.altUrls === undefined || src.altUrls === null) ? [] : src.altUrls.slice(0);
  o.outPaths = (src.outPaths === undefined || src.outPaths === null) ?
    [] : src.outPaths.slice(0);
  return o;
}
