#!/usr/bin/env node
'use strict';
/**
 * 打包 macOS 版本（Apple Silicon 默认，ad-hoc 签名，无需 Apple 开发者账号）
 *   npm run pack:mac
 * 产物：
 *   dist/映刻-darwin-arm64/映刻.app
 *   dist/yingke-<版本>-darwin-arm64.zip
 *   dist/yingke-<版本>-darwin-arm64.dmg
 *
 * 说明：
 *  - 需在 bin/ 放置 macOS 版 ffmpeg、ffprobe（无 .exe 后缀）
 *  - 首次打开会被 Gatekeeper 拦截，需在「系统设置 → 隐私与安全性」点击“仍要打开”，
 *    或执行 xattr -dr com.apple.quarantine /Applications/映刻.app
 *  - 如需分发更顺畅，后续可换 Developer ID 签名 + 公证
 */
const path = require('path');
const fs = require('fs');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const pkg = require(path.join(ROOT, 'package.json'));
const DIST = path.join(ROOT, 'dist');
const ARCH = process.env.YK_MAC_ARCH || 'arm64';

process.env.ELECTRON_MIRROR = process.env.ELECTRON_MIRROR || 'https://npmmirror.com/mirrors/electron/';

const mod = require('@electron/packager');
const packager = typeof mod === 'function' ? mod : (mod.packager || mod.default);

function run(cmd, args, opts) {
  const r = spawnSync(cmd, args, Object.assign({ stdio: 'inherit' }, opts || {}));
  if (r.status !== 0) throw new Error('命令失败: ' + cmd + ' ' + args.join(' '));
}

function sha256(file) {
  return crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
}

(async () => {
  if (process.platform !== 'darwin') {
    throw new Error('macOS 版本只能在 macOS 上打包（当前系统：' + process.platform + '）');
  }
  const t0 = Date.now();
  fs.mkdirSync(DIST, { recursive: true });

  const iconPath = path.join(ROOT, 'assets', 'icon.icns');
  if (!fs.existsSync(iconPath)) throw new Error('缺少 ' + iconPath + '，请先由 assets/icon.png 生成 icns 图标');

  console.log('[build-mac] 开始打包 darwin-' + ARCH + ' …（首次运行会从镜像下载 Electron 运行时）');
  const outDirs = await packager({
    dir: ROOT,
    out: DIST,
    name: '映刻',
    executableName: '映刻',
    icon: iconPath,
    appVersion: pkg.version,
    platform: 'darwin',
    arch: ARCH,
    overwrite: true,
    asar: true,
    prune: true,
    appBundleId: 'com.zmc.yingke',
    appCategoryType: 'public.app-category.utilities',
    osxSign: false,
    // 运行时不依赖任何 npm 包（全部用 Electron/Node 内置模块）；scripts、bin、dist 不进 asar
    ignore: (p) => {
      const rel = String(p || '').replace(/\\/g, '/').replace(/^\/+/, '');
      if (!rel) return false;
      if (/^(node_modules|scripts|dist|bin)(\/|$)/.test(rel)) return true;
      if (/^(package-lock\.json|\.gitignore|.*\.md|README.*\.txt)$/.test(rel)) return true;
      return false;
    }
  });
  const appDir = outDirs[0];
  const appPath = fs.readdirSync(appDir).map((n) => path.join(appDir, n)).find((p) => p.endsWith('.app'));
  if (!appPath) throw new Error('未找到 .app 产物');
  console.log('[build-mac] 应用目录:', appPath);

  // 随包 ffmpeg / ffprobe 放到 Contents/Resources/bin（ffmpeg.js 的 resolveBin 优先读取这里）
  const resBin = path.join(appPath, 'Contents', 'Resources', 'bin');
  fs.mkdirSync(resBin, { recursive: true });
  for (const name of ['ffmpeg', 'ffprobe']) {
    const src = path.join(ROOT, 'bin', name);
    if (!fs.existsSync(src)) throw new Error('缺少 ' + src + '，无法打包（macOS 版 ffmpeg/ffprobe 无 .exe 后缀）');
    const dst = path.join(resBin, name);
    fs.copyFileSync(src, dst);
    fs.chmodSync(dst, 0o755);
    console.log('[build-mac] 已复制', name, (fs.statSync(src).size / 1048576).toFixed(1) + ' MB');
  }

  // 使用说明放到发布目录
  const readmeSrc = path.join(ROOT, 'README-Mac.txt');
  if (fs.existsSync(readmeSrc)) fs.copyFileSync(readmeSrc, path.join(appDir, '使用说明.txt'));

  // ad-hoc 签名：先签内置二进制，再签整个 .app
  console.log('[build-mac] 正在 ad-hoc 签名 …');
  for (const name of ['ffmpeg', 'ffprobe']) {
    run('codesign', ['--force', '--sign', '-', path.join(resBin, name)]);
  }
  run('codesign', ['--force', '--deep', '--sign', '-', appPath]);
  run('codesign', ['--verify', '--deep', '--strict', '--verbose=2', appPath]);
  console.log('[build-mac] 签名校验通过');

  // 压缩 zip（ditto 可保留签名、权限和符号链接）
  const zipName = 'yingke-' + pkg.version + '-darwin-' + ARCH + '.zip';
  const zipPath = path.join(DIST, zipName);
  try { fs.unlinkSync(zipPath); } catch (e) { /* ignore */ }
  console.log('[build-mac] 正在压缩', zipName, '…');
  run('ditto', ['-c', '-k', '--sequesterRsrc', '--keepParent', appDir, zipPath]);
  console.log('[build-mac] 压缩包:', zipPath, '(' + (fs.statSync(zipPath).size / 1048576).toFixed(1) + ' MB)');

  // 生成 DMG（内含 Applications 快捷方式，便于拖拽安装）
  const dmgName = 'yingke-' + pkg.version + '-darwin-' + ARCH + '.dmg';
  const dmgPath = path.join(DIST, dmgName);
  try { fs.unlinkSync(dmgPath); } catch (e) { /* ignore */ }
  const stage = path.join(require('os').tmpdir(), 'yk-dmg-stage-' + process.pid);
  try { fs.rmSync(stage, { recursive: true, force: true }); } catch (e) { /* ignore */ }
  fs.mkdirSync(stage, { recursive: true });
  console.log('[build-mac] 正在生成', dmgName, '…');
  run('ditto', [appPath, path.join(stage, path.basename(appPath))]);
  try { fs.symlinkSync('/Applications', path.join(stage, 'Applications')); } catch (e) { /* ignore */ }
  if (fs.existsSync(readmeSrc)) fs.copyFileSync(readmeSrc, path.join(stage, '使用说明.txt'));
  run('hdiutil', ['create', '-volname', '映刻', '-srcfolder', stage, '-ov', '-format', 'UDZO', dmgPath]);
  try { fs.rmSync(stage, { recursive: true, force: true }); } catch (e) { /* ignore */ }
  console.log('[build-mac] DMG:', dmgPath, '(' + (fs.statSync(dmgPath).size / 1048576).toFixed(1) + ' MB)');

  console.log('[build-mac] zip SHA256  :', sha256(zipPath));
  console.log('[build-mac] dmg SHA256  :', sha256(dmgPath));
  console.log('[build-mac] 完成，用时 ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');
})().catch((err) => {
  console.error('[build-mac] 失败:', err && err.stack || err);
  process.exit(1);
});