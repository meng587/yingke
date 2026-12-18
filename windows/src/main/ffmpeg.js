'use strict';
/**
 * 媒体处理层：ffmpeg / ffprobe 封装
 * 对应鸿蒙版 NativeTool + media_edit / media_scale / avc_mp4 等原生能力：
 * 无损剪切、压缩、转封装、裁剪、封面、拼接、去水印、完整剪辑导出
 */
const fs = require('fs');
const path = require('path');
const { spawn } = require('child_process');
const { getStore } = require('./store');

function resolveBin(name) {
  const isWin = process.platform === 'win32';
  const exe = isWin ? name + '.exe' : name;
  const candidates = [];
  if (process.resourcesPath) candidates.push(path.join(process.resourcesPath, 'bin', exe));
  candidates.push(path.join(__dirname, '..', '..', 'bin', exe));
  for (const c of candidates) {
    try { if (fs.existsSync(c)) return c; } catch (e) { /* ignore */ }
  }
  if (!isWin) {
    if (name === 'ffmpeg') return process.env.FFMPEG_PATH || '/opt/homebrew/bin/ffmpeg';
    return process.env.FFPROBE_PATH || '/opt/homebrew/bin/ffprobe';
  }
  return exe;
}

let FFMPEG = resolveBin('ffmpeg');
let FFPROBE = resolveBin('ffprobe');

const jobs = new Map(); // jobId -> { child, cancelled }

function cancelJob(jobId) {
  const j = jobs.get(jobId);
  if (j) {
    j.cancelled = true;
    try { j.child.kill('SIGKILL'); } catch (e) { /* ignore */ }
  }
}

/** 运行 ffprobe，返回媒体信息 */
function probe(file) {
  return new Promise((resolve) => {
    try {
      if (!fs.existsSync(file)) { resolve({ ok: false, error: '文件不存在' }); return; }
    } catch (e) { resolve({ ok: false, error: '文件不存在' }); return; }
    const args = ['-v', 'error', '-print_format', 'json', '-show_format', '-show_streams', file];
    const p = spawn(FFPROBE, args);
    let out = '', err = '';
    p.stdout.on('data', (d) => { out += d.toString(); });
    p.stderr.on('data', (d) => { err += d.toString(); });
    p.on('error', (e) => resolve({ ok: false, error: 'ffprobe 启动失败: ' + e.message }));
    p.on('close', () => {
      try {
        const j = JSON.parse(out);
        const fmt = j.format || {};
        const streams = j.streams || [];
        const v = streams.find((s) => s.codec_type === 'video') || null;
        const a = streams.find((s) => s.codec_type === 'audio') || null;
        let width = v ? Number(v.width || 0) : 0;
        let height = v ? Number(v.height || 0) : 0;
        let rotation = 0;
        if (v && v.tags && v.tags.rotate) rotation = Number(v.tags.rotate) || 0;
        if (v && Array.isArray(v.side_data_list)) {
          for (const sd of v.side_data_list) {
            if (sd.rotation !== undefined) rotation = Number(sd.rotation) || 0;
          }
        }
        let fps = 0;
        if (v && v.r_frame_rate) {
          const parts = String(v.r_frame_rate).split('/');
          const n = Number(parts[0]), d = Number(parts[1] || 1);
          if (d > 0 && n > 0) fps = Math.round(n / d * 100) / 100;
        }
        let audioBitrate = 0;
        if (a && a.bit_rate) audioBitrate = Number(a.bit_rate) || 0;
        const displayWidth = Math.abs(rotation) === 90 || Math.abs(rotation) === 270 ? height : width;
        const displayHeight = Math.abs(rotation) === 90 || Math.abs(rotation) === 270 ? width : height;
        resolve({
          ok: true,
          duration: Number(fmt.duration || (v && v.duration) || 0),
          size: Number(fmt.size || 0),
          bitrate: Number(fmt.bit_rate || 0),
          width, height, rotation, displayWidth, displayHeight,
          fps,
          videoCodec: v ? v.codec_name : '',
          audioCodec: a ? a.codec_name : '',
          pixFmt: v ? v.pix_fmt : '',
          hasVideo: !!v,
          hasAudio: !!a,
          sampleRate: a ? Number(a.sample_rate || 0) : 0,
          channels: a ? Number(a.channels || 0) : 0,
          audioBitrate,
          videoBitrate: v && v.bit_rate ? Number(v.bit_rate) : 0
        });
      } catch (e) {
        resolve({ ok: false, error: 'ffprobe 解析失败 ' + (err || e.message).slice(0, 200) });
      }
    });
  });
}

/**
 * 运行 ffmpeg。opts: { jobId, duration, onProgress, captureOut }
 * 返回 { ok, error, cancelled }
 */
function runFF(args, opts) {
  opts = opts || {};
  const full = ['-hide_banner', '-y', '-nostats', '-progress', 'pipe:1', '-loglevel', 'error'].concat(args);
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(FFMPEG, full, { windowsHide: true });
    } catch (e) {
      resolve({ ok: false, error: 'ffmpeg 启动失败: ' + e.message, cancelled: false });
      return;
    }
    const rec = { child, cancelled: false };
    if (opts.jobId) jobs.set(opts.jobId, rec);
    let stdoutBuf = '', stderrBuf = '';
    child.stdout.on('data', (d) => {
      stdoutBuf += d.toString();
      const lines = stdoutBuf.split('\n');
      stdoutBuf = lines.pop();
      for (const line of lines) {
        const s = line.trim();
        if (s.startsWith('out_time_ms=')) {
          const us = parseInt(s.slice(12), 10);
          if (opts.duration > 0 && opts.onProgress && !Number.isNaN(us)) {
            const sec = us / 1e6;
            const pct = Math.max(0, Math.min(99, Math.round(sec / opts.duration * 100)));
            opts.onProgress(pct);
          }
        }
      }
    });
    child.stderr.on('data', (d) => {
      stderrBuf += d.toString();
      if (stderrBuf.length > 4000) stderrBuf = stderrBuf.slice(-3000);
    });
    child.on('error', (e) => {
      if (opts.jobId) jobs.delete(opts.jobId);
      resolve({ ok: false, error: 'ffmpeg 启动失败: ' + e.message, cancelled: rec.cancelled });
    });
    child.on('close', (code) => {
      if (opts.jobId) jobs.delete(opts.jobId);
      if (rec.cancelled) { resolve({ ok: false, error: '已取消', cancelled: true }); return; }
      if (code === 0) {
        if (opts.onProgress) opts.onProgress(100);
        resolve({ ok: true, error: '', cancelled: false });
      } else {
        resolve({ ok: false, error: (stderrBuf || ('ffmpeg 退出码 ' + code)).trim().slice(-600), cancelled: false });
      }
    });
  });
}

function even(n) { n = Math.round(n); return n % 2 === 0 ? n : n - 1; }
function clamp(v, a, b) { return Math.max(a, Math.min(b, v)); }

function fontFile() {
  const cands = process.platform === 'win32'
    ? ['C:/Windows/Fonts/msyh.ttc', 'C:/Windows/Fonts/msyhbd.ttc', 'C:/Windows/Fonts/simhei.ttf', 'C:/Windows/Fonts/simsun.ttc']
    : ['/System/Library/Fonts/STHeiti Medium.ttc', '/System/Library/Fonts/Supplemental/Arial Unicode.ttf', '/System/Library/Fonts/PingFang.ttc', '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'];
  for (const c of cands) {
    try { if (fs.existsSync(c)) return c; } catch (e) { /* ignore */ }
  }
  return cands[0];
}

/** filtergraph 引号内路径：统一斜杠、剔除单引号、转义冒号（兼容 ffmpeg 4.1 Windows 盘符解析） */
function fgPath(p) {
  return String(p || '').replace(/\\/g, '/').replace(/'/g, '').replace(/:/g, '\\:');
}

/** ffmpeg 并发安全时间转义 */
function fgVal(s) { return String(s).replace(/\\/g, '\\\\').replace(/:/g, '\\:').replace(/'/g, "\\'"); }

function cleanName(s) {
  return String(s || 'output').replace(/[\\/:*?"<>|\r\n\t]/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 60) || 'output';
}

/* ---------------- 基础工具 ---------------- */

/** 无损剪切（流复制，关键帧对齐） */
async function clip(opts) {
  const st = getStore();
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_剪切')) + '.mp4');
  const start = Math.max(0, Number(opts.start) || 0);
  const dur = Math.max(0.1, (Number(opts.end) || 0) - start);
  const args = ['-ss', start.toFixed(3), '-i', opts.input, '-t', dur.toFixed(3),
    '-c', 'copy', '-avoid_negative_ts', 'make_zero', '-movflags', '+faststart', out];
  const r = await runFF(args, { jobId: opts.jobId, onProgress: opts.onProgress });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 压缩：levels original / balanced / small */
async function compress(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const level = opts.level || 'balanced';
  const suffix = level === 'original' ? '原画压缩' : (level === 'balanced' ? '720P压缩' : '480P压缩');
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + suffix)) + '.mp4');
  const args = ['-i', opts.input];
  const vf = [];
  if (level === 'balanced' && info.displayHeight > 720) vf.push('scale=-2:720');
  if (level === 'small' && info.displayHeight > 480) vf.push('scale=-2:480');
  if (vf.length) args.push('-vf', vf.join(','));
  args.push('-c:v', 'libx264', '-pix_fmt', 'yuv420p');
  if (level === 'original') args.push('-preset', 'medium', '-crf', '20');
  else if (level === 'balanced') args.push('-preset', 'veryfast', '-b:v', '2200k', '-maxrate', '2600k', '-bufsize', '4000k');
  else args.push('-preset', 'veryfast', '-b:v', '900k', '-maxrate', '1100k', '-bufsize', '1800k');
  if (opts.keepAudio !== false && info.hasAudio) {
    if (level === 'original') args.push('-c:a', 'aac', '-b:a', '192k');
    else if (level === 'balanced') args.push('-c:a', 'aac', '-b:a', '128k');
    else args.push('-c:a', 'aac', '-b:a', '96k');
  } else {
    args.push('-an');
  }
  args.push('-movflags', '+faststart', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 转封装：mp4 / flv / m4a */
async function convert(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const fmt = opts.format || 'mp4';
  const stem = cleanName(opts.name || path.parse(opts.input).name);
  const out = st.outPath(stem + (fmt === 'm4a' ? '.m4a' : (fmt === 'flv' ? '.flv' : '_转MP4.mp4')));
  let args;
  if (fmt === 'm4a') {
    if (!info.hasAudio) return { ok: false, error: '该文件没有音频轨' };
    args = ['-i', opts.input, '-vn', '-c:a', 'aac', '-b:a', '192k', out];
  } else if (fmt === 'flv') {
    args = ['-i', opts.input, '-c', 'copy', '-f', 'flv', out];
  } else {
    args = ['-i', opts.input, '-c', 'copy', '-movflags', '+faststart', out];
  }
  let r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress });
  if (!r.ok && fmt === 'flv' && !r.cancelled) {
    // FLV 不兼容的编码：重编码兜底
    try { fs.unlinkSync(out); } catch (e) { /* ignore */ }
    const args2 = ['-i', opts.input, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-pix_fmt', 'yuv420p'];
    if (info.hasAudio) args2.push('-c:a', 'aac', '-b:a', '128k');
    args2.push('-f', 'flv', out);
    r = await runFF(args2, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress });
  }
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 裁剪画幅 */
async function crop(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const W = info.displayWidth, H = info.displayHeight;
  let w = even(clamp(Number(opts.w) || W, 2, W));
  let h = even(clamp(Number(opts.h) || H, 2, H));
  let x = even(clamp(Number(opts.x) || 0, 0, W - w));
  let y = even(clamp(Number(opts.y) || 0, 0, H - h));
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + w + 'x' + h)) + '.mp4');
  const vf = 'crop=' + w + ':' + h + ':' + x + ':' + y;
  const args = ['-i', opts.input, '-vf', vf, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p'];
  if (info.hasAudio) args.push('-c:a', 'copy');
  args.push('-movflags', '+faststart', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 取封面帧为 PNG */
async function cover(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const t = clamp(Number(opts.time) || 0, 0, Math.max(0, info.duration - 0.05));
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_封面')) + '.png');
  const args = ['-ss', t.toFixed(3), '-i', opts.input, '-frames:v', '1', out];
  const r = await runFF(args, { jobId: opts.jobId });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 拼接多个片段（自动判断能否无损 concat copy，否则统一规格重编码） */
async function concat(opts) {
  const st = getStore();
  const clips = (opts.clips || []).filter((c) => c && c.path);
  if (clips.length === 0) return { ok: false, error: '没有片段' };
  if (clips.length === 1) return clip({ input: clips[0].path, start: clips[0].start || 0, end: clips[0].end || 999999, jobId: opts.jobId, onProgress: opts.onProgress, name: opts.name });
  const infos = [];
  for (const c of clips) {
    const info = await probe(c.path);
    if (!info.ok) return { ok: false, error: '无法读取片段: ' + path.basename(c.path) };
    infos.push(info);
  }
  const out = st.outPath(cleanName(opts.name || (path.parse(clips[0].path).name + '_拼接')) + '.mp4');
  const full = clips.every((c, i) => !(c.start > 0.05) && !(c.end > 0 && c.end < infos[i].duration - 0.05) && !c.mute);
  const same = infos.every((x) => x.width === infos[0].width && x.height === infos[0].height &&
    x.videoCodec === infos[0].videoCodec && x.audioCodec === infos[0].audioCodec && x.hasAudio === infos[0].hasAudio);
  const totalDur = clips.reduce((acc, c, i) => {
    const s = Number(c.start) || 0;
    const e = c.end > 0 ? Math.min(Number(c.end), infos[i].duration) : infos[i].duration;
    return acc + Math.max(0, e - s);
  }, 0);

  if (full && same) {
    // 无损 concat demuxer
    const listFile = path.join(st.tmpDir, 'concat_' + opts.jobId + '.txt');
    const lines = ['ffconcat version 1.0'];
    for (const c of clips) {
      lines.push("file '" + c.path.replace(/\\/g, '/').replace(/'/g, "'\\''") + "'");
    }
    fs.writeFileSync(listFile, lines.join('\n'));
    const args = ['-f', 'concat', '-safe', '0', '-i', listFile, '-c', 'copy', '-movflags', '+faststart', out];
    let r = await runFF(args, { jobId: opts.jobId, duration: totalDur, onProgress: opts.onProgress });
    try { fs.unlinkSync(listFile); } catch (e) { /* ignore */ }
    if (r.ok) return { ok: true, path: out };
    return { ok: false, error: r.error, cancelled: r.cancelled };
  }

  // 重编码路线：统一到首片段显示宽高（最大 1920 宽），30fps
  let W = even(infos[0].displayWidth || 1280);
  let H = even(infos[0].displayHeight || 720);
  if (W > 1920) { H = even(H * 1920 / W); W = 1920; }
  const FPS = 30;
  const args = [];
  clips.forEach((c, i) => {
    const s = Math.max(0, Number(c.start) || 0);
    const info = infos[i];
    const e = c.end > 0 ? Math.min(Number(c.end), info.duration) : info.duration;
    const d = Math.max(0.05, e - s);
    args.push('-ss', s.toFixed(3), '-t', d.toFixed(3), '-i', c.path);
  });
  const parts = [];
  const concatLabels = [];
  let silentIdx = 0;
  clips.forEach((c, i) => {
    parts.push('[' + i + ':v]scale=' + W + ':' + H + ':force_original_aspect_ratio=decrease,' +
      'pad=' + W + ':' + H + ':(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps=' + FPS + ',format=yuv420p[v' + i + ']');
    if (infos[i].hasAudio) {
      const vol = c.mute ? 'volume=0' : 'volume=1';
      parts.push('[' + i + ':a]aresample=44100,aformat=channel_layouts=stereo,' + vol + '[a' + i + ']');
    } else {
      const sidx = silentIdx++;
      args.push('-f', 'lavfi', '-t', '3600', '-i', 'anullsrc=channel_layout=stereo:sample_rate=44100');
      parts.push('[' + (clips.length + sidx) + ':a]aformat=channel_layouts=stereo[a' + i + ']');
    }
    // concat 输入顺序必须为 [v0][a0][v1][a1]...
    concatLabels.push('[v' + i + '][a' + i + ']');
  });
  parts.push(concatLabels.join('') + 'concat=n=' + clips.length + ':v=1:a=1[vc][ac]');
  args.push('-filter_complex', parts.join(';'), '-map', '[vc]', '-map', '[ac]',
    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p',
    '-c:a', 'aac', '-b:a', '160k', '-movflags', '+faststart', '-shortest', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: totalDur, onProgress: opts.onProgress });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 去水印：在指定区域做 马赛克 / 模糊 / 抹除，可限定时间段 */
async function watermark(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const W = info.displayWidth || info.width;
  const H = info.displayHeight || info.height;
  const boxes = (opts.boxes || []).filter((b) => b && b.w > 2 && b.h > 2);
  if (boxes.length === 0) return { ok: false, error: '请先在画面上框选水印区域' };
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_去水印')) + '.mp4');
  const parts = [];
  let cur = '[0:v]';
  boxes.forEach((b, i) => {
    let x = even(clamp(Number(b.x) || 0, 0, W - 2));
    let y = even(clamp(Number(b.y) || 0, 0, H - 2));
    let w = even(clamp(Number(b.w) || 0, 4, W - x));
    let h = even(clamp(Number(b.h) || 0, 4, H - y));
    if (w > W - x) w = even(W - x);
    if (h > H - y) h = even(H - y);
    const mode = b.mode || 'mosaic';
    const strength = clamp(Number(b.strength) || 8, 1, 10);
    const t0 = Number(b.t0) || 0;
    const t1 = Number(b.t1) || 0;
    let enable = '';
    if (!(t0 <= 0.001 && (t1 <= 0 || t1 >= info.duration - 0.05))) {
      const e = t1 > 0 ? t1 : info.duration;
      enable = ":enable='between(t," + t0.toFixed(3) + ',' + e.toFixed(3) + ")'";
    }
    if (mode === 'erase') {
      // delogo 不支持时间线，若带时间范围退化为强模糊
      const dx = Math.max(1, x), dy = Math.max(1, y);
      const dw = Math.max(4, Math.min(w, W - dx - 1));
      const dh = Math.max(4, Math.min(h, H - dy - 1));
      if (!enable) {
        const next = '[e' + i + ']';
        parts.push(cur + 'delogo=x=' + dx + ':y=' + dy + ':w=' + dw + ':h=' + dh + next);
        cur = next;
        return;
      }
    }
    const next = '[v' + i + ']';
    parts.push(cur + 'split=2[b' + i + 'a][b' + i + 'b]');
    if (mode === 'mosaic' && !(enable && mode === 'erase')) {
      const block = Math.round(4 + strength * 2);
      const bw = Math.max(1, Math.round(w / block));
      const bh = Math.max(1, Math.round(h / block));
      parts.push('[b' + i + 'b]crop=' + w + ':' + h + ':' + x + ':' + y + ',scale=' + bw + ':' + bh +
        ':flags=neighbor,scale=' + w + ':' + h + ':flags=neighbor[reg' + i + ']');
    } else {
      const radius = Math.round(2 + strength * 2);
      parts.push('[b' + i + 'b]crop=' + w + ':' + h + ':' + x + ':' + y + ',boxblur=' + radius + ':2[reg' + i + ']');
    }
    parts.push('[b' + i + 'a][reg' + i + ']overlay=' + x + ':' + y + enable + next);
    cur = next;
  });
  const fc = parts.join(';');
  const args = ['-i', opts.input, '-filter_complex', fc, '-map', cur];
  if (info.hasAudio) args.push('-map', '0:a:0?', '-c:a', 'copy');
  args.push('-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p',
    '-movflags', '+faststart', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/* ---------------- 剪辑导出 ---------------- */

function atempoChain(speed) {
  const out = [];
  let s = speed;
  while (s > 2.0) { out.push(2.0); s /= 2.0; }
  while (s < 0.5) { out.push(0.5); s /= 0.5; }
  out.push(Math.round(s * 1000) / 1000);
  return out.map((x) => 'atempo=' + x).join(',');
}

function filterPreset(key, strength) {
  const k = clamp(Number(strength) || 100, 0, 100) / 100;
  switch (key) {
    case 'warm': return 'eq=contrast=' + (1 + 0.06 * k).toFixed(3) + ':saturation=' + (1 + 0.18 * k).toFixed(3) + ':brightness=' + (0.02 * k).toFixed(3) + ',colorbalance=rs=' + (0.06 * k).toFixed(3) + ':gs=' + (0.02 * k).toFixed(3) + ':bs=' + (-0.06 * k).toFixed(3);
    case 'cool': return 'eq=contrast=' + (1 + 0.05 * k).toFixed(3) + ':saturation=' + (1 + 0.05 * k).toFixed(3) + ',colorbalance=rs=' + (-0.05 * k).toFixed(3) + ':bs=' + (0.08 * k).toFixed(3);
    case 'vivid': return 'eq=contrast=' + (1 + 0.12 * k).toFixed(3) + ':saturation=' + (1 + 0.35 * k).toFixed(3) + ':brightness=' + (0.01 * k).toFixed(3);
    case 'retro': return "curves=r='0/0 0.5/0.58 1/0.95':g='0/0 0.5/0.5 1/0.9':b='0/0.08 0.5/0.42 1/0.75',eq=saturation=" + (1 - 0.2 * k).toFixed(3) + ':contrast=' + (1 - 0.05 * k).toFixed(3);
    case 'fresh': return 'eq=brightness=' + (0.04 * k).toFixed(3) + ':contrast=' + (1 + 0.04 * k).toFixed(3) + ':saturation=' + (1 + 0.1 * k).toFixed(3);
    case 'sunset': return 'colorbalance=rs=' + (0.12 * k).toFixed(3) + ':gs=' + (0.02 * k).toFixed(3) + ':bs=' + (-0.12 * k).toFixed(3) + ',eq=saturation=' + (1 + 0.2 * k).toFixed(3);
    case 'night': return 'eq=brightness=' + (-0.05 * k).toFixed(3) + ':contrast=' + (1 + 0.1 * k).toFixed(3) + ':saturation=' + (1 + 0.1 * k).toFixed(3) + ',colorbalance=bs=' + (0.1 * k).toFixed(3) + ':rs=' + (-0.04 * k).toFixed(3);
    case 'matte': return "curves=all='0/0.08 0.5/0.52 1/0.95',eq=saturation=" + (1 - 0.15 * k).toFixed(3) + ':contrast=' + (1 - 0.05 * k).toFixed(3);
    case 'jelly': return 'eq=saturation=' + (1 + 0.5 * k).toFixed(3) + ':contrast=' + (1 + 0.08 * k).toFixed(3) + ':brightness=' + (0.02 * k).toFixed(3) + ',colorbalance=bs=' + (0.04 * k).toFixed(3);
    default: return '';
  }
}

const RATIOS = {
  '1:1': [1, 1], '4:3': [4, 3], '16:9': [16, 9], '9:16': [9, 16], '3:4': [3, 4], '21:9': [21, 9]
};

let _drawtextOk = null;
async function hasDrawtext() {
  if (_drawtextOk !== null) return _drawtextOk;
  const r = await new Promise((resolve) => {
    let out = '';
    try {
      const p = spawn(FFMPEG, ['-hide_banner', '-filters'], { windowsHide: true });
      p.stdout.on('data', (d) => { out += d.toString(); });
      p.on('error', () => resolve(false));
      p.on('close', () => resolve(/\bdrawtext\b/.test(out)));
    } catch (e) { resolve(false); }
  });
  _drawtextOk = r;
  return r;
}

async function editorExport(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const srcW = info.displayWidth || info.width;
  const srcH = info.displayHeight || info.height;
  const segs = (opts.segments && opts.segments.length ? opts.segments : [{ s: 0, e: info.duration }])
    .map((s) => ({ s: Math.max(0, Number(s.s) || 0), e: Math.min(info.duration, Number(s.e) || info.duration) }))
    .filter((s) => s.e - s.s > 0.03);
  if (segs.length === 0) return { ok: false, error: '没有有效片段' };
  const speed = clamp(Number(opts.speed) || 1, 0.25, 4);
  const srcDur = segs.reduce((a, s) => a + (s.e - s.s), 0);
  const outDur = srcDur / speed;

  // 原画直出：整段未做任何编辑时直接拷贝音视频流，不重编码
  const origDirect = !!opts.origDirect
    && segs.length === 1 && segs[0].s <= 0.02 && segs[0].e >= info.duration - 0.05
    && speed === 1
    && !opts.cropRatio && !(Number(opts.rotate) || 0) && !opts.mirror
    && (!opts.filterKey || opts.filterKey === 'original')
    && !(opts.texts && opts.texts.length)
    && !(opts.pip && opts.pip.path)
    && !(opts.bgm && opts.bgm.path)
    && !opts.muted && (opts.volume === undefined || opts.volume === null || Math.abs(Number(opts.volume) - 1) < 0.01)
    && String(opts.resolution || 'source') === 'source'
    && !(Number(opts.fps) || 0)
    && /\.(mp4|m4v|mov)$/i.test(String(opts.input || ''));
  if (origDirect) {
    const outDirect = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_剪辑')) + '.mp4');
    const rDirect = await runFF(['-i', opts.input, '-c', 'copy', '-movflags', '+faststart', outDirect],
      { jobId: opts.jobId, duration: info.duration || 0, onProgress: opts.onProgress });
    if (rDirect.ok) return { ok: true, path: outDirect, direct: true };
    if (rDirect.cancelled) return { ok: false, cancelled: true };
  }

  // 确定最终画面尺寸（裁剪比例 + 分辨率档位 + 旋转）
  const rotate = ((Number(opts.rotate) || 0) % 360 + 360) % 360;
  let cw = srcW, ch = srcH;
  const ratioKey = opts.cropRatio || '';
  if (RATIOS[ratioKey]) {
    const rw = RATIOS[ratioKey][0], rh = RATIOS[ratioKey][1];
    const r = rw / rh;
    if (srcW / srcH > r) { cw = Math.round(srcH * r); ch = srcH; }
    else { cw = srcW; ch = Math.round(srcW / r); }
  }
  let outH = 0;
  const resKey = String(opts.resolution || 'source');
  if (resKey === '2160') outH = 2160;
  else if (resKey === '1440') outH = 1440;
  else if (resKey === '1080') outH = 1080;
  else if (resKey === '720') outH = 720;
  else if (resKey === '480') outH = 480;
  let ow = cw, oh = ch;
  const allowUpscale = !!opts.allowUpscale;
  if (outH > 0 && (ch > outH || (allowUpscale && ch < outH))) { oh = outH; ow = Math.round(cw * outH / ch); }
  ow = even(ow); oh = even(oh);
  if (rotate === 90 || rotate === 270) { const t = ow; ow = oh; oh = t; }
  ow = Math.max(2, ow); oh = Math.max(2, oh);

  const args = ['-i', opts.input];
  let nextInput = 1;
  let pipIdx = -1, bgmIdx = -1;
  let pipW = 0, pipH = 0;
  if (opts.pip && opts.pip.path) {
    const pi = await probe(opts.pip.path);
    if (pi.ok && pi.hasVideo) {
      pipIdx = nextInput++;
      args.push('-stream_loop', '-1', '-i', opts.pip.path);
      const s = clamp(Number(opts.pip.scale) || 0.32, 0.08, 1);
      pipW = even(ow * s);
      const pw = pi.displayWidth || pi.width || 16;
      const ph = pi.displayHeight || pi.height || 9;
      pipH = even(pipW * ph / pw);
    }
  }
  let bgmDur = 0;
  if (opts.bgm && opts.bgm.path) {
    const bi = await probe(opts.bgm.path);
    if (bi.ok && bi.hasAudio) {
      bgmIdx = nextInput++;
      args.push('-stream_loop', '-1', '-i', opts.bgm.path);
      bgmDur = bi.duration || 0;
    }
  }
  return finishEditor(opts, info, segs, speed, rotate, ratioKey, cw, ch, ow, oh, null, args, nextInput, pipIdx, bgmIdx, pipW, pipH, bgmDur, st, outDur);
}

/** 背景音乐滤镜链：循环铺满 + 音量 + 淡入/淡出 + 裁剪到成片时长 */
function bgmChain(idx, volume, outDur, fadeIn, fadeOut, label) {
  const volNum = Number(volume);
  const bv = clamp(Number.isFinite(volNum) ? volNum : 0.25, 0, 4);
  let s = '[' + idx + ':a]aformat=sample_rates=44100:channel_layouts=stereo,volume=' + bv.toFixed(3);
  const fi = clamp(Number(fadeIn) || 0, 0, Math.min(30, outDur));
  const fo = clamp(Number(fadeOut) || 0, 0, Math.min(30, outDur));
  if (fi > 0.01) s += ',afade=t=in:st=0:d=' + fi.toFixed(3);
  if (fo > 0.01) {
    const st = Math.max(0, outDur - fo);
    s += ',afade=t=out:st=' + st.toFixed(3) + ':d=' + fo.toFixed(3);
  }
  s += ',atrim=0:' + outDur.toFixed(3) + ',asetpts=PTS-STARTPTS[' + label + ']';
  return s;
}

/* 上面函数拆分出来避免超长 */
async function finishEditor(opts, info, segs, speed, rotate, ratioKey, cw, ch, ow, oh, _unused, args, nextInput, pipIdx, bgmIdx, pipW, pipH, bgmDur, st, outDur) {
  const N = segs.length;
  const parts = [];
  const vLabels = [], aLabels = [];
  const srcW = info.displayWidth || info.width;
  const srcH = info.displayHeight || info.height;

  // 视频：裁剪源 → split × N → trim 各段 → concat
  if (info.hasVideo) {
    let pre = '[0:v]';
    if (RATIOS[ratioKey]) {
      const x0 = even((srcW - even(cw)) / 2), y0 = even((srcH - even(ch)) / 2);
      parts.push('[0:v]crop=' + even(cw) + ':' + even(ch) + ':' + x0 + ':' + y0 + '[vcrop]');
      pre = '[vcrop]';
    }
    if (N > 1) {
      let outs = '';
      for (let i = 0; i < N; i++) outs += '[vsplit' + i + ']';
      parts.push(pre + 'split=' + N + outs);
    } else {
      parts.push(pre + 'null[vsplit0]');
    }
    for (let i = 0; i < N; i++) {
      parts.push('[vsplit' + i + ']trim=start=' + segs[i].s.toFixed(3) + ':end=' + segs[i].e.toFixed(3) +
        ',setpts=PTS-STARTPTS[vseg' + i + ']');
      vLabels.push('[vseg' + i + ']');
    }
    // 拼接后统一画布
    const chain = [];
    const scaleToFull = 'scale=' + ow + ':' + oh + ':force_original_aspect_ratio=decrease,pad=' + ow + ':' + oh + ':(ow-iw)/2:(oh-ih)/2:black,setsar=1';
    // 注意：若设置裁剪比例，源已裁成对应比例；rotate 会影响宽高，所以旋转放缩放前
    if (rotate === 90) chain.push('transpose=1');
    else if (rotate === 180) chain.push('hflip,vflip');
    else if (rotate === 270) chain.push('transpose=2');
    if (opts.mirror) chain.push('hflip');
    chain.push(scaleToFull);
    chain.push('format=yuv420p');
    const preset = filterPreset(opts.filterKey, opts.filterStrength);
    if (preset) chain.push(preset);
    if (speed !== 1) chain.push('setpts=PTS/' + speed);
    // 文本/贴纸
    const texts = (opts.texts || []).filter((t) => t && String(t.text || '').trim().length > 0);
    if (texts.length > 0 && !(await hasDrawtext())) {
      console.warn('[ffmpeg] 当前 ffmpeg 不含 drawtext 滤镜，已跳过文本层');
      opts._warnNoDrawtext = true;
    } else if (texts.length > 0) {
      const ff = fontFile();
      texts.forEach((t, ti) => {
        const tf = path.join(st.tmpDir, 'text_' + opts.jobId + '_' + ti + '.txt');
        try { fs.writeFileSync(tf, String(t.text), 'utf8'); } catch (e) { /* ignore */ }
        const sz = Math.max(8, Math.round(ow * clamp(Number(t.size) || 0.06, 0.015, 0.25)));
        const color = '0x' + String(t.color || '#FFFFFF').replace('#', '').slice(0, 6);
        const nx = clamp(Number(t.x) || 0.5, 0, 1);
        const ny = clamp(Number(t.y) || 0.5, 0, 1);
        let en = '';
        const t0 = (Number(t.startMs) || 0) / 1000;
        const t1 = (Number(t.endMs) || 0) / 1000;
        if (t1 > 0 && (t0 > 0.01 || t1 < outDur - 0.05)) {
          en = ":enable='between(t," + Math.max(0, t0).toFixed(3) + ',' + Math.min(outDur, t1).toFixed(3) + ")'";
        }
        const border = Math.max(1, Math.round(sz / 16));
        let dt = "drawtext=fontfile='" + fgPath(ff) + "':textfile='" + fgPath(tf) + "':fontsize=" + sz + ':fontcolor=' + color;
        if (t.outline === false) dt += ':borderw=0';
        else dt += ':borderw=' + border + ':bordercolor=black@0.75';
        if (t.bgOn) dt += ':box=1:boxcolor=black@0.42:boxborderw=' + Math.max(4, Math.round(sz * 0.18));
        dt += ':x=(w*' + nx.toFixed(4) + ')-(text_w/2):y=(h*' + ny.toFixed(4) + ')-(text_h/2)' + en;
        chain.push(dt);
      });
    }
    parts.push(vLabels.join('') + 'concat=n=' + N + ':v=1:a=0[vcat]');
    // concat 输出接 chain、PIP overlay
    if (pipIdx >= 0) {
      parts.push('[vcat]' + chain.join(',') + '[vbase]');
      const s = clamp(Number(opts.pip.scale) || 0.32, 0.08, 1);
      const px = clamp(Number(opts.pip.x) || 0.62, 0, 1);
      const py = clamp(Number(opts.pip.y) || 0.06, 0, 1);
      const ox = Math.round((ow - pipW) * px);
      const oy = Math.round((oh - pipH) * py);
      const p0 = Math.max(0, (Number(opts.pip.startMs) || 0) / 1000);
      const p1 = (Number(opts.pip.endMs) || 0) / 1000;
      let pEn = '';
      if (p0 > 0.01 || (p1 > 0.01 && p1 < outDur - 0.05)) {
        pEn = ":enable='between(t," + p0.toFixed(3) + ',' + Math.min(outDur, p1 > 0 ? p1 : outDur).toFixed(3) + ")'";
      }
      parts.push('[' + pipIdx + ':v]scale=' + pipW + ':' + pipH + ',setsar=1[pipv]');
      parts.push('[vbase][pipv]overlay=' + ox + ':' + oy + ':eof_action=pass' + pEn + '[vout]');
    } else {
      parts.push('[vcat]' + chain.join(',') + '[vout]');
    }
  }

  // 音频（静音时不构建音频滤镜链，避免未连接的输出节点报错）
  const wantAudio = info.hasAudio && !opts.muted;
  if (wantAudio) {
    let pre = '[0:a]';
    if (N > 1) {
      let outs = '';
      for (let i = 0; i < N; i++) outs += '[asplit' + i + ']';
      parts.push(pre + 'asplit=' + N + outs);
    } else {
      parts.push(pre + 'anull[asplit0]');
    }
    for (let i = 0; i < N; i++) {
      parts.push('[asplit' + i + ']atrim=start=' + segs[i].s.toFixed(3) + ':end=' + segs[i].e.toFixed(3) +
        ',asetpts=PTS-STARTPTS[aseg' + i + ']');
      aLabels.push('[aseg' + i + ']');
    }
    parts.push(aLabels.join('') + 'concat=n=' + N + ':v=0:a=1[acat]');
    const achain = [];
    if (speed !== 1) achain.push(atempoChain(speed));
    const vol = clamp(opts.volume === undefined || opts.volume === null ? 1 : Number(opts.volume), 0, 4);
    if (Math.abs(vol - 1) > 0.01) achain.push('volume=' + vol.toFixed(3));
    const volStr = achain.length ? achain.join(',') : 'anull';
    if (bgmIdx >= 0) {
      parts.push('[acat]' + volStr + '[amain]');
      parts.push(bgmChain(bgmIdx, opts.bgm.volume, outDur, opts.bgm.fadeIn, opts.bgm.fadeOut, 'abgm'));
      parts.push('[amain][abgm]amix=inputs=2:duration=first:dropout_transition=0[aout]');
    } else {
      parts.push('[acat]' + volStr + '[aout]');
    }
  } else if (bgmIdx >= 0 && !opts.muted) {
    parts.push(bgmChain(bgmIdx, opts.bgm.volume, outDur, opts.bgm.fadeIn, opts.bgm.fadeOut, 'aout'));
  }

  // 输出参数
  const args2 = args.slice();
  args2.push('-filter_complex', parts.join(';'));
  if (info.hasVideo) args2.push('-map', '[vout]');
  if (wantAudio || (bgmIdx >= 0 && !opts.muted)) args2.push('-map', '[aout]');
  else args2.push('-an');
  if (info.hasVideo) {
    args2.push('-c:v', 'libx264', '-preset', 'veryfast', '-pix_fmt', 'yuv420p');
    const bq = String(opts.bitrate || 'mid');
    if (bq === 'low') args2.push('-crf', '26');
    else if (bq === 'high') args2.push('-crf', '18');
    else args2.push('-crf', '21');
    const fps = Number(opts.fps) || 0;
    if (fps > 0) args2.push('-r', String(fps));
  }
  if (wantAudio || (bgmIdx >= 0 && !opts.muted)) args2.push('-c:a', 'aac', '-b:a', '192k');
  args2.push('-t', outDur.toFixed(3), '-movflags', '+faststart', '');

  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_剪辑')) + '.mp4');
  args2[args2.length - 1] = out;
  const r = await runFF(args2, { jobId: opts.jobId, duration: outDur, onProgress: opts.onProgress });
  // 清理临时文本
  for (let ti = 0; ti < (opts.texts || []).length; ti++) {
    try { fs.unlinkSync(path.join(st.tmpDir, 'text_' + opts.jobId + '_' + ti + '.txt')); } catch (e) { /* ignore */ }
  }
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 抽帧缩略图（时间轴预览用） */
async function frame(file, timeSec, outPath) {
  const args = ['-ss', Math.max(0, timeSec).toFixed(3), '-i', file, '-frames:v', '1', '-vf', 'scale=640:-2', '-q:v', '4', outPath];
  const r = await runFF(args, {});
  return r.ok;
}

/** 导出当前帧原尺寸图片（PNG） */
async function frameFull(file, timeSec, outPath) {
  const args = ['-ss', Math.max(0, Number(timeSec) || 0).toFixed(3), '-i', file, '-frames:v', '1', '-an'];
  if (/\.png$/i.test(outPath)) args.push('-compression_level', '3');
  else args.push('-q:v', '2');
  args.push(outPath);
  const r = await runFF(args, {});
  return { ok: r.ok, error: r.error };
}

module.exports = {
  probe, runFF, cancelJob, clip, compress, convert, crop, cover, concat, watermark,
  editorExport, frame, frameFull, cleanName, fontFile,
  getBinaries: () => ({ FFMPEG, FFPROBE }),
  _internal: { filterPreset, atempoChain }
};