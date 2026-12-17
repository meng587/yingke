'use strict';
const { app } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');
const http = require('http');
const crypto = require('crypto');
const { spawnSync } = require('child_process');

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'yk-dl-'));
app.setPath('userData', path.join(tmp, 'userdata'));
const FF_BIN = '/opt/homebrew/bin/ffmpeg';
const ff = (args) => { const r = spawnSync(FF_BIN, ['-hide_banner', '-y', '-loglevel', 'error', ...args], { encoding: 'utf8' }); if (r.status !== 0) throw new Error(r.stderr); };
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

app.whenReady().then(async () => {
  const results = [];
  const ok = (name, cond, extra) => { results.push((cond ? 'PASS ' : 'FAIL ') + name + (extra ? ' :: ' + extra : '')); console.log(results[results.length - 1]); };
  let server;
  try {
    const media = path.join(tmp, 'media'); fs.mkdirSync(media, { recursive: true });
    const vpath = path.join(media, 'v.mp4');
    ff(['-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=30:duration=6', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=6', '-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p', '-c:a', 'aac', '-b:a', '128k', '-shortest', vpath]);
    ff(['-f', 'lavfi', '-i', 'color=c=blue:size=120x80:duration=1', '-frames:v', '1', path.join(media, 'img.png')]);

    // ---- 普通 HLS + AES-128 ----
    const hlsDir = path.join(media, 'hls'); fs.mkdirSync(hlsDir);
    ff(['-i', vpath, '-c', 'copy', '-f', 'hls', '-hls_time', '1', '-hls_list_size', '0', '-hls_segment_filename', path.join(hlsDir, 'seg%d.ts'), path.join(hlsDir, 'raw.m3u8')]);
    const key = crypto.randomBytes(16); fs.writeFileSync(path.join(hlsDir, 'key.bin'), key);
    const rawPl = fs.readFileSync(path.join(hlsDir, 'raw.m3u8'), 'utf8').split(/\r?\n/);
    let outPl = []; let seq = 0;
    for (const line of rawPl) {
      if (!line.trim()) continue;
      if (line.startsWith('#EXT-X-ENDLIST')) continue;
      if (!line.startsWith('#')) {
        const segPath = path.join(hlsDir, line.trim());
        const data = fs.readFileSync(segPath);
        const iv = Buffer.alloc(16); iv.writeUInt32BE(seq, 12);
        const c = crypto.createCipheriv('aes-128-cbc', key, iv);
        fs.writeFileSync(segPath, Buffer.concat([c.update(data), c.final()]));
        outPl.push('#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x' + iv.toString('hex'));
        outPl.push('seg' + seq + '.ts');
        seq++;
      } else outPl.push(line);
    }
    outPl.push('#EXT-X-ENDLIST');
    fs.writeFileSync(path.join(hlsDir, 'sub.m3u8'), outPl.join('\n'));
    fs.writeFileSync(path.join(hlsDir, 'master.m3u8'), '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360\nsub.m3u8\n');

    // ---- HLS 分离音轨（master + EXT-X-MEDIA 音频）----
    const hls2 = path.join(media, 'hls2'); fs.mkdirSync(path.join(hls2, 'video'), { recursive: true }); fs.mkdirSync(path.join(hls2, 'audio'), { recursive: true });
    ff(['-i', vpath, '-an', '-c:v', 'copy', '-f', 'hls', '-hls_time', '1', '-hls_list_size', '0', '-hls_segment_filename', path.join(hls2, 'video', 'v%d.ts'), path.join(hls2, 'video', 'sub.m3u8')]);
    ff(['-i', vpath, '-vn', '-c:a', 'aac', '-b:a', '128k', '-f', 'hls', '-hls_time', '1', '-hls_list_size', '0', '-hls_segment_filename', path.join(hls2, 'audio', 'a%d.ts'), path.join(hls2, 'audio', 'sub.m3u8')]);
    fs.writeFileSync(path.join(hls2, 'master.m3u8'), '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aud",NAME="zh",DEFAULT=YES,URI="audio/sub.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,AUDIO="aud"\nvideo/sub.m3u8\n');

    // ---- DASH 式分离文件 ----
    const dash = path.join(media, 'dash'); fs.mkdirSync(dash);
    ff(['-i', vpath, '-an', '-c:v', 'copy', path.join(dash, 'video.mp4')]);
    ff(['-i', vpath, '-vn', '-c:a', 'aac', '-b:a', '128k', path.join(dash, 'audio.m4a')]);

    const mime = { '.mp4': 'video/mp4', '.m4a': 'audio/mp4', '.ts': 'video/mp2t', '.m3u8': 'application/vnd.apple.mpegurl', '.bin': 'application/octet-stream', '.png': 'image/png' };
    server = http.createServer((req, res) => {
      const u = new URL(req.url, 'http://127.0.0.1');
      let p = decodeURIComponent(u.pathname);
      let fp = path.join(media, p);
      if (!fp.startsWith(media) || !fs.existsSync(fp) || fs.statSync(fp).isDirectory()) { res.writeHead(404); res.end('nf'); return; }
      const stat = fs.statSync(fp);
      const ext = path.extname(fp);
      const headers = { 'Content-Type': mime[ext] || 'application/octet-stream', 'Accept-Ranges': 'bytes' };
      let start = 0, end = stat.size - 1;
      if (req.headers.range) {
        const m = /bytes=(\d+)-(\d*)/.exec(req.headers.range);
        if (m) { start = Number(m[1]); if (m[2]) end = Number(m[2]); }
        res.writeHead(206, Object.assign(headers, { 'Content-Range': 'bytes ' + start + '-' + end + '/' + stat.size, 'Content-Length': end - start + 1 }));
      } else res.writeHead(200, Object.assign(headers, { 'Content-Length': stat.size }));
      const slow = u.searchParams.get('slow') === '1';
      const fd = fs.openSync(fp, 'r');
      let pos = start;
      const pump = () => {
        if (pos > end) { try { fs.closeSync(fd); } catch (e) {} res.end(); return; }
        if (res.destroyed) { try { fs.closeSync(fd); } catch (e) {} return; }
        const len = Math.min(slow ? 16384 : 262144, end - pos + 1);
        const buf = Buffer.alloc(len);
        fs.readSync(fd, buf, 0, len, pos);
        pos += len;
        res.write(buf);
        if (slow) setTimeout(pump, 60); else setImmediate(pump);
      };
      pump();
    });
    await new Promise((r) => server.listen(0, '127.0.0.1', r));
    const port = server.address().port;
    const base = 'http://127.0.0.1:' + port;

    const { getStore } = require('../src/main/store');
    const { Downloader } = require('../src/main/downloader');
    const FF = require('../src/main/ffmpeg');
    const store = getStore();
    const dl = new Downloader();
    const tasks = () => store.tasks;
    const waitStatus = async (id, statuses, timeoutMs) => {
      const t0 = Date.now();
      while (Date.now() - t0 < (timeoutMs || 60000)) {
        const t = tasks().find((x) => x.id === id);
        if (t && statuses.includes(t.status)) return t;
        await sleep(120);
      }
      return tasks().find((x) => x.id === id);
    };

    // 1. 直链 + 暂停/继续/断点续传
    const t1 = dl.create({ title: '直链测试', platform: 'generic', videoUrl: base + '/v.mp4?slow=1' });
    for (let i = 0; i < 60; i++) { await sleep(100); if (t1.downloadedBytes > 20000) break; }
    const partial = t1.downloadedBytes;
    dl.pause(t1.id);
    await sleep(500);
    const afterPause = tasks().find((x) => x.id === t1.id);
    ok('direct pause', afterPause.status === 'paused' && afterPause.downloadedBytes >= partial && partial > 0, JSON.stringify({ status: afterPause.status, partial: afterPause.downloadedBytes }));
    const sizeAtPause = fs.existsSync(t1.filePath) ? fs.statSync(t1.filePath).size : 0;
    dl.resume(t1.id);
    const d1 = await waitStatus(t1.id, ['done', 'failed'], 30000);
    const i1 = d1.status === 'done' ? await FF.probe(d1.filePath) : { ok: false };
    ok('direct resume+done', d1.status === 'done' && i1.ok && i1.hasAudio && i1.width === 640 && fs.statSync(d1.filePath).size === fs.statSync(vpath).size, JSON.stringify({ status: d1.status, err: d1.error, sizeAtPause, final: d1.status === 'done' ? fs.statSync(d1.filePath).size : 0 }));

    // 2. HLS AES-128
    const t2 = dl.create({ title: 'HLS加密测试', platform: 'generic', videoUrl: base + '/hls/master.m3u8' });
    const d2 = await waitStatus(t2.id, ['done', 'failed'], 60000);
    const i2 = d2.status === 'done' ? await FF.probe(d2.filePath) : { ok: false };
    ok('hls aes-128 done', d2.status === 'done' && i2.ok && i2.hasVideo && i2.hasAudio && i2.duration > 5.5, JSON.stringify({ status: d2.status, err: d2.error, d: i2.duration, v: i2.hasVideo, a: i2.hasAudio }));

    // 3. HLS 分离音轨
    const t3 = dl.create({ title: 'HLS分离音轨', platform: 'generic', videoUrl: base + '/hls2/master.m3u8' });
    const d3 = await waitStatus(t3.id, ['done', 'failed'], 60000);
    const i3 = d3.status === 'done' ? await FF.probe(d3.filePath) : { ok: false };
    ok('hls separate audio done', d3.status === 'done' && i3.ok && i3.hasVideo && i3.hasAudio && i3.duration > 5.5, JSON.stringify({ status: d3.status, err: d3.error, d: i3.duration, v: i3.hasVideo, a: i3.hasAudio }));

    // 4. DASH 合流
    const t4 = dl.create({ title: 'DASH测试', platform: 'generic', videoUrl: base + '/dash/video.mp4', audioUrl: base + '/dash/audio.m4a' });
    const d4 = await waitStatus(t4.id, ['done', 'failed'], 60000);
    const i4 = d4.status === 'done' ? await FF.probe(d4.filePath) : { ok: false };
    ok('dash mux done', d4.status === 'done' && i4.ok && i4.hasVideo && i4.hasAudio && i4.duration > 5.5, JSON.stringify({ status: d4.status, err: d4.error, d: i4.duration, v: i4.hasVideo, a: i4.hasAudio }));

    // 5. 图片任务
    const t5 = dl.create({ title: '图片测试', platform: 'generic', images: ['x'] }, { url: base + '/img.png', kind: 'image', imageIndex: 0 });
    const d5 = await waitStatus(t5.id, ['done', 'failed'], 20000);
    ok('image download', d5.status === 'done' && fs.existsSync(d5.filePath) && fs.statSync(d5.filePath).size > 100, JSON.stringify({ status: d5.status, err: d5.error }));

    // 6. 清理已完成
    const removed = dl.clearFinished();
    ok('clearFinished', removed === 5 && store.tasks.length === 0, 'removed=' + removed);
  } catch (e) {
    console.log('TEST ERROR', e && e.stack || e);
    results.push('FAIL exception');
  }
  if (server) server.close();
  console.log('RESULTS', results.filter((x) => x.startsWith('FAIL')).length, 'fails /', results.length);
  app.exit(results.some((x) => x.startsWith('FAIL')) ? 1 : 0);
});
