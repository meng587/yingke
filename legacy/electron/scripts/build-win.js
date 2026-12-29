#!/usr/bin/env node
'use strict';
/**
 * 打包 Windows x64 可运行版本：
 *   npm run pack:win
 * 产物：
 *   dist/映刻-win32-x64/                    （应用目录，内含 映刻.exe 与 resources/bin/ffmpeg.exe、ffprobe.exe）
 *   dist/yingke-<版本>-win32-x64-setup.exe   （Windows 安装程序，默认发布）
 *   dist/yingke-<版本>-win32-x64.zip         （便携压缩包，兼容旧版更新）
 */
const path = require('path');
const fs = require('fs');
const { spawnSync } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const pkg = require(path.join(ROOT, 'package.json'));
const DIST = path.join(ROOT, 'dist');

// Electron 二进制默认从 GitHub 下载较慢，未显式指定时走 npmmirror 镜像
process.env.ELECTRON_MIRROR = process.env.ELECTRON_MIRROR || 'https://npmmirror.com/mirrors/electron/';

const mod = require('@electron/packager');
const packager = typeof mod === 'function' ? mod : (mod.packager || mod.default);

function run(cmd, args, opts) {
  const r = spawnSync(cmd, args, Object.assign({ stdio: 'inherit' }, opts || {}));
  if (r.status !== 0) throw new Error('命令失败: ' + cmd + ' ' + args.join(' '));
}

function findMakensis() {
  if (process.env.MAKENSIS && fs.existsSync(process.env.MAKENSIS)) return process.env.MAKENSIS;
  const candidates = process.platform === 'win32'
    ? ['C:\\Program Files (x86)\\NSIS\\makensis.exe', 'C:\\Program Files\\NSIS\\makensis.exe']
    : ['/opt/homebrew/bin/makensis', '/usr/local/bin/makensis'];
  for (const c of candidates) if (fs.existsSync(c)) return c;
  const probe = spawnSync(process.platform === 'win32' ? 'where' : 'which', ['makensis'], { encoding: 'utf8' });
  if (probe.status === 0) return String(probe.stdout || '').trim().split(/\r?\n/)[0];
  return '';
}

(async () => {
  const t0 = Date.now();
  fs.mkdirSync(DIST, { recursive: true });
  console.log('[build] 开始打包 Windows x64 …（首次运行会从镜像下载 Electron 运行时）');
  const outDirs = await packager({
    dir: ROOT,
    out: DIST,
    name: '映刻',
    executableName: '映刻',
    icon: path.join(ROOT, 'assets', 'icon.ico'),
    appVersion: pkg.version,
    platform: 'win32',
    arch: 'x64',
    overwrite: true,
    asar: true,
    prune: true,
    // 运行时不依赖任何 npm 包（全部用 Electron/Node 内置模块）；scripts、bin、dist 不进 asar
    ignore: (p) => {
      const rel = String(p || '').replace(/\\/g, '/').replace(/^\/+/, '');
      if (!rel) return false;
      if (/^(node_modules|scripts|dist|bin)(\/|$)/.test(rel)) return true;
      if (/^(package-lock\.json|\.gitignore|.*\.md)$/.test(rel)) return true;
      return false;
    },
    win32metadata: {
      CompanyName: '映刻',
      FileDescription: '映刻 · 视频解析下载与影音工具箱',
      ProductName: '映刻',
      InternalName: 'yingke',
      OriginalFilename: '映刻.exe',
      'requested-execution-level': 'asInvoker'
    }
  });
  const appDir = outDirs[0];
  console.log('[build] 应用目录:', appDir);

  // 随包 ffmpeg / ffprobe 放到 resources/bin（ffmpeg.js 的 resolveBin 优先读取这里）
  const resBin = path.join(appDir, 'resources', 'bin');
  fs.mkdirSync(resBin, { recursive: true });
  for (const name of ['ffmpeg.exe', 'ffprobe.exe']) {
    const src = path.join(ROOT, 'bin', name);
    if (!fs.existsSync(src)) throw new Error('缺少 ' + src + '，无法打包');
    fs.copyFileSync(src, path.join(resBin, name));
    console.log('[build] 已复制', name, (fs.statSync(src).size / 1048576).toFixed(1) + ' MB');
  }

  // 使用说明放到发布目录（不放进 asar）
  const readmeSrc = path.join(ROOT, 'README-Windows.txt');
  if (fs.existsSync(readmeSrc)) fs.copyFileSync(readmeSrc, path.join(appDir, '使用说明.txt'));

  // 压缩发布包
  const zipName = 'yingke-' + pkg.version + '-win32-x64.zip';
  const zipPath = path.join(DIST, zipName);
  try { fs.unlinkSync(zipPath); } catch (e) { /* ignore */ }
  console.log('[build] 正在压缩', zipName, '…');
  if (process.platform === 'darwin') {
    // 用 Python zipfile 压缩：自动为中文文件名写入 UTF-8 标志位，Windows 资源管理器解压不乱码
    const py = [
      'import os, sys, zipfile',
      'app_dir, zip_path = sys.argv[1], sys.argv[2]',
      'base = os.path.dirname(app_dir)',
      'with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:',
      '    for root, dirs, files in os.walk(app_dir):',
      '        dirs.sort()',
      '        for f in sorted(files):',
      '            full = os.path.join(root, f)',
      '            z.write(full, os.path.relpath(full, base))'
    ].join('\n');
    const r = spawnSync('python3', ['-c', py, appDir, zipPath], { stdio: 'inherit' });
    if (r.status !== 0) throw new Error('压缩失败');
  } else if (process.platform === 'win32') {
    run('powershell', ['-NoProfile', '-Command', 'Compress-Archive -Path "' + appDir + '" -DestinationPath "' + zipPath + '" -Force']);
  } else {
    run('zip', ['-r', '-q', zipPath, path.basename(appDir)], { cwd: DIST });
  }
  const zipMB = (fs.statSync(zipPath).size / 1048576).toFixed(1);
  console.log('[build] 压缩包:', zipPath, '(' + zipMB + ' MB)');

  // 生成 Windows 安装程序（NSIS）
  const setupName = 'yingke-' + pkg.version + '-win32-x64-setup.exe';
  const setupPath = path.join(DIST, setupName);
  const nsi = path.join(ROOT, 'scripts', 'installer.nsi');
  const icon = path.join(ROOT, 'assets', 'icon.ico');
  const makensis = findMakensis();
  if (!makensis) throw new Error('未找到 makensis（请安装 NSIS：macOS 执行 brew install makensis，Windows 安装 NSIS 3.x）');
  if (!fs.existsSync(icon)) throw new Error('缺少安装包图标 ' + icon);
  try { fs.unlinkSync(setupPath); } catch (e) { /* ignore */ }
  console.log('[build] 正在生成安装程序', setupName, '…');
  run(makensis, [
    '-V2',
    '-DSTAGE=' + appDir,
    '-DVERSION=' + pkg.version,
    '-DOUTFILE=' + setupPath,
    '-DICON=' + icon,
    nsi
  ], { cwd: ROOT });
  const setupMB = (fs.statSync(setupPath).size / 1048576).toFixed(1);
  console.log('[build] 完成，用时 ' + Math.round((Date.now() - t0) / 1000) + 's');
  console.log('[build] 可运行目录:', appDir);
  console.log('[build] 安装程序:', setupPath, '(' + setupMB + ' MB)');
  console.log('[build] 便携压缩包:', zipPath, '(' + zipMB + ' MB)');
})().catch((e) => {
  console.error('[build] 打包失败:', e && e.stack || e);
  process.exit(1);
});