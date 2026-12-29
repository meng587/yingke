'use strict';
const { app } = require('electron');
const path = require('path');
const fs = require('fs');
const { execFileSync, spawnSync } = require('child_process');
const os = require('os');

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'yk-test-'));
app.setPath('userData', path.join(tmp, 'userdata'));

app.whenReady().then(async () => {
  const results = [];
  const ok = (name, cond, extra) => { results.push((cond ? 'PASS ' : 'FAIL ') + name + (extra ? ' :: ' + extra : '')); console.log(results[results.length - 1]); };
  try {
    const FF = require('../src/main/ffmpeg');
    const { getStore } = require('../src/main/store');
    const store = getStore();
    const mk = (args, out) => {
      const r = spawnSync('/opt/homebrew/bin/ffmpeg', ['-hide_banner', '-y', '-loglevel', 'error', ...args, out], { encoding: 'utf8' });
      if (r.status !== 0) throw new Error('gen failed: ' + r.stderr);
      return out;
    };
    const v1 = mk(['-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:duration=4', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=4', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(tmp, 'v1.mp4'));
    const v2 = mk(['-f', 'lavfi', '-i', 'testsrc=size=480x270:rate=25:duration=3', '-f', 'lavfi', '-i', 'sine=frequency=660:duration=3', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(tmp, 'v2.mp4'));
    const pip = mk(['-f', 'lavfi', '-i', 'color=c=red:size=160x120:rate=30:duration=4', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-an'], path.join(tmp, 'pip.mp4'));
    const bgm = mk(['-f', 'lavfi', '-i', 'sine=frequency=220:duration=6', '-c:a', 'aac'], path.join(tmp, 'bgm.m4a'));

    const info = await FF.probe(v1);
    ok('probe', info.ok && info.width === 640 && info.height === 360 && info.hasAudio, JSON.stringify({ d: info.duration, w: info.width, h: info.height }));

    let r = await FF.clip({ input: v1, start: 0.5, end: 2.0, name: 'clip_test' });
    ok('clip', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.compress({ input: v1, level: 'balanced', keepAudio: true, name: 'comp_test' });
    ok('compress balanced', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.compress({ input: v1, level: 'small', keepAudio: false, name: 'comp_small' });
    ok('compress small no-audio', r.ok && fs.existsSync(r.path), r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('compress small result', pi.height <= 480 && !pi.hasAudio, JSON.stringify({ h: pi.height, a: pi.hasAudio })); }

    r = await FF.convert({ input: v1, format: 'flv', name: 'conv_test' });
    ok('convert flv', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.convert({ input: v1, format: 'm4a', name: 'conv_audio' });
    ok('convert m4a', r.ok && fs.existsSync(r.path), r.error);

    r = await FF.crop({ input: v1, x: 40, y: 20, w: 320, h: 180, name: 'crop_test' });
    ok('crop', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('crop dims', pi.width === 320 && pi.height === 180, pi.width + 'x' + pi.height); }

    r = await FF.cover({ input: v1, time: 1.2, name: 'cover_test' });
    ok('cover', r.ok && fs.existsSync(r.path), r.error);

    r = await FF.concat({ name: 'concat_copy', clips: [{ path: v1, start: 0, end: 0, mute: false }, { path: v2, start: 0, end: 0, mute: false }] });
    ok('concat mixed (reencode)', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('concat mixed duration', pi.duration > 6.5 && pi.duration < 7.6, String(pi.duration)); }
    r = await FF.concat({ name: 'concat_copy2', clips: [{ path: v1, start: 0, end: 0, mute: false }, { path: v1, start: 0, end: 0, mute: false }] });
    ok('concat same (copy)', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('concat copy duration', pi.duration > 7.5 && pi.duration < 8.6, String(pi.duration)); }
    r = await FF.concat({ name: 'concat_trim', clips: [{ path: v1, start: 1, end: 2.5, mute: true }, { path: v2, start: 0.5, end: 2, mute: false }] });
    ok('concat trim+mute', r.ok, r.error);

    r = await FF.watermark({ input: v1, name: 'wm_test', boxes: [
      { x: 20, y: 20, w: 160, h: 60, t0: 0, t1: 0, mode: 'mosaic', strength: 8 },
      { x: 400, y: 250, w: 180, h: 70, t0: 1, t1: 3, mode: 'blur', strength: 5 },
      { x: 500, y: 20, w: 100, h: 40, t0: 0, t1: 0, mode: 'erase', strength: 8 }
    ] });
    ok('watermark multi', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('watermark duration', Math.abs(pi.duration - 4) < 0.3, String(pi.duration)); }

    r = await FF.editorExport({
      input: v1, name: 'editor_full',
      segments: [{ s: 0, e: 2 }, { s: 2.5, e: 4 }],
      resolution: '720', fps: 30, bitrate: 'mid',
      cropRatio: '1:1', rotate: 0, mirror: true,
      speed: 2, muted: false, volume: 1.5,
      filterKey: 'warm', filterStrength: 80,
      texts: [
        { text: '你好 Windows 映刻 ✨', x: 0.5, y: 0.2, size: 0.08, color: '#FFD84D', startMs: 0, endMs: 0 },
        { text: '字幕测试', x: 0.5, y: 0.85, size: 0.06, color: '#FFFFFF', startMs: 0, endMs: 1200 }
      ],
      pip: { path: pip, x: 0.68, y: 0.06, scale: 0.3 },
      bgm: { path: bgm, volume: 0.3 }
    });
    ok('editor full (2seg speed crop mirror filter text pip bgm)', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor full result', pi.ok && pi.hasAudio && pi.duration > 1.5 && pi.duration < 2.2, JSON.stringify({ w: pi.width, h: pi.height, d: pi.duration, a: pi.hasAudio })); }

    r = await FF.editorExport({ input: v1, name: 'editor_rot', segments: [{ s: 0, e: 1 }], rotate: 90, speed: 0.5, muted: true });
    ok('editor rotate 90 slow muted', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor rotate result', pi.displayWidth < pi.displayHeight || pi.width < pi.height, JSON.stringify({ w: pi.width, h: pi.height, rot: pi.rotation, a: pi.hasAudio })); }

    r = await FF.editorExport({ input: v1, name: 'editor_cut', segments: [{ s: 1, e: 2 }], resolution: '480', allowUpscale: true });
    ok('editor single 480p', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor 480p dims', pi.height === 480, pi.width + 'x' + pi.height); }

    // v1.0.15 新能力回归：留缝黑场 / 多路画中画 / 旋转文字 / 裁切遮罩
    r = await FF.editorExport({ input: v1, name: 'editor_gap', segments: [{ s: 0, e: 1 }, { s: 1, e: 2, gapBeforeMs: 1000 }], resolution: 'source' });
    ok('editor gap black', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor gap duration ~3s', pi.ok && Math.abs(pi.duration - 3) < 0.35, String(pi.duration)); }

    r = await FF.editorExport({ input: v1, name: 'editor_multipip', segments: [{ s: 0, e: 2 }], resolution: 'source', muted: true,
      pips: [
        { path: pip, x: 0.05, y: 0.05, scale: 0.28, startMs: 0, endMs: 0 },
        { path: pip, x: 0.62, y: 0.55, scale: 0.22, startMs: 500, endMs: 1500 }
      ] });
    ok('editor multi-pip 2x', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor multi-pip result', pi.ok && pi.width === 640 && pi.height === 360 && Math.abs(pi.duration - 2) < 0.3, JSON.stringify({ w: pi.width, h: pi.height, d: pi.duration })); }

    r = await FF.editorExport({ input: v1, name: 'editor_rottext', segments: [{ s: 0, e: 2 }], resolution: 'source', muted: true,
      texts: [
        { text: '旋转 30 度', x: 0.5, y: 0.25, size: 0.08, color: '#FFD84D', startMs: 0, endMs: 0, rot: 30 },
        { text: '竖排 -90', x: 0.2, y: 0.7, size: 0.07, color: '#FFFFFF', startMs: 0, endMs: 0, rot: -90 }
      ] });
    ok('editor rotated text export', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor rotated text result', pi.ok && Math.abs(pi.duration - 2) < 0.3, JSON.stringify({ d: pi.duration })); }

    r = await FF.editorExport({ input: v1, name: 'editor_crop169', segments: [{ s: 0, e: 1 }], resolution: 'source', muted: true, cropRatio: '16:9' });
    ok('editor crop 16:9', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor crop 16:9 dims', pi.ok && pi.width === 640 && pi.height === 360, pi.width + 'x' + pi.height); }

    // 1.0.26：亮度/对比度/饱和度调色 + 旋转后按最终方向取画幅
    r = await FF.editorExport({ input: v1, name: 'editor_adjust', segments: [{ s: 0, e: 1 }], resolution: 'source', muted: true,
      filterKey: 'vivid', filterStrength: 80, adjust: { brightness: 0.12, contrast: 15, saturation: 10 } });
    ok('editor adjust (brightness/contrast/saturation)', r.ok, r.error);
    r = await FF.editorExport({ input: v1, name: 'editor_rot_crop169', segments: [{ s: 0, e: 1 }], resolution: 'source', muted: true,
      rotate: 90, cropRatio: '16:9', adjust: { brightness: 0, contrast: 10, saturation: 0 } });
    ok('editor rotate 90 + final 16:9 crop', r.ok, r.error);
    if (r.ok) {
      const pi = await FF.probe(r.path);
      ok('editor rotate+crop final landscape 16:9', pi.ok && pi.displayWidth > pi.displayHeight, JSON.stringify({ w: pi.displayWidth || pi.width, h: pi.displayHeight || pi.height }));
    }

    // 取消任务清理回归：杀掉进程后不能把半成品文件留在输出目录
    const outCancel = path.join(tmp, 'cancel_partial.mp4');
    const cancelJobId = 'cancel_cleanup_regression';
    const cancelPromise = FF.runFF([
      '-f', 'lavfi', '-i', 'testsrc2=size=1280x720:rate=30:duration=30',
      '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-an', outCancel
    ], { jobId: cancelJobId, duration: 30, outFile: outCancel });
    let cancelCreated = false;
    for (let i = 0; i < 80; i++) {
      await new Promise((res) => setTimeout(res, 50));
      if (fs.existsSync(outCancel)) { cancelCreated = true; break; }
    }
    FF.cancelJob(cancelJobId);
    const cancelRes = await cancelPromise;
    ok('cancel job returns cancelled', cancelRes.cancelled && cancelRes.error === '已取消', JSON.stringify(cancelRes));
    ok('cancel removes partial output', cancelCreated && !fs.existsSync(outCancel), JSON.stringify({ created: cancelCreated, exists: fs.existsSync(outCancel) }));

    console.log('RESULTS', results.filter(x => x.startsWith('FAIL')).length, 'fails /', results.length);
  } catch (e) {
    console.log('TEST ERROR', e && e.stack || e);
  }
  app.exit(results.some(x => x.startsWith('FAIL')) ? 1 : 0);
});
