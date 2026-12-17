import { MediaMeta } from '../model/Types';
import { fileIo as fs } from '@kit.CoreFileKit';

import native from 'libentry.so';

export interface TranscodeOpts {
  width: number;
  height: number;
  videoBitrate: number;
  audioBitrate: number;
  outFormat: number;
  videoMime: string;
  audioMime: string;
  /** 1 允许目标分辨率大于源（编辑器烧录后补分辨率）；缺省按压缩工具旧逻辑不放大 */
  allowUpscale?: number;
}

/** 输出封装格式编码（与 OH_AVOutputFormat 对应） */
export class OutFormat {
  static readonly MP4: number = 2;
  static readonly M4A: number = 6;
  static readonly MP3: number = 9;
  static readonly WAV: number = 10;
  static readonly AAC: number = 11;
  static readonly FLAC: number = 12;
  static readonly OGG: number = 13;
  static readonly FLV: number = 14;

  static ext(code: number): string {
    if (code === OutFormat.M4A) {
      return 'm4a';
    }
    if (code === OutFormat.MP3) {
      return 'mp3';
    }
    if (code === OutFormat.WAV) {
      return 'wav';
    }
    if (code === OutFormat.AAC) {
      return 'aac';
    }
    if (code === OutFormat.FLAC) {
      return 'flac';
    }
    if (code === OutFormat.OGG) {
      return 'ogg';
    }
    if (code === OutFormat.FLV) {
      return 'flv';
    }
    return 'mp4';
  }
}

export class NativeTool {
  /** 读取媒体信息 */
  static probe(path: string): MediaMeta | null {
    try {
      const json: string = native.probe(path);
      if (json.length === 0) {
        return null;
      }
      const meta: MediaMeta = JSON.parse(json) as MediaMeta;
      return meta;
    } catch (e) {
      return null;
    }
  }

  /** 无损剪辑 / 转封装：startMs~endMs，outFormat 见 OutFormat */
  static async remux(src: string, dst: string, startMs: number, endMs: number,
                     outFormat: number, onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.remux(src, dst, startMs, endMs, outFormat, 0, onProgress);
    return res;
  }

  /** 按 trackMode 转封装：1=只留视频（静音），2=只留音频 */
  static async remuxMode(src: string, dst: string, startMs: number, endMs: number,
                         outFormat: number, trackMode: number,
                         onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.remux(src, dst, startMs, endMs, outFormat, trackMode, onProgress);
    return res;
  }

  /** 只保留音轨转封装为 M4A */
  static async remuxAudio(src: string, dst: string, onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.remux(src, dst, 0, 0, OutFormat.M4A, 2, onProgress);
    return res;
  }

  /** 视频变速：只留视频轨，时间戳按 speedPct 缩放（音频走 mixAudio 的 WSOLA） */
  static async remuxSpeed(src: string, dst: string, speedPct: number,
                          onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.remux(src, dst, 0, 0, OutFormat.MP4, 1, onProgress, speedPct);
    return res;
  }

  /** 旋转/镜像：MP4 tkhd 显示矩阵手术，rotateDeg 为绝对目标角度（0/90/180/270） */
  static async transform(src: string, dst: string, rotateDeg: number, mirror: boolean,
                         onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.transform(src, dst, rotateDeg, mirror, onProgress);
    return res;
  }

  /** 音频重建：音量 + WSOLA 变速 + BGM 混入 → AAC m4a（bgm 传空串表示不加音乐） */
  static async mixAudio(video: string, bgm: string, dst: string, volPct: number,
                        bgmVolPct: number, speedPct: number, fadeInMs: number, fadeOutMs: number,
                        onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.mixAudio(video, bgm, dst, volPct, bgmVolPct, speedPct,
      fadeInMs, fadeOutMs, onProgress);
    return res;
  }

  /** 音画合流：把 DASH 视频轨与音频轨合成一个 MP4 */
  static async merge(video: string, audio: string, dst: string,
                     onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.merge(video, audio, dst, onProgress);
    return res;
  }

  /** 多段拼接：同一源的若干区间顺序拼成一个 MP4；ranges 形如 "0,1200;3000,5000"（毫秒） */
  static async concat(src: string, dst: string, ranges: string,
                      onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.concat(src, dst, ranges, onProgress);
    return res;
  }


  /** 多段音频精确拼接为 M4A（时间轴区间毫秒，不按关键帧对齐）：用于烧录成片对齐原声 */
  static async concatAudioExact(src: string, dst: string, ranges: string,
                                onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.concatAudioExact(src, dst, ranges, onProgress);
    return res;
  }

  /**
   * 多文件首尾拼接：把各自独立的若干 MP4 按顺序接成一条（各段需同编码同分辨率）。
   * @param paths 已按目标顺序排好的本地文件
   * @param dst 输出路径
   */
  static async concatFiles(paths: string[], dst: string,
                           onProgress: (p: number) => void): Promise<string> {
    if (paths.length < 2) {
      return '至少需要两段视频';
    }
    native.reset();
    const joined: string = paths.join('\n');
    const res: string = await native.concatFiles(joined, dst, onProgress);
    return res;
  }

  /**
   * 自研缩放转码：解码 → 等比缩放 + 黑边 → 重编码为 H.264（无声）。
   * 系统转码器不支持放大，混规格拼接需要放大/补边时走这条。
   * @param src 源视频（通常是已剪好的单段）
   * @param dst 输出无声视频
   */
  static async scaleVideo(src: string, dst: string, w: number, h: number, bitrate: number,
                          onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.scaleVideo(src, dst, w, h, bitrate, onProgress);
    return res;
  }

  /**
   * 裁剪画幅：解码 → 取源帧中心的 cw×ch 区域 → 缩放编码到 w×h（无声）。
   * cw/ch 传 0 表示整帧等比缩放（等价 scaleVideo）。
   */
  static async cropVideo(src: string, dst: string, cx: number, cy: number,
                         cw: number, ch: number, w: number, h: number, bitrate: number,
                         onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.cropVideo(src, dst, cx, cy, cw, ch, w, h, bitrate,
      onProgress);
    return res;
  }

  /** 去水印：rects = "x,y,w,h;x,y,w,h"（显示坐标），mode 0 马赛克 / 1 模糊 */
  static async maskVideo(src: string, dst: string, rects: string, rotation: number,
                         mode: number, strength: number, bitrate: number,
                         srcW: number, srcH: number,
                         onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const res: string = await native.maskVideo(src, dst, rects, rotation, mode, strength,
      bitrate, srcW, srcH, onProgress);
    return res;
  }

  /** 转码压缩 */
  static async transcode(src: string, dst: string, opts: TranscodeOpts,
                         onProgress: (p: number) => void): Promise<string> {
    native.reset();
    const payload: Record<string, Object> = {
      'width': opts.width,
      'height': opts.height,
      'videoBitrate': opts.videoBitrate,
      'audioBitrate': opts.audioBitrate,
      'outFormat': opts.outFormat,
      'videoMime': opts.videoMime,
      'audioMime': opts.audioMime,
      'allowUpscale': opts.allowUpscale === undefined ? 0 : opts.allowUpscale
    };
    const res: string = await native.transcode(src, dst, payload, onProgress);
    return res;
  }

  static cancel(): void {
    native.cancel();
  }

  static version(): string {
    try {
      return native.version();
    } catch (e) {
      return '-';
    }
  }

  /** 文件大小（字节） */
  /* 逐帧编码（叠加层烧录）：js 侧逐帧推 RGBA，原生转 NV12 编码成 mp4 */
  static encStart(w: number, h: number, fps: number, bitrate: number, dst: string): string {
    return native.encStart(w, h, fps, bitrate, dst) as string;
  }

  static encPush(rgba: ArrayBuffer, ptsUs: number): string {
    return native.encPush(rgba, ptsUs) as string;
  }

  static encFinish(fps: number = 0): string {
    return native.encFinish(fps) as string;
  }

  static encAbort(): void {
    native.encAbort();
  }

  /** 音轨峰值包络：解 PCM 后归并成 buckets 个 0..100 的整数，失败返回空 */
  static audioPeaks(path: string, buckets: number): number[] {
    try {
      return native.audioPeaks(path, buckets) as number[];
    } catch (e) {
      return [];
    }
  }

  /** 原生层自测（AVCC 转换 / NAL 切分 / 自写 MP4 封装）；返回空字符串表示通过 */
  static selftest(workDir: string): string {
    try {
      return native.selftest(workDir) as string;
    } catch (e) {
      return `selftest 调用失败: ${e}`;
    }
  }

  static fileSize(path: string): number {
    try {
      return fs.statSync(path).size;
    } catch (e) {
      return 0;
    }
  }

  static exists(path: string): boolean {
    try {
      return fs.accessSync(path);
    } catch (e) {
      return false;
    }
  }
}
