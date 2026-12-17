'use strict';
/**
 * 内置自检：使用随包 ffmpeg/ffprobe 回归全部媒体处理能力
 * 用法（打包后的 exe 或开发环境）：
 *   electron . --self-test [工作目录]
 *   "映刻.exe" --self-test [工作目录]
 * 结果写入 <工作目录>/selftest-report.json
 */
const fs = require('fs');
const path = require('path');
const os = require('os');
const { spawnSync } = require('child_process');
const FF = require('./ffmpeg');
const { getStore } = require('./store');
const Updater = require('./updater');

async function runSelfTest(workDir) {
  workDir = workDir || path.join(os.tmpdir(), 'yingke-selftest');
  fs.mkdirSync(workDir, { recursive: true });
  const media = path.join(workDir, 'media');
  fs.rmSync(media, { recursive: true, force: true });
  fs.mkdirSync(media, { recursive: true });
  const { FFMPEG, FFPROBE } = FF.getBinaries();
  const results = [];
  const ok = (name, cond, extra) => {
    results.push({ name, pass: !!cond, detail: extra === undefined ? '' : String(extra) });
  };
  const mk = (args, out) => {
    const r = spawnSync(FFMPEG, ['-hide_banner', '-y', '-loglevel', 'error', ...args, out], { encoding: 'utf8' });
    if (r.status !== 0) throw new Error('生成测试素材失败: ' + (r.stderr || '').slice(-300));
    return out;
  };
  try {
    const ver = spawnSync(FFMPEG, ['-hide_banner', '-version'], { encoding: 'utf8' });
    const filterList = spawnSync(FFMPEG, ['-hide_banner', '-filters'], { encoding: 'utf8' });
    ok('ffmpeg 可用', ver.status === 0, (ver.stdout || '').split(/\r?\n/)[0]);
    ok('ffprobe 可用', spawnSync(FFPROBE, ['-version'], { encoding: 'utf8' }).status === 0);
    ok('ffmpeg 含 drawtext 滤镜', /\bdrawtext\b/.test(filterList.stdout || ''));

    const v1 = mk(['-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:duration=4', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=4',
      '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(media, 'v1.mp4'));
    const v2 = mk(['-f', 'lavfi', '-i', 'testsrc=size=480x270:rate=25:duration=3', '-f', 'lavfi', '-i', 'sine=frequency=660:duration=3',
      '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(media, 'v2.mp4'));
    const pip = mk(['-f', 'lavfi', '-i', 'color=c=red:size=160x120:rate=30:duration=4', '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-an'], path.join(media, 'pip.mp4'));
    const bgm = mk(['-f', 'lavfi', '-i', 'sine=frequency=220:duration=6', '-c:a', 'aac'], path.join(media, 'bgm.m4a'));

    const info = await FF.probe(v1);
    ok('probe', info.ok && info.width === 640 && info.height === 360 && info.hasAudio, JSON.stringify({ d: info.duration, w: info.width, h: info.height }));

    let r = await FF.clip({ input: v1, start: 0.5, end: 2.0, name: 'st_clip' });
    ok('clip 无损剪切', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.compress({ input: v1, level: 'balanced', keepAudio: true, name: 'st_comp' });
    ok('compress 压缩', r.ok, r.error);
    r = await FF.convert({ input: v1, format: 'flv', name: 'st_conv' });
    ok('convert 转 FLV', r.ok, r.error);
    r = await FF.convert({ input: v1, format: 'm4a', name: 'st_m4a' });
    ok('convert 提取 M4A', r.ok, r.error);
    r = await FF.crop({ input: v1, x: 40, y: 20, w: 320, h: 180, name: 'st_crop' });
    ok('crop 裁剪', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('crop 尺寸', pi.width === 320 && pi.height === 180, pi.width + 'x' + pi.height); }
    r = await FF.cover({ input: v1, time: 1.2, name: 'st_cover' });
    ok('cover 封面', r.ok && fs.existsSync(r.path), r.error);

    r = await FF.concat({ name: 'st_concat_re', jobId: 'st1', clips: [{ path: v1, start: 0, end: 0, mute: false }, { path: v2, start: 0, end: 0, mute: false }] });
    ok('concat 重编码拼接', r.ok, r.error);
    r = await FF.concat({ name: 'st_concat_copy', jobId: 'st2', clips: [{ path: v1, start: 0, end: 0, mute: false }, { path: v1, start: 0, end: 0, mute: false }] });
    ok('concat 无损拼接', r.ok, r.error);

    r = await FF.watermark({ input: v1, name: 'st_wm', jobId: 'st3', boxes: [
      { x: 20, y: 20, w: 160, h: 60, t0: 0, t1: 0, mode: 'mosaic', strength: 8 },
      { x: 400, y: 250, w: 180, h: 70, t0: 1, t1: 3, mode: 'blur', strength: 5 },
      { x: 500, y: 20, w: 100, h: 40, t0: 0, t1: 0, mode: 'erase', strength: 8 }
    ] });
    ok('watermark 去水印（马赛克/模糊/抹除）', r.ok, r.error);

    r = await FF.editorExport({
      input: v1, name: 'st_editor', jobId: 'st4',
      segments: [{ s: 0, e: 2 }, { s: 2.5, e: 4 }],
      resolution: '720', fps: 30, bitrate: 'mid', cropRatio: '1:1', rotate: 0, mirror: true,
      speed: 2, muted: false, volume: 1.5, filterKey: 'warm', filterStrength: 80,
      texts: [
        { text: '你好 Windows 映刻', x: 0.5, y: 0.2, size: 0.08, color: '#FFD84D', startMs: 0, endMs: 0 },
        { text: '字幕测试 Subtitle', x: 0.5, y: 0.85, size: 0.06, color: '#FFFFFF', startMs: 0, endMs: 1200 }
      ],
      pip: { path: pip, x: 0.68, y: 0.06, scale: 0.3 },
      bgm: { path: bgm, volume: 0.3 }
    });
    ok('editor 全功能导出（分段/变速/裁剪/镜像/滤镜/文字/画中画/配乐）', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor 导出结果校验', pi.ok && pi.hasAudio && pi.duration > 1.5 && pi.duration < 2.3, JSON.stringify({ w: pi.width, h: pi.height, d: pi.duration, a: pi.hasAudio })); }

    r = await FF.editorExport({ input: v1, name: 'st_editor_rot', jobId: 'st5', segments: [{ s: 0, e: 1 }], rotate: 90, speed: 0.5, muted: true });
    ok('editor 旋转 90° + 慢放 + 静音', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor 旋转结果校验', pi.width < pi.height && !pi.hasAudio, JSON.stringify({ w: pi.width, h: pi.height, a: pi.hasAudio })); }

    // 文字渲染像素校验：带与不带文字的画面应当不同
    r = await FF.editorExport({ input: v1, name: 'st_notxt', jobId: 'st6', segments: [{ s: 0, e: 1 }], muted: true });
    let r2 = await FF.editorExport({ input: v1, name: 'st_txt', jobId: 'st7', segments: [{ s: 0, e: 1 }], muted: true, texts: [{ text: '映刻 TEST', x: 0.5, y: 0.5, size: 0.2, color: '#FFFFFF', startMs: 0, endMs: 0 }] });
    if (r.ok && r2.ok) {
      const fA = path.join(media, 'fa.png'), fB = path.join(media, 'fb.png');
      spawnSync(FFMPEG, ['-hide_banner', '-y', '-loglevel', 'error', '-ss', '0.5', '-i', r.path, '-frames:v', '1', '-f', 'md5', '-'], { encoding: 'utf8' });
      const hA = spawnSync(FFMPEG, ['-hide_banner', '-y', '-loglevel', 'error', '-ss', '0.5', '-i', r.path, '-frames:v', '1', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], { maxBuffer: 64 * 1024 * 1024 }).stdout;
      const hB = spawnSync(FFMPEG, ['-hide_banner', '-y', '-loglevel', 'error', '-ss', '0.5', '-i', r2.path, '-frames:v', '1', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], { maxBuffer: 64 * 1024 * 1024 }).stdout;
      let diff = 0;
      if (hA && hB) { const n = Math.min(hA.length, hB.length); for (let i = 0; i < n; i += 97) { if (Math.abs(hA[i] - hB[i]) > 30) diff++; } }
      ok('editor 文字实际渲染到画面', hA && hB && hA.length === hB.length && diff > 10, 'diffSamples=' + diff);
    } else {
      ok('editor 文字实际渲染到画面', false, '导出失败');
    }

    // 应用内更新（离线逻辑检查）
    ok('updater 版本比较', Updater.compareVersions('1.0.5', '1.0.4') === 1 && Updater.compareVersions('1.0.5', '1.0.5') === 0 && Updater.compareVersions('1.0.4', '1.0.5') === -1 && Updater.compareVersions('v1.1.0', '1.0.9') === 1);
    let um = null, umErr = '';
    try {
      um = Updater.normalizeManifest(JSON.stringify({ version: 'v1.0.6', notes: '测试更新', assets: { 'win32-x64': { file: 'yingke-1.0.6-win32-x64.zip', size: 123, sha256: 'AB', urls: ['https://example.com/a.zip'] } } }));
    } catch (e) { umErr = e.message; }
    const ua = Updater.pickAsset(um, 'win32', 'x64');
    ok('updater 清单解析与资产选择', !!um && um.version === '1.0.6' && !!ua && ua.file === 'yingke-1.0.6-win32-x64.zip' && ua.sha256 === 'ab' && ua.urls.length === 1, umErr);
    let badManifestRejected = false;
    try { Updater.normalizeManifest('{"version":"1.0.6"}'); } catch (e) { badManifestRejected = true; }
    ok('updater 拒绝无效清单', badManifestRejected);
    const fakeStage = path.join(workDir, 'stage-test');
    fs.mkdirSync(path.join(fakeStage, 'yingke-win-test'), { recursive: true });
    fs.writeFileSync(path.join(fakeStage, 'yingke-win-test', 'yingke.exe'), 'x');
    ok('updater 定位应用根目录', Updater.findAppRoot(fakeStage, 'yingke.exe') === path.join(fakeStage, 'yingke-win-test'));
    const ups = Updater.buildInstallScript();
    ok('updater 安装脚本生成', ups.includes('robocopy.exe') && ups.includes('$WaitPid') && ups.includes('--updated'));
    const upl = Updater.buildLauncherScript('powershell.exe', ['-File', 'apply-update.ps1', '-TargetDir', 'C:\\Program Files\\映刻']);
    ok('updater 启动脚本生成', upl.includes('Start-Process') && upl.includes('apply-update.ps1') && upl.toLowerCase().includes('powershell'), upl.slice(0, 200));
  } catch (e) {
    ok('自检异常', false, e && e.stack || e);
  }
  const out = { time: new Date().toISOString(), platform: process.platform, arch: process.arch, electron: process.versions.electron, total: results.length, failed: results.filter((x) => !x.pass).length, results };
  try { getStore().saveNow(); } catch (e) { /* ignore */ }
  return out;
}

module.exports = { runSelfTest };