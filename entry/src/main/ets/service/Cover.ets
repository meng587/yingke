import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';

/** 从视频里抽一帧存成 PNG（封面用） */
export class Cover {
  /** 返回空串表示成功，否则为错误信息 */
  static async grab(srcPath: string, atMs: number, dstPath: string): Promise<string> {
    let gen: media.AVImageGenerator | null = null;
    let rf: fs.File | null = null;
    try {
      gen = await media.createAVImageGenerator();
      rf = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
      const avFd: media.AVFileDescriptor = { fd: rf.fd, offset: 0, length: -1 };
      gen.fdSrc = avFd;
      const pm: image.PixelMap = await gen.fetchFrameByTime(Math.max(0, Math.round(atMs)) * 1000,
        media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST, { width: 0, height: 0 });
      const packer = image.createImagePacker();
      const buf: ArrayBuffer = await packer.packing(pm, { format: 'image/png', quality: 100 });
      const wf = fs.openSync(dstPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
      fs.writeSync(wf.fd, buf);
      fs.closeSync(wf);
      pm.release();
      packer.release();
      return '';
    } catch (e) {
      const er = e as Error;
      return er.message !== undefined ? er.message : '抽帧失败';
    } finally {
      if (gen !== null) {
        try {
          await gen.release();
        } catch (e) {
          // ignore
        }
      }
      if (rf !== null) {
        try {
          fs.closeSync(rf);
        } catch (e) {
          // ignore
        }
      }
    }
  }
}
