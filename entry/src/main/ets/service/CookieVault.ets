import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';

/**
 * 登录 Cookie 安全存储：使用系统 AssetStore 加密落盘，
 * 偏好设置里只留非敏感配置，Cookie 明文不再写入普通 JSON。
 */
export class CookieVault {
  private static enc: util.TextEncoder = new util.TextEncoder();
  private static dec: util.TextDecoder = util.TextDecoder.create('utf-8');

  private static alias(key: string): Uint8Array {
    return CookieVault.enc.encodeInto('yk_cookie_' + key);
  }

  static put(key: string, value: string): void {
    const q: asset.AssetMap = new Map<asset.Tag, asset.Value>();
    q.set(asset.Tag.ALIAS, CookieVault.alias(key));
    try {
      asset.removeSync(q);
    } catch (e) {
      // 不存在时忽略
    }
    if (value.length === 0) {
      return;
    }
    try {
      const a: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      a.set(asset.Tag.ALIAS, CookieVault.alias(key));
      a.set(asset.Tag.SECRET, CookieVault.enc.encodeInto(value));
      a.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      asset.addSync(a);
    } catch (e) {
      hilog.warn(0x0000, 'shiyi', 'cookie vault put fail %{public}s', JSON.stringify(e));
    }
  }

  static get(key: string): string {
    try {
      const q: asset.AssetMap = new Map<asset.Tag, asset.Value>();
      q.set(asset.Tag.ALIAS, CookieVault.alias(key));
      q.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const rows: Array<asset.AssetMap> = asset.querySync(q);
      if (rows.length === 0) {
        return '';
      }
      const sec: asset.Value | undefined = rows[0].get(asset.Tag.SECRET);
      if (sec === undefined || sec === null || !(sec instanceof Uint8Array)) {
        return '';
      }
      return CookieVault.dec.decodeToString(sec as Uint8Array);
    } catch (e) {
      return '';
    }
  }
}
