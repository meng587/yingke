'use strict';
/* 新增能力回归：预估 / 音频增强 / 字幕烧录 / 分片压缩与续跑 */
const { app } = require('electron');
const path = require('path');
const fs = require('fs');
const { spawnSync } = require('child_process');
const os = require('os');

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'yk-feat-'));
app.setPath('userData', path.join(tmp, 'userdata'));

app.whenReady().then(async () => {
  const results = [];
  const ok = (name, cond, extra) => {
    results.push((cond ? 'PASS ' : 'FAIL ') + name + (extra ? ' :: ' + extra : ''));
    console.log(results[results.length - 1]);
  };
  const mk = (args, out) => {
    const r = spawnSync('/opt/homebrew/bin/ffmpeg', ['-hide_banner', '-y', '-loglevel', 'error', ...args, out], { encoding: 'utf8' });
    if (r.status !== 0) throw new Error('gen failed: ' + r.stderr);
    return out;
  };
  try {
    const FF = require('../src/main/ffmpeg');
    const { getStore } = require('../src/main/store');
    const store = getStore();

    const short = mk(['-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:duration=6', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=6', '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(tmp, 'short.mp4'));
    const long = mk(['-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=25:duration=65', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=65', '-c:v', 'libx264', '-preset', 'ultrafast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-shortest'], path.join(tmp, 'long.mp4'));

    const info = await FF.probe(short);
    ok('probe short', info.ok && info.hasAudio, info.error);

    const est = FF.estimateCompress(info, 'balanced');
    ok('estimate balanced', est.bytes > 0 && est.sec > 0, JSON.stringify(est));
    const orig = FF.estimateCompress(info, 'original');
    ok('estimate original <= 原体积', orig.bytes > 0 && orig.bytes <= (info.size || Infinity), JSON.stringify(orig));

    let r = await FF.audioEnhance({ input: short, mode: 'loudnorm', name: 'loud_test' });
    ok('audioEnhance loudnorm', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.audioEnhance({ input: short, mode: 'denoise', name: 'denoise_test' });
    ok('audioEnhance denoise', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.audioEnhance({ input: short, mode: 'loudnorm', targetDb: -14, name: 'loud14_test' });
    ok('audioEnhance 目标 -14 dB', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.audioEnhance({ input: short, mode: 'denoise', strength: 2, name: 'denoise_strong' });
    ok('audioEnhance 强降噪', r.ok && fs.existsSync(r.path), r.error);

    const srt = path.join(tmp, 'a.srt');
    fs.writeFileSync(srt, '1\n00:00:00,000 --> 00:00:02,000\n映刻字幕测试\n\n2\n00:00:02,500 --> 00:00:05,000\n第二行字幕\n');
    r = await FF.burnSubtitle({ input: short, subtitle: srt, fontSize: 22, name: 'sub_test' });
    ok('burnSubtitle 默认位置', r.ok && fs.existsSync(r.path), r.error);
    r = await FF.burnSubtitle({ input: short, subtitle: srt, fontSize: 22, pos: 0, name: 'sub_top_test' });
    ok('burnSubtitle 顶部位置', r.ok && fs.existsSync(r.path), r.error);
    ok('burnSubtitle', r.ok && fs.existsSync(r.path), r.error);
    if (r.ok) { const pi = await FF.probe(r.path); ok('burnSubtitle 成片可解析', pi.ok && pi.duration > 5, JSON.stringify({ d: pi.duration, v: pi.videoCodec })); }
    r = await FF.burnSubtitle({ input: short, subtitle: path.join(tmp, 'nope.srt') });
    ok('burnSubtitle 缺文件报错', !r.ok && /字幕文件不存在/.test(r.error || ''), r.error);

    /* 分片压缩：先取消（第 1 段完成后），再续跑 */
    let cancelAt = false;
    const jobId = 'feat-resume-1';
    const p1 = FF.compressResumable({
      input: long, level: 'balanced', keepAudio: true, name: 'resume_test', jobId,
      onProgress: (pct) => { if (pct >= 50 && !cancelAt) { cancelAt = true; FF.cancelJob(jobId); } }
    });
    const r1 = await p1;
    ok('分片压缩可取消并保留分片', !r1.ok && r1.cancelled && r1.resumable, JSON.stringify({ e: r1.error, done: r1.done, total: r1.total }));
    const list1 = FF.resumeList();
    ok('resumeList 有记录', list1.length >= 1, JSON.stringify(list1));

    const r2 = await FF.compressResumable({ input: long, level: 'balanced', keepAudio: true, name: 'resume_test2' });
    ok('续跑后完成', r2.ok && fs.existsSync(r2.path), r2.error);
    if (r2.ok) {
      const pi = await FF.probe(r2.path);
      ok('续跑成片时长完整', pi.ok && Math.abs(pi.duration - 65) < 3, JSON.stringify({ d: pi.duration }));
    }
    ok('完成后清理分片目录', FF.resumeList().length === 0, JSON.stringify(FF.resumeList()));

    /* 导出记录 */
    store.addExport({ path: r2.path, tool: 'compressResume' });
    ok('导出记录写入', store.exports.length >= 1 && store.exports[0].size > 0, JSON.stringify(store.exports[0]));
    store.removeExport(r2.path);
    ok('导出记录移除', store.exports.length === 0);
  } catch (e) {
    console.error('EXCEPTION', e && e.stack || e);
    results.push('FAIL exception :: ' + (e && e.message));
  }
  const fail = results.filter((x) => x.indexOf('FAIL') === 0).length;
  console.log('\n' + (results.length - fail) + '/' + results.length + ' passed');
  app.exit(fail ? 1 : 0);
});