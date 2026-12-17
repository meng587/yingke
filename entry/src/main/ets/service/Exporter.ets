import { picker, fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { AppStore } from '../store/AppStore';

/**
 * 把沙箱内的文件另存为到用户选择的目录（用系统保存对话框，无需额外权限）
 */
export class Exporter {
  static async saveAs(srcPath: string, suggestName: string): Promise<string> {
    const ctx = AppStore.context;
    if (ctx === null) {
      return '';
    }
    const dp: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
    const opt: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
    opt.newFileNames = [suggestName];
    const uris: string[] = await dp.save(opt);
    if (uris.length === 0) {
      return '';
    }
    const dest = fs.openSync(uris[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    const src = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
    const buf: ArrayBuffer = new ArrayBuffer(256 * 1024);
    let n: number = fs.readSync(src.fd, buf);
    while (n > 0) {
      fs.writeSync(dest.fd, buf.slice(0, n));
      n = fs.readSync(src.fd, buf);
    }
    fs.closeSync(src);
    fs.closeSync(dest);
    return uris[0];
  }

  /** 把用户选中的文件复制进沙箱，返回本地真实路径 */
  static async importTo(srcUri: string, dstPath: string): Promise<string> {
    try {
      if (fs.accessSync(dstPath)) {
        fs.unlinkSync(dstPath);
      }
    } catch (e) {
      // ignore
    }
    const src = fs.openSync(srcUri, fs.OpenMode.READ_ONLY);
    const dest = fs.openSync(dstPath, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE);
    const buf: ArrayBuffer = new ArrayBuffer(256 * 1024);
    let n: number = fs.readSync(src.fd, buf);
    while (n > 0) {
      fs.writeSync(dest.fd, buf.slice(0, n));
      n = fs.readSync(src.fd, buf);
    }
    fs.closeSync(src);
    fs.closeSync(dest);
    return dstPath;
  }

  /**
   * 存到系统相册（走系统「保存到图库」授权弹窗，无需申请相册写权限）
   * 返回 1 表示已保存，0 表示用户取消
   */
  static async saveToAlbum(srcPath: string, title: string, ext: string, kind: string = 'image'): Promise<number> {
    const ctx = AppStore.context;
    if (ctx === null) {
      return 0;
    }
    const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
    const cfg: photoAccessHelper.PhotoCreationConfig = {
      title: title,
      fileNameExtension: ext,
      photoType: kind === 'video' ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE,
      subtype: photoAccessHelper.PhotoSubtype.DEFAULT
    };
    const srcUri: string = fileUri.getUriFromPath(srcPath);
    const targets: string[] = await helper.showAssetsCreationDialog([srcUri], [cfg]);
    if (targets.length === 0) {
      return 0;
    }
    const dest = fs.openSync(targets[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    const src = fs.openSync(srcPath, fs.OpenMode.READ_ONLY);
    const buf: ArrayBuffer = new ArrayBuffer(256 * 1024);
    let n: number = fs.readSync(src.fd, buf);
    while (n > 0) {
      fs.writeSync(dest.fd, buf.slice(0, n));
      n = fs.readSync(src.fd, buf);
    }
    fs.closeSync(src);
    fs.closeSync(dest);
    return 1;
  }
}
