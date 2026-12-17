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

    r = await FF.editorExport({ input: v1, name: 'editor_cut', segments: [{ s: 1, e: 2 }], resolution: '480' });
    ok('editor single 480p', r.ok, r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('editor 480p dims', pi.height === 270, pi.width + 'x' + pi.height); }

    console.log('RESULTS', results.filter(x => x.startsWith('FAIL')).length, 'fails /', results.length);
  } catch (e) {
    console.log('TEST ERROR', e && e.stack || e);
  }
  app.exit(results.some(x => x.startsWith('FAIL')) ? 1 : 0);
});
