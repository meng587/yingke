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

/** 删除取消/失败任务留下的半成品文件（Windows 句柄释放可能略慢，短暂重试） */
function removePartialOutput(file) {
  if (!file) return Promise.resolve();
  return new Promise((resolve) => {
    let tries = 0;
    const attempt = () => {
      try { if (fs.existsSync(file)) fs.unlinkSync(file); } catch (e) { /* ignore */ }
      let exists = false;
      try { exists = fs.existsSync(file); } catch (e) { /* ignore */ }
      if (!exists || tries >= 10) { resolve(); return; }
      tries += 1;
      setTimeout(attempt, 40);
    };
    attempt();
  });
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
          colorTransfer: v && v.color_transfer ? String(v.color_transfer) : '',
          colorPrimaries: v && v.color_primaries ? String(v.color_primaries) : '',
          colorSpace: v && v.color_space ? String(v.color_space) : '',
          colorRange: v && v.color_range ? String(v.color_range) : '',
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
 * 运行 ffmpeg。opts: { jobId, duration, onProgress, outFile }
 * outFile 为本次任务的输出文件；取消或失败时会清理半成品。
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
    child.on('close', async (code) => {
      if (opts.jobId) jobs.delete(opts.jobId);
      if (rec.cancelled) {
        await removePartialOutput(opts.outFile);
        resolve({ ok: false, error: '已取消', cancelled: true });
        return;
      }
      if (code === 0) {
        if (opts.onProgress) opts.onProgress(100);
        resolve({ ok: true, error: '', cancelled: false });
      } else {
        await removePartialOutput(opts.outFile);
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
  const r = await runFF(args, { jobId: opts.jobId, onProgress: opts.onProgress, outFile: out });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 查询当前 ffmpeg 可用视频编码器（缓存一次） */
let encCache = null;
async function videoEncoders() {
  if (encCache) return encCache;
  encCache = new Set();
  const r = await runFFMeasure(['-hide_banner', '-encoders'], 10000);
  const text = (r.out || '') + '\n' + (r.err || '');
  for (const line of text.split('\n')) {
    const m = line.match(/^\s*V\S{5}\s+(\S+)/);
    if (m) encCache.add(m[1]);
  }
  return encCache;
}

/** H.265 候选编码器：优先本机硬件编码，其次 libx265；没有可用 H.265 时返回空数组 */
async function hevcCandidates() {
  const encs = await videoEncoders();
  const list = [];
  if (process.platform === 'darwin') {
    if (encs.has('hevc_videotoolbox')) list.push('hevc_videotoolbox');
  } else if (process.platform === 'win32') {
    for (const e of ['hevc_nvenc', 'hevc_qsv', 'hevc_amf']) if (encs.has(e)) list.push(e);
  }
  if (encs.has('libx265')) list.push('libx265');
  return list;
}

/** 按目标大小折算视频码率（kbps），并按码率上限压低分辨率档 */
function planTargetCompress(info, targetMb, keepAudio) {
  const dur = Number(info && info.duration) || 0;
  if (dur <= 0) return { error: '无法读取视频时长，不能按目标大小压缩' };
  const mb = clamp(Number(targetMb) || 30, 1, 2048);
  const totalKbps = mb * 1024 * 1024 * 8 / dur / 1000;
  const hasAudio = keepAudio !== false && info.hasAudio;
  const audioKbps = hasAudio ? (totalKbps >= 500 ? 128 : 96) : 0;
  const videoKbps = Math.max(150, Math.floor(totalKbps - audioKbps));
  let maxHeight = 0;
  if (videoKbps < 1800) maxHeight = 720;
  else if (videoKbps < 3800) maxHeight = 1080;
  return { mb, totalKbps, audioKbps, videoKbps, maxHeight, bytes: Math.round(mb * 1024 * 1024) };
}

function audioArgsFor(kind, info, keepAudio, targetAudioKbps) {
  const hasAudio = info.hasAudio && keepAudio !== false;
  if (!hasAudio) return ['-an'];
  let kb = 192;
  if (kind === 'balanced') kb = 128;
  else if (kind === 'small') kb = 96;
  else if (kind === 'target') kb = targetAudioKbps || 128;
  return ['-c:a', 'aac', '-b:a', kb + 'k'];
}

function x264ArgsFor(kind, videoKbps) {
  if (kind === 'original') return ['-c:v', 'libx264', '-preset', 'medium', '-crf', '20', '-pix_fmt', 'yuv420p'];
  let kb = 2200;
  if (kind === 'small') kb = 900;
  else if (kind === 'target') kb = Math.max(150, Number(videoKbps) || 900);
  return ['-c:v', 'libx264', '-preset', 'veryfast', '-b:v', kb + 'k',
    '-maxrate', Math.round(kb * 1.2) + 'k', '-bufsize', (kb * 2) + 'k', '-pix_fmt', 'yuv420p'];
}

/** H.265 编码参数：libx265 用 CRF/码率控制，硬件编码用码率控制，统一 hvc1 标签保证苹果系可播 */
function hevcArgsFor(enc, kind, videoKbps, info) {
  const args = ['-c:v', enc, '-pix_fmt', 'yuv420p', '-tag:v', 'hvc1'];
  if (enc === 'hevc_videotoolbox') args.push('-allow_sw', '1');
  if (enc === 'libx265') {
    args.push('-preset', 'medium');
    if (kind === 'original') {
      args.push('-crf', '23');
    } else {
      const kb = kind === 'balanced' ? 1600 : (kind === 'small' ? 650 : Math.max(150, Number(videoKbps) || 900));
      args.push('-b:v', kb + 'k', '-maxrate', Math.round(kb * 1.2) + 'k', '-bufsize', (kb * 2) + 'k');
    }
    args.push('-x265-params', 'log-level=error');
  } else {
    let kb;
    if (kind === 'original') kb = Math.max(1200, Math.round((Number(info.bitrate) || 0) * 0.72 / 1000));
    else if (kind === 'balanced') kb = 1600;
    else if (kind === 'small') kb = 650;
    else kb = Math.max(150, Number(videoKbps) || 900);
    args.push('-b:v', kb + 'k', '-maxrate', Math.round(kb * 1.2) + 'k', '-bufsize', (kb * 2) + 'k');
  }
  return args;
}

/** 压缩：levels original / balanced / small / target（按目标大小） */
async function compress(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const kind = opts.level || 'balanced';
  const keepAudio = opts.keepAudio !== false;
  let plan = null;
  if (kind === 'target') {
    plan = planTargetCompress(info, opts.targetMb, keepAudio);
    if (plan.error) return { ok: false, error: plan.error };
  }
  const suffix = kind === 'original' ? '原画压缩'
    : (kind === 'balanced' ? '720P压缩' : (kind === 'small' ? '480P压缩' : ('目标' + (plan ? plan.mb : 30) + 'MB')));
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + suffix)) + '.mp4');
  let vf = '';
  if (kind === 'balanced' && info.displayHeight > 720) vf = 'scale=-2:720';
  else if (kind === 'small' && info.displayHeight > 480) vf = 'scale=-2:480';
  else if (kind === 'target' && plan.maxHeight > 0 && info.displayHeight > plan.maxHeight) vf = 'scale=-2:' + plan.maxHeight;

  const attempts = [];
  if (opts.hevc) {
    const cands = await hevcCandidates();
    for (const enc of cands) attempts.push({ name: enc, args: hevcArgsFor(enc, kind, plan ? plan.videoKbps : 0, info) });
  }
  // 回退/默认：H.264（保持原有三档参数，目标大小档按折算码率编码）
  attempts.push({ name: 'libx264', args: x264ArgsFor(kind, plan ? plan.videoKbps : 0) });

  let lastErr = '';
  for (const att of attempts) {
    const args = ['-i', opts.input];
    if (vf) args.push('-vf', vf);
    args.push(...att.args);
    args.push(...audioArgsFor(kind, info, keepAudio, plan ? plan.audioKbps : 128));
    args.push('-movflags', '+faststart', out);
    const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
    if (r.ok) return { ok: true, path: out, encoder: att.name };
    if (r.cancelled) return { ok: false, error: r.error, cancelled: true };
    lastErr = r.error || '';
    // H.265 硬件编码失败（无对应显卡/驱动/素材不兼容）继续尝试下一个候选，最终由 libx264 兜底
  }
  return { ok: false, error: lastErr || '压缩失败' };
}

/** 压缩参数（compressResumable 分片压缩使用：仅支持 original / balanced / small） */
function compressArgs(level, info, keepAudio) {
  const args = [];
  const vf = [];
  if (level === 'balanced' && info.displayHeight > 720) vf.push('scale=-2:720');
  if (level === 'small' && info.displayHeight > 480) vf.push('scale=-2:480');
  if (vf.length) args.push('-vf', vf.join(','));
  args.push(...x264ArgsFor(level, 0));
  args.push(...audioArgsFor(level, info, keepAudio, 128));
  return args;
}

/** 估算压缩后体积（字节）与耗时（秒），供导出前预估；targetMb 仅在 level=target 时生效 */
function estimateCompress(info, level, targetMb) {
  if (!info || !info.ok) return { bytes: 0, sec: 0 };
  const dur = Number(info.duration) || 0;
  const bits = level === 'small' ? 900000 + 96000 : (level === 'balanced' ? 2200000 + 128000 : 0);
  let bytes;
  if (level === 'target') bytes = Math.round(clamp(Number(targetMb) || 30, 1, 2048) * 1024 * 1024);
  else if (level === 'original') bytes = Math.round((Number(info.bitrate) || 0) * dur / 8 * 0.92);
  else bytes = Math.round(bits * dur / 8);
  const speed = level === 'small' ? 5.5 : (level === 'balanced' ? 4.2 : (level === 'target' ? 4.2 : 1.8));
  const sec = dur > 0 ? Math.max(3, Math.round(dur / speed)) : 0;
  return { bytes, sec };
}

/** 分片压缩：每片独立编码落盘，取消/异常保留已完成分片，下次同参数可续跑 */
async function compressResumable(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const level = opts.level || 'balanced';
  const keepAudio = opts.keepAudio !== false;
  let mtime = 0;
  try { mtime = fs.statSync(opts.input).mtimeMs; } catch (e) { /* ignore */ }
  const key = require('crypto').createHash('sha1')
    .update([opts.input, level, keepAudio ? '1' : '0', String(mtime), String(info.size)].join('|'))
    .digest('hex').slice(0, 12);
  const workDir = path.join(st.tmpDir, 'resume', key);
  try { fs.mkdirSync(workDir, { recursive: true }); } catch (e) { /* ignore */ }
  const total = Number(info.duration) || 0;
  const CHUNK = 60;
  const count = Math.max(1, Math.ceil(total / CHUNK));
  let doneCount = 0;
  const enc = compressArgs(level, info, keepAudio);
  for (let i = 0; i < count; i++) {
    const part = path.join(workDir, 'p' + i + '.mp4');
    let okChunk = false;
    try { okChunk = fs.existsSync(part) && fs.statSync(part).size > 1024; } catch (e) { okChunk = false; }
    if (okChunk) {
      doneCount += 1;
      if (opts.onProgress) opts.onProgress(Math.min(95, Math.round((i + 1) / count * 95)));
      continue;
    }
    const start = i * CHUNK;
    const len = Math.min(CHUNK, Math.max(0.1, total - start));
    const args = ['-ss', String(start), '-t', String(len), '-i', opts.input].concat(enc).concat(['-movflags', '+faststart', part]);
    const r = await runFF(args, {
      jobId: opts.jobId,
      duration: len,
      onProgress: (pct) => {
        if (!opts.onProgress) return;
        const overall = Math.min(95, Math.round((i + pct / 100) / count * 95));
        opts.onProgress(overall);
      }
    });
    if (r.cancelled) {
      await removePartialOutput(part);
      return { ok: false, error: '已取消，已完成 ' + doneCount + '/' + count + ' 段，可继续', cancelled: true, resumable: true, key, done: doneCount, total: count };
    }
    if (!r.ok) {
      await removePartialOutput(part);
      return { ok: false, error: r.error, resumable: true, key, done: doneCount, total: count };
    }
    doneCount += 1;
  }
  const suffix = level === 'original' ? '原画压缩' : (level === 'balanced' ? '720P压缩' : '480P压缩');
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + suffix)) + '.mp4');
  const listFile = path.join(workDir, 'list.txt');
  const lines = [];
  for (let i = 0; i < count; i++) lines.push("file '" + path.join(workDir, 'p' + i + '.mp4').replace(/'/g, "'\\''") + "'");
  try { fs.writeFileSync(listFile, lines.join('\n') + '\n'); } catch (e) { /* ignore */ }
  if (opts.onProgress) opts.onProgress(97);
  const rc = await runFF(['-f', 'concat', '-safe', '0', '-i', listFile, '-c', 'copy', '-movflags', '+faststart', out], {
    jobId: opts.jobId, duration: total, onProgress: opts.onProgress, outFile: out
  });
  if (!rc.ok) {
    // 拼接失败保留分片，允许重试
    return { ok: false, error: rc.error, cancelled: rc.cancelled, resumable: true, key, done: count, total: count };
  }
  try { fs.rmSync(workDir, { recursive: true, force: true }); } catch (e) { /* ignore */ }
  return { ok: true, path: out };
}

/** 有未完成任务时返回续跑信息 */
function resumeList() {
  const st = getStore();
  const dir = path.join(st.tmpDir, 'resume');
  const out = [];
  let names = [];
  try { names = fs.readdirSync(dir); } catch (e) { return out; }
  for (const key of names) {
    const d = path.join(dir, key);
    let parts = [];
    try { parts = fs.readdirSync(d).filter((f) => /^p\d+\.mp4$/.test(f)); } catch (e) { continue; }
    if (!parts.length) continue;
    let bytes = 0;
    for (const f of parts) {
      try { bytes += fs.statSync(path.join(d, f)).size; } catch (e) { /* skip */ }
    }
    out.push({ key, parts: parts.length, bytes, at: Date.now() });
  }
  return out;
}

function dropResume(key) {
  const st = getStore();
  try { fs.rmSync(path.join(st.tmpDir, 'resume', key), { recursive: true, force: true }); } catch (e) { /* ignore */ }
  return true;
}

/** 音频增强：响度标准化 / 降噪（视频轨直通） */
/** 运行 ffmpeg 并收集 stdout/stderr（用于响度/噪底测量，不产出文件） */
function runFFMeasure(args, timeoutMs) {
  return new Promise((resolve) => {
    let child;
    try { child = spawn(FFMPEG, args, { windowsHide: true }); } catch (e) { resolve({ ok: false, out: '', err: '' }); return; }
    let out = '', err = '';
    const timer = setTimeout(() => { try { child.kill('SIGKILL'); } catch (e) { /* ignore */ } }, timeoutMs || 60000);
    child.stdout.on('data', (d) => { out += d.toString(); });
    child.stderr.on('data', (d) => { err += d.toString(); if (err.length > 20000) err = err.slice(-12000); });
    child.on('error', () => { clearTimeout(timer); resolve({ ok: false, out, err }); });
    child.on('close', (code) => { clearTimeout(timer); resolve({ ok: code === 0, out, err }); });
  });
}

/** 两遍 loudnorm：第一遍测量实际响度，第二遍按测量值线性增益，避免单遍动态压缩造成音量起伏 */
async function measureLoudnorm(input, db) {
  const af = 'loudnorm=I=' + db + ':TP=-1.5:LRA=11:print_format=json';
  const r = await runFFMeasure(['-hide_banner', '-nostats', '-i', input, '-vn', '-af', af, '-f', 'null', '-']);
  const m = r.err.match(/\{[^{}]*"input_i"[^{}]*\}/);
  if (!m) return null;
  try {
    const j = JSON.parse(m[0]);
    const nums = ['input_i', 'input_tp', 'input_lra', 'input_thresh', 'target_offset'];
    for (const k of nums) if (!Number.isFinite(Number(j[k]))) return null;
    j.input_i = Number(j.input_i); j.input_tp = Number(j.input_tp); j.input_lra = Number(j.input_lra);
    j.input_thresh = Number(j.input_thresh); j.target_offset = Number(j.target_offset);
    if (!(j.input_i > -70)) return null;
    return j;
  } catch (e) { return null; }
}

/** 估算噪底：每 100ms 一帧 RMS，取 10 分位（只扫前 180 秒，避免长片耗时） */
async function measureNoiseFloorDb(input) {
  const af = 'aresample=16000,asetnsamples=n=1600:p=0,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=RMS_level,' +
    'ametadata=print:key=lavfi.astats.Overall.RMS_level:file=-';
  const r = await runFFMeasure(['-hide_banner', '-nostats', '-i', input, '-vn', '-t', '180', '-af', af, '-f', 'null', '-'], 45000);
  const vals = [];
  const re = /lavfi\.astats\.Overall\.RMS_level=(-?[0-9.]+|-inf)/g;
  let m;
  while ((m = re.exec(r.out)) !== null) {
    const v = Number(m[1]);
    if (Number.isFinite(v) && v < 0 && v > -90) vals.push(v);
  }
  if (vals.length < 3) return -30;
  vals.sort((a, b) => a - b);
  const q = vals[Math.floor((vals.length - 1) * 0.1)];
  return Math.max(-50, Math.min(-20, q));
}

async function audioEnhance(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  if (!info.hasAudio) return { ok: false, error: '该文件没有音频轨' };
  const mode = opts.mode === 'denoise' ? 'denoise' : 'loudnorm';
  const suffix = mode === 'denoise' ? '降噪' : '响度标准化';
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + suffix)) + '.mp4');
  // 目标响度 -14/-16/-18/-20 LUFS；降噪强度 0 轻 / 1 中 / 2 强
  const db = Math.max(-30, Math.min(-8, Number(opts.targetDb) || -16));
  const lv = Math.max(0, Math.min(2, Number(opts.strength) === undefined ? 1 : Number(opts.strength)));
  const nr = lv === 0 ? 8 : (lv === 2 ? 18 : 12);
  let af;
  if (mode === 'denoise') {
    // 与移动端一致：先按噪声底分位数估 nf，再按强度调降噪量，开启噪声跟踪自适应
    const floorDb = await measureNoiseFloorDb(opts.input);
    af = 'afftdn=nf=' + floorDb.toFixed(1) + ':nr=' + nr + ':tn=1,highpass=f=80';
  } else {
    // 两遍响度标准化：测不到（极短/静音）回退单遍
    const m = await measureLoudnorm(opts.input, db);
    if (m) {
      af = 'loudnorm=I=' + db + ':TP=-1.5:LRA=11:measured_I=' + m.input_i.toFixed(2) +
        ':measured_TP=' + m.input_tp.toFixed(2) + ':measured_LRA=' + m.input_lra.toFixed(2) +
        ':measured_thresh=' + m.input_thresh.toFixed(2) + ':offset=' + m.target_offset.toFixed(2) +
        ':linear=true:print_format=summary';
    } else {
      af = 'loudnorm=I=' + db + ':TP=-1.5:LRA=11';
    }
  }
  const args = ['-i', opts.input, '-c:v', 'copy', '-af', af, '-c:a', 'aac', '-b:a', '192k', '-movflags', '+faststart', out];
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/* ---------------- 字幕解析 / ASS 生成 / HDR→SDR 色调映射 ---------------- */

/** 字幕时间串 → 毫秒（支持 00:00:01,200 / 0:00:01.20 / 00:00:01.200） */
function parseSubTime(str) {
  const m = String(str || '').trim().match(/(\d+):(\d{1,2}):(\d{1,2})[.,](\d{1,3})/);
  if (!m) return -1;
  let ms = Number(m[4]);
  if (m[4].length === 2) ms *= 10;
  else if (m[4].length === 1) ms *= 100;
  return ((Number(m[1]) * 3600 + Number(m[2]) * 60 + Number(m[3])) * 1000) + ms;
}

/** 去掉 ASS 覆盖标签 / HTML 标签，恢复换行 */
function cleanSubText(t) {
  return String(t || '')
    .replace(/\{[^}]*\}/g, '')
    .replace(/<[^>]+>/g, '')
    .replace(/\\N/g, '\n')
    .replace(/\\n/g, '\n')
    .replace(/\\h/g, ' ')
    .trim();
}

/** 解析字幕文件为 [{ t0Ms, t1Ms, text }]（支持 srt / ass / ssa / vtt） */
function parseSubtitleFile(file) {
  let raw = '';
  try { raw = fs.readFileSync(file, 'utf8'); } catch (e) { return []; }
  raw = raw.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n');
  const ext = path.extname(file).toLowerCase();
  const cues = [];
  if (ext === '.ass' || ext === '.ssa' || raw.indexOf('[Events]') >= 0) {
    let section = '';
    let fmt = null;
    for (const line of raw.split('\n')) {
      const lm = line.trim().match(/^\[(.+)\]$/);
      if (lm) { section = lm[1].toLowerCase(); continue; }
      if (section !== 'events') continue;
      if (/^format\s*:/i.test(line)) {
        fmt = line.slice(line.indexOf(':') + 1).split(',').map((x) => x.trim().toLowerCase());
        continue;
      }
      if (!/^dialogue\s*:/i.test(line)) continue;
      const rest = line.slice(line.indexOf(':') + 1);
      const parts = rest.split(',');
      let si = 1, ei = 2, ti = 9;
      if (fmt) {
        const a = fmt.indexOf('start'); const b = fmt.indexOf('end'); const c = fmt.indexOf('text');
        if (a >= 0 && b >= 0 && c >= 0) { si = a; ei = b; ti = c; }
      }
      const t0 = parseSubTime(parts[si]);
      const t1 = parseSubTime(parts[ei]);
      const text = cleanSubText(parts.slice(ti).join(','));
      if (t0 >= 0 && t1 > t0 && text) cues.push({ t0Ms: t0, t1Ms: t1, text });
    }
    cues.sort((a, b) => a.t0Ms - b.t0Ms);
    return cues;
  }
  // SRT / VTT：按空行分块，找含 --> 的时间行
  const blocks = raw.split(/\n{2,}/);
  for (const blk of blocks) {
    const lines = blk.split('\n').map((x) => x.trim());
    const ti = lines.findIndex((l) => l.indexOf('-->') >= 0);
    if (ti < 0) continue;
    const tp = lines[ti].split('-->');
    const t0 = parseSubTime(tp[0]);
    const t1 = parseSubTime(tp[1]);
    const text = cleanSubText(lines.slice(ti + 1).join('\n'));
    if (t0 >= 0 && t1 > t0 && text) cues.push({ t0Ms: t0, t1Ms: t1, text });
  }
  cues.sort((a, b) => a.t0Ms - b.t0Ms);
  return cues;
}

/** 生成 SRT 文本（cues 为毫秒时间，调用方负责按偏移后的时间传入） */
function srtTime(ms) {
  const v = Math.max(0, Math.round(Number(ms) || 0));
  const p2 = (n) => (n < 10 ? '0' + n : '' + n);
  const p3 = (n) => (n < 10 ? '00' + n : (n < 100 ? '0' + n : '' + n));
  const hr = Math.floor(v / 3600000);
  const min = Math.floor(v / 60000) % 60;
  const sec = Math.floor(v / 1000) % 60;
  const msPart = v % 1000;
  return p2(hr) + ':' + p2(min) + ':' + p2(sec) + ',' + p3(msPart);
}

function serializeSrt(cues) {
  const list = Array.isArray(cues) ? cues : [];
  let out = '';
  let idx = 1;
  for (const c of list) {
    if (!c) continue;
    const t0Ms = Math.round(Number(c.t0Ms));
    const t1Ms = Math.round(Number(c.t1Ms));
    const text = String(c.text == null ? '' : c.text).replace(/\r/g, '').trim();
    if (!Number.isFinite(t0Ms) || !Number.isFinite(t1Ms) || t0Ms < 0 || t1Ms <= t0Ms || !text) continue;
    out += (idx++) + '\n' + srtTime(t0Ms) + ' --> ' + srtTime(t1Ms) + '\n' + text + '\n\n';
  }
  return out;
}

function assTime(ms) {
  const v = Math.max(0, Math.round(Number(ms) || 0));
  const cs = Math.floor(v / 10) % 100;
  const sec = Math.floor(v / 1000) % 60;
  const min = Math.floor(v / 60000) % 60;
  const hr = Math.floor(v / 3600000);
  const p2 = (n) => (n < 10 ? '0' + n : '' + n);
  return hr + ':' + p2(min) + ':' + p2(sec) + '.' + p2(cs);
}

/** 生成带样式的 ASS：字号以 1080P 为基准按显示高度换算，字幕中心对准 posRatio 占比处（与预览同一口径） */
function buildAss(cues, opts) {
  const W = Math.max(2, (Number(opts.dispW) || 1280) & ~1);
  const H = Math.max(2, (Number(opts.dispH) || 720) & ~1);
  const fontSize = Math.max(12, Math.min(48, Math.round(Number(opts.fontSize) || 24)));
  const fontPx = Math.max(8, Math.round(fontSize * H / 1080));
  let ratio = Number(opts.posRatio);
  if (!(ratio > 0.03 && ratio < 0.99)) {
    const pv = Math.max(0, Math.min(2, Number(opts.pos)));
    ratio = pv === 0 ? 0.10 : (pv === 1 ? 0.50 : 0.90);
  }
  const fontName = process.platform === 'win32' ? 'Microsoft YaHei' : 'PingFang SC';
  const outline = Math.max(1, Math.round(fontPx * 0.10));
  const marginLR = Math.round(W * 0.05);
  let out = '[Script Info]\nScriptType: v4.00+\nPlayResX: ' + W + '\nPlayResY: ' + H +
    '\nWrapStyle: 0\nScaledBorderAndShadow: yes\nYCbCr Matrix: TV.709\n\n' +
    '[V4+ Styles]\n' +
    'Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n' +
    'Style: Default,' + fontName + ',' + fontPx + ',&H00FFFFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,' +
    outline + ',0,5,' + marginLR + ',' + marginLR + ',0,1\n\n' +
    '[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n';
  const cx = Math.round(W / 2);
  const cy = Math.round(H * ratio);
  let n = 0;
  for (const c of cues) {
    if (n >= 900) break;
    const text = String(c.text || '').trim();
    if (!text || c.t1Ms <= c.t0Ms) continue;
    out += 'Dialogue: 0,' + assTime(c.t0Ms) + ',' + assTime(c.t1Ms) + ',Default,,0,0,0,,{\\an5\\pos(' + cx + ',' + cy + ')}' +
      text.replace(/\r/g, '').replace(/\n/g, '\\N') + '\n';
    n++;
  }
  return out;
}

/** 源片 HDR 类型：'hlg' / 'pq' / '' */
function hdrKindOf(info) {
  const t = String((info && info.colorTransfer) || '').toLowerCase();
  if (t === 'arib-std-b67') return 'hlg';
  if (t === 'smpte2084') return 'pq';
  return '';
}

/**
 * HDR(HLG/PQ) → SDR BT.709 色调映射链（与鸿蒙端同一标定模型）：
 * HLG: lin=(invOETF)^0.64；PQ: lin=(nits/1000)^0.535；过 sRGB 曲线 + 2020→709 合并色域矩阵。
 * 用 lutrgb 16bit 查找表实现（纯 CPU，不依赖 zscale，Win/Mac 内置 ffmpeg 通用）。
 */
function buildHdrFilters(kind) {
  const e = '(val/65535)';
  let lin;
  if (kind === 'pq') {
    const m1 = 0.1593017578125, m2 = 78.84375, c1 = 0.8359375, c2 = 18.8515625, c3 = 18.6875;
    const pw = 'pow(' + e + ',' + (1 / m2).toFixed(10) + ')';
    lin = 'pow(max(10000*pow(max(' + pw + '-' + c1 + ',0)/max(' + c2 + '-' + c3 + '*' + pw + ',0.00001),' +
      (1 / m1).toFixed(10) + ')/1000,0),0.535)';
  } else {
    const inv = 'if(lte(' + e + ',0.5),pow(' + e + ',2)/3,(exp((' + e + '-0.55991073)/0.17883277)+0.28466892)/12)';
    lin = 'pow(max(' + inv + ',0),0.64)';
  }
  const lc = 'min(max(' + lin + ',0),1)';
  const ex = '65535*if(lte(' + lc + ',0.0031308),12.92*' + lc + ',1.055*pow(' + lc + ',1/2.4)-0.055)';
  /* 合并色域/饱和矩阵 K / 2（colorchannelmixer 系数上限 2），随后整体 ×2 还原 */
  const hk = [1.10985, -0.54695, -0.06285, -0.13975, 0.6574, -0.0177, -0.06525, -0.20605, 0.7712];
  const mix = 'colorchannelmixer=rr=' + hk[0] + ':rg=' + hk[1] + ':rb=' + hk[2] +
    ':gr=' + hk[3] + ':gg=' + hk[4] + ':gb=' + hk[5] +
    ':br=' + hk[6] + ':bg=' + hk[7] + ':bb=' + hk[8];
  return "scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r='" + ex + "':g='" + ex + "':b='" + ex + "'," +
    mix + ',colorchannelmixer=rr=2:gg=2:bb=2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,' +
    'setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709';
}

/** 字幕烧录：把 SRT/ASS 硬烧进画面（HDR 源先色调映射到 SDR，输出显式标注 BT.709） */
async function burnSubtitle(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  let cues = null;
  if (Array.isArray(opts.cues)) {
    cues = [];
    for (const c of opts.cues) {
      if (!c || typeof c !== 'object') continue;
      const t0Ms = Math.round(Number(c.t0Ms));
      const t1Ms = Math.round(Number(c.t1Ms));
      if (!Number.isFinite(t0Ms) || !Number.isFinite(t1Ms) || t0Ms < 0 || t1Ms <= t0Ms) continue;
      const text = String(c.text == null ? '' : c.text).replace(/\r/g, '').trim();
      if (!text) continue;
      cues.push({ t0Ms, t1Ms, text: text.slice(0, 4000) });
      if (cues.length >= 2000) break;
    }
    if (!cues.length) return { ok: false, error: '当前字幕没有可烧录的条目（可能文本为空或偏移后时间无效）' };
  } else {
    const srt = String(opts.subtitle || '');
    if (!srt || !fs.existsSync(srt)) return { ok: false, error: '字幕文件不存在' };
    cues = parseSubtitleFile(srt);
    if (!cues.length) return { ok: false, error: '字幕文件没有解析到条目，请确认是 SRT / ASS / VTT' };
  }
  const dispW = info.displayWidth || info.width || 1280;
  const dispH = info.displayHeight || info.height || 720;
  const fontSize = Math.max(12, Math.min(48, Math.round(Number(opts.fontSize) || 24)));
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_字幕')) + '.mp4');
  const assPath = path.join(st.tmpDir, 'sub_' + Date.now() + '_' + Math.random().toString(36).slice(2, 7) + '.ass');
  try {
    fs.mkdirSync(st.tmpDir, { recursive: true });
    fs.writeFileSync(assPath, buildAss(cues, {
      dispW, dispH, fontSize,
      posRatio: opts.posRatio,
      pos: opts.pos
    }), 'utf8');
  } catch (e) {
    return { ok: false, error: '写入字幕样式失败: ' + e.message };
  }
  // filter 内路径：统一正斜杠，转义 Windows 盘符冒号与单引号
  const p = assPath.replace(/\\/g, '/').replace(/:/g, '\\:').replace(/'/g, "\\'");
  const vfParts = [];
  const hdr = hdrKindOf(info);
  if (hdr) vfParts.push(buildHdrFilters(hdr));
  vfParts.push("subtitles='" + p + "'");
  if (info.rotation && Math.abs(info.rotation) % 360 !== 0) {
    // ffmpeg 默认按旋转元数据自动转正后再套滤镜，这里无需额外处理
  }
  const args = ['-i', opts.input, '-vf', vfParts.join(','), '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20',
    '-pix_fmt', 'yuv420p',
    '-color_primaries', 'bt709', '-color_trc', 'bt709', '-colorspace', 'bt709', '-color_range', 'tv'];
  if (info.hasAudio) args.push('-c:a', 'aac', '-b:a', '160k');
  args.push('-movflags', '+faststart', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
  try { fs.unlinkSync(assPath); } catch (e) { /* ignore */ }
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 字幕烧录预览帧：HDR 源按同一色调映射链转 SDR 再截图，保证预览与成片观感一致 */
async function previewFrame(file, timeSec, outPath, transfer) {
  const kind = transfer === 'smpte2084' ? 'pq' : (transfer === 'arib-std-b67' ? 'hlg' : '');
  const parts = [];
  if (kind) parts.push(buildHdrFilters(kind));
  parts.push('scale=960:-2');
  if (/\.jpe?g$/i.test(outPath)) parts.push('format=yuvj420p');
  const args = ['-ss', Math.max(0, Number(timeSec) || 0).toFixed(3), '-i', file, '-frames:v', '1',
    '-vf', parts.join(','), '-q:v', '3', outPath];
  const r = await runFF(args, { outFile: outPath });
  return r.ok;
}

/** 转封装：mp4 / flv / m4a / wav */
async function convert(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const fmt = opts.format || 'mp4';
  const stem = cleanName(opts.name || path.parse(opts.input).name);
  const out = st.outPath(stem + (fmt === 'm4a' ? '.m4a' : (fmt === 'wav' ? '.wav' : (fmt === 'flv' ? '.flv' : '_转MP4.mp4'))));
  let args;
  if (fmt === 'm4a') {
    if (!info.hasAudio) return { ok: false, error: '该文件没有音频轨' };
    args = ['-i', opts.input, '-vn', '-c:a', 'aac', '-b:a', '192k', out];
  } else if (fmt === 'wav') {
    if (!info.hasAudio) return { ok: false, error: '该文件没有音频轨' };
    args = ['-i', opts.input, '-vn', '-c:a', 'pcm_s16le', out];
  } else if (fmt === 'flv') {
    args = ['-i', opts.input, '-c', 'copy', '-f', 'flv', out];
  } else {
    args = ['-i', opts.input, '-c', 'copy', '-movflags', '+faststart', out];
  }
  let r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
  if (!r.ok && fmt === 'flv' && !r.cancelled) {
    // FLV 不兼容的编码：重编码兜底
    try { fs.unlinkSync(out); } catch (e) { /* ignore */ }
    const args2 = ['-i', opts.input, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '21', '-pix_fmt', 'yuv420p'];
    if (info.hasAudio) args2.push('-c:a', 'aac', '-b:a', '128k');
    args2.push('-f', 'flv', out);
    r = await runFF(args2, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
  }
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 裁剪画幅 */
async function crop(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const rot = ((Number(opts.rotate) || 0) % 360 + 360) % 360;
  const swap = rot === 90 || rot === 270;
  const W = swap ? info.displayHeight : info.displayWidth;
  const H = swap ? info.displayWidth : info.displayHeight;
  let w = even(clamp(Number(opts.w) || W, 2, W));
  let h = even(clamp(Number(opts.h) || H, 2, H));
  let x = even(clamp(Number(opts.x) || 0, 0, W - w));
  let y = even(clamp(Number(opts.y) || 0, 0, H - h));
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_' + w + 'x' + h)) + '.mp4');
  const rotVf = rot === 90 ? 'transpose=1' : (rot === 270 ? 'transpose=2' : (rot === 180 ? 'transpose=1,transpose=1' : ''));
  const vf = (rotVf ? rotVf + ',' : '') + 'crop=' + w + ':' + h + ':' + x + ':' + y;
  const args = ['-i', opts.input, '-vf', vf, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '20', '-pix_fmt', 'yuv420p'];
  if (info.hasAudio) args.push('-c:a', 'copy');
  args.push('-movflags', '+faststart', out);
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 取封面帧为 PNG / JPG（JPG 可按 quality 控制画质） */
async function cover(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const t = clamp(Number(opts.time) || 0, 0, Math.max(0, info.duration - 0.05));
  const fmt = String(opts.format || 'png').toLowerCase() === 'jpg' || String(opts.format || '').toLowerCase() === 'jpeg' ? 'jpg' : 'png';
  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_封面')) + '.' + fmt);
  const args = ['-ss', t.toFixed(3), '-i', opts.input, '-frames:v', '1'];
  if (fmt === 'jpg') {
    const q = clamp(Math.round(Number(opts.quality) || 92), 60, 100);
    args.push('-q:v', String(Math.max(2, Math.round((100 - q) / 3) + 1)));
  }
  args.push(out);
  const r = await runFF(args, { jobId: opts.jobId, outFile: out });
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 拼接多个片段（自动判断能否无损 concat copy，否则统一规格重编码） */
async function concat(opts) {
  const st = getStore();
  const clips = (opts.clips || []).filter((c) => c && c.path);
  if (clips.length === 0) return { ok: false, error: '没有片段' };
  const spec = opts.spec || 'source';
  if (clips.length === 1 && spec === 'source') return clip({ input: clips[0].path, start: clips[0].start || 0, end: clips[0].end || 999999, jobId: opts.jobId, onProgress: opts.onProgress, name: opts.name });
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

  if (full && same && spec === 'source') {
    // 无损 concat demuxer
    const listFile = path.join(st.tmpDir, 'concat_' + opts.jobId + '.txt');
    const lines = ['ffconcat version 1.0'];
    for (const c of clips) {
      lines.push("file '" + c.path.replace(/\\/g, '/').replace(/'/g, "'\\''") + "'");
    }
    fs.writeFileSync(listFile, lines.join('\n'));
    const args = ['-f', 'concat', '-safe', '0', '-i', listFile, '-c', 'copy', '-movflags', '+faststart', out];
    let r = await runFF(args, { jobId: opts.jobId, duration: totalDur, onProgress: opts.onProgress, outFile: out });
    try { fs.unlinkSync(listFile); } catch (e) { /* ignore */ }
    if (r.ok) return { ok: true, path: out };
    return { ok: false, error: r.error, cancelled: r.cancelled };
  }

  // 重编码路线：按所选输出规格（默认跟随首段显示宽高，最大 1920），30fps
  let W = even(infos[0].displayWidth || 1280);
  let H = even(infos[0].displayHeight || 720);
  if (spec === '1080' || spec === '720') {
    const longEdge = spec === '1080' ? 1920 : 1280;
    const shortEdge = spec === '1080' ? 1080 : 720;
    if (H > W) { W = shortEdge; H = longEdge; } else { W = longEdge; H = shortEdge; }
  } else if (W > 1920) { H = even(H * 1920 / W); W = 1920; }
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
  const r = await runFF(args, { jobId: opts.jobId, duration: totalDur, onProgress: opts.onProgress, outFile: out });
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
  const r = await runFF(args, { jobId: opts.jobId, duration: info.duration, onProgress: opts.onProgress, outFile: out });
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

function hasAdjust(a) {
  if (!a) return false;
  return Math.abs(Number(a.brightness) || 0) > 0.01 || Math.abs(Number(a.contrast) || 0) > 0.01 || Math.abs(Number(a.saturation) || 0) > 0.01;
}

function adjustFilter(a) {
  if (!hasAdjust(a)) return '';
  const b = clamp(Number(a.brightness) || 0, -1, 1);
  const c = clamp(1 + (Number(a.contrast) || 0) / 100, 0.2, 3);
  const sat = clamp(1 + (Number(a.saturation) || 0) / 100, 0, 3);
  return 'eq=brightness=' + b.toFixed(3) + ':contrast=' + c.toFixed(3) + ':saturation=' + sat.toFixed(3);
}

async function editorExport(opts) {
  const st = getStore();
  const info = await probe(opts.input);
  if (!info.ok) return { ok: false, error: info.error };
  const srcW = info.displayWidth || info.width;
  const srcH = info.displayHeight || info.height;
  const segs = (opts.segments && opts.segments.length ? opts.segments : [{ s: 0, e: info.duration }])
    .map((s) => ({ s: Math.max(0, Number(s.s) || 0), e: Math.min(info.duration, Number(s.e) || info.duration), gapBeforeMs: Math.max(0, Math.min(10000, Number(s.gapBeforeMs) || 0)) }))
    .filter((s) => s.e - s.s > 0.03);
  if (segs.length === 0) return { ok: false, error: '没有有效片段' };
  if (segs.length) segs[0].gapBeforeMs = 0;
  const speed = clamp(Number(opts.speed) || 1, 0.25, 4);
  const srcDur = segs.reduce((a, s) => a + (s.e - s.s), 0);
  const gapSec = segs.reduce((a, s) => a + (s.gapBeforeMs || 0) / 1000, 0);
  const outDur = srcDur / speed + gapSec;

  // 原画直出：整段未做任何编辑时直接拷贝音视频流，不重编码
  const origDirect = !!opts.origDirect
    && segs.length === 1 && segs[0].s <= 0.02 && segs[0].e >= info.duration - 0.05
    && speed === 1
    && !opts.cropRatio && !(Number(opts.rotate) || 0) && !opts.mirror
    && (!opts.filterKey || opts.filterKey === 'original')
    && !hasAdjust(opts.adjust)
    && !(opts.texts && opts.texts.length)
    && !(opts.pip && opts.pip.path) && !(opts.pips && opts.pips.length)
    && !segs.some((s) => s.gapBeforeMs > 0)
    && !(opts.bgm && opts.bgm.path)
    && !opts.muted && (opts.volume === undefined || opts.volume === null || Math.abs(Number(opts.volume) - 1) < 0.01)
    && String(opts.resolution || 'source') === 'source'
    && !(Number(opts.fps) || 0)
    && /\.(mp4|m4v|mov)$/i.test(String(opts.input || ''));
  if (origDirect) {
    const outDirect = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_剪辑')) + '.mp4');
    const rDirect = await runFF(['-i', opts.input, '-c', 'copy', '-movflags', '+faststart', outDirect],
      { jobId: opts.jobId, duration: info.duration || 0, onProgress: opts.onProgress, outFile: outDirect });
    if (rDirect.ok) return { ok: true, path: outDirect, direct: true };
    if (rDirect.cancelled) return { ok: false, cancelled: true };
  }

  // 确定最终画面尺寸（裁剪比例 + 分辨率档位 + 旋转）
  const rotate = ((Number(opts.rotate) || 0) % 360 + 360) % 360;
  let cw = srcW, ch = srcH;
  const ratioKey = opts.cropRatio || '';
  if (RATIOS[ratioKey]) {
    const rw = RATIOS[ratioKey][0], rh = RATIOS[ratioKey][1];
    // 画幅比例以“成片最终方向”为准：旋转 90/270 时先按倒数比例裁剪，转正后正好得到目标画幅
    const r = (rotate === 90 || rotate === 270) ? (rh / rw) : (rw / rh);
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
  let bgmIdx = -1;
  const pipRt = [];
  const pipList = (Array.isArray(opts.pips) && opts.pips.length ? opts.pips : (opts.pip && opts.pip.path ? [opts.pip] : [])).filter((x) => x && x.path).slice(0, 4);
  for (const pp of pipList) {
    const pi = await probe(pp.path);
    if (!(pi.ok && pi.hasVideo)) continue;
    const idx = nextInput++;
    args.push('-stream_loop', '-1', '-i', pp.path);
    const sc = clamp(Number(pp.scale) || 0.32, 0.08, 1);
    const w = even(ow * sc);
    const pw = pi.displayWidth || pi.width || 16;
    const ph = pi.displayHeight || pi.height || 9;
    const h = even(w * ph / pw);
    pipRt.push({ idx, w, h, x: clamp(Number(pp.x) || 0.62, 0, 1), y: clamp(Number(pp.y) || 0.06, 0, 1), startMs: Number(pp.startMs) || 0, endMs: Number(pp.endMs) || 0 });
  }
  opts._pipRt = pipRt;
  let bgmDur = 0;
  if (opts.bgm && opts.bgm.path) {
    const bi = await probe(opts.bgm.path);
    if (bi.ok && bi.hasAudio) {
      bgmIdx = nextInput++;
      args.push('-stream_loop', '-1', '-i', opts.bgm.path);
      bgmDur = bi.duration || 0;
    }
  }
  return finishEditor(opts, info, segs, speed, rotate, ratioKey, cw, ch, ow, oh, null, args, nextInput, -1, bgmIdx, 0, 0, bgmDur, st, outDur);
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
      let vf = '[vsplit' + i + ']trim=start=' + segs[i].s.toFixed(3) + ':end=' + segs[i].e.toFixed(3) + ',setpts=PTS-STARTPTS';
      if (speed !== 1) vf += ',setpts=PTS/' + speed;
      const gMs = segs[i].gapBeforeMs || 0;
      if (i > 0 && gMs > 0) vf += ',tpad=start_mode=add:start_duration=' + (gMs / 1000).toFixed(3) + ':color=black';
      parts.push(vf + '[vseg' + i + ']');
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
    const adj = adjustFilter(opts.adjust);
    if (adj) chain.push(adj);
    // 文本/贴纸
    const rotTexts = [];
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
        if (Math.abs(Number(t.rot) || 0) > 0.5) {
          const ang = ((Number(t.rot) || 0) * Math.PI / 180);
          const cv = "color=c=black@0.0:s=" + ow + "x" + oh + ",format=rgba,drawtext=fontfile='" + fgPath(ff) + "':textfile='" + fgPath(tf) + "':fontsize=" + sz + ':fontcolor=' + color +
            (t.outline === false ? ':borderw=0' : ':borderw=' + border + ':bordercolor=black@0.75') +
            (t.bgOn ? ':box=1:boxcolor=black@0.42:boxborderw=' + Math.max(4, Math.round(sz * 0.18)) : '') +
            ':x=(w-text_w)/2:y=(h-text_h)/2,rotate=' + ang.toFixed(5) + ':ow=iw:oh=ih:c=none[rtxt' + ti + ']';
          parts.push(cv);
          rotTexts.push({ ti, nx, ny, en });
        } else {
          chain.push(dt);
        }
      });
    }
    parts.push(vLabels.join('') + 'concat=n=' + N + ':v=1:a=0[vcat]');
    let curV = 'vcat';
    if (chain.length) { parts.push('[vcat]' + chain.join(',') + '[vbase]'); curV = 'vbase'; }
    const pipRt = opts._pipRt || [];
    pipRt.forEach((pp, k) => {
      const ox = Math.round((ow - pp.w) * pp.x);
      const oy = Math.round((oh - pp.h) * pp.y);
      const p0 = Math.max(0, (Number(pp.startMs) || 0) / 1000);
      const p1 = (Number(pp.endMs) || 0) / 1000;
      let pEn = '';
      if (p0 > 0.01 || (p1 > 0.01 && p1 < outDur - 0.05)) {
        pEn = ":enable='between(t," + p0.toFixed(3) + ',' + Math.min(outDur, p1 > 0 ? p1 : outDur).toFixed(3) + ")'";
      }
      parts.push('[' + pp.idx + ':v]scale=' + pp.w + ':' + pp.h + ',setsar=1[pipv' + k + ']');
      parts.push('[' + curV + '][pipv' + k + ']overlay=' + ox + ':' + oy + ':eof_action=pass' + pEn + '[vpip' + k + ']');
      curV = 'vpip' + k;
    });
    rotTexts.forEach((rt, k) => {
      const ox = Math.round(rt.nx * ow), oy = Math.round(rt.ny * oh);
      parts.push('[' + curV + '][rtxt' + rt.ti + ']overlay=' + ox + '-overlay_w/2:' + oy + '-overlay_h/2:shortest=0' + rt.en + '[vrt' + k + ']');
      curV = 'vrt' + k;
    });
    if (curV !== 'vout') parts.push('[' + curV + ']null[vout]');
  }

  // 音频（原声静音时不构建原声链；配乐仍然独立输出，避免静音原声时把 BGM 一起丢掉）
  const wantAudio = info.hasAudio && !opts.muted;
  const hasBgm = bgmIdx >= 0;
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
      let af = '[asplit' + i + ']atrim=start=' + segs[i].s.toFixed(3) + ':end=' + segs[i].e.toFixed(3) + ',asetpts=PTS-STARTPTS';
      if (speed !== 1) af += ',' + atempoChain(speed);
      const agMs = segs[i].gapBeforeMs || 0;
      if (i > 0 && agMs > 0) af += ',adelay=' + Math.round(agMs) + ':all=1';
      parts.push(af + '[aseg' + i + ']');
      aLabels.push('[aseg' + i + ']');
    }
    parts.push(aLabels.join('') + 'concat=n=' + N + ':v=0:a=1[acat]');
    const achain = [];
    const vol = clamp(opts.volume === undefined || opts.volume === null ? 1 : Number(opts.volume), 0, 4);
    if (Math.abs(vol - 1) > 0.01) achain.push('volume=' + vol.toFixed(3));
    const volStr = achain.length ? achain.join(',') : 'anull';
    if (hasBgm) {
      parts.push(bgmChain(bgmIdx, opts.bgm.volume, outDur, opts.bgm.fadeIn, opts.bgm.fadeOut, 'abgm'));
      // BGM 自动闪避：以人声为侧链压背景音乐，说话时 BGM 自动让位（duck:false 可关闭）
      if (!opts.bgm || opts.bgm.duck !== false) {
        parts.push('[acat]' + volStr + ',aformat=sample_rates=44100:channel_layouts=stereo,asplit=2[amain][asc]');
        parts.push('[abgm][asc]sidechaincompress=threshold=0.05:ratio=8:attack=15:release=280[abgmduck]');
        parts.push('[amain][abgmduck]amix=inputs=2:duration=first:dropout_transition=0[aout]');
      } else {
        parts.push('[acat]' + volStr + '[amain]');
        parts.push('[amain][abgm]amix=inputs=2:duration=first:dropout_transition=0[aout]');
      }
    } else {
      parts.push('[acat]' + volStr + '[aout]');
    }
  } else if (hasBgm) {
    parts.push(bgmChain(bgmIdx, opts.bgm.volume, outDur, opts.bgm.fadeIn, opts.bgm.fadeOut, 'aout'));
  }

  // 输出参数
  const args2 = args.slice();
  args2.push('-filter_complex', parts.join(';'));
  if (info.hasVideo) args2.push('-map', '[vout]');
  if (wantAudio || hasBgm) args2.push('-map', '[aout]');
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
  if (wantAudio || hasBgm) args2.push('-c:a', 'aac', '-b:a', '192k');
  args2.push('-t', outDur.toFixed(3), '-movflags', '+faststart', '');

  const out = st.outPath(cleanName(opts.name || (path.parse(opts.input).name + '_剪辑')) + '.mp4');
  args2[args2.length - 1] = out;
  const r = await runFF(args2, { jobId: opts.jobId, duration: outDur, onProgress: opts.onProgress, outFile: out });
  // 清理临时文本
  for (let ti = 0; ti < (opts.texts || []).length; ti++) {
    try { fs.unlinkSync(path.join(st.tmpDir, 'text_' + opts.jobId + '_' + ti + '.txt')); } catch (e) { /* ignore */ }
  }
  return r.ok ? { ok: true, path: out } : { ok: false, error: r.error, cancelled: r.cancelled };
}

/** 抽帧缩略图（时间轴预览用） */
async function frame(file, timeSec, outPath) {
  const args = ['-ss', Math.max(0, timeSec).toFixed(3), '-i', file, '-frames:v', '1', '-vf', 'scale=640:-2', '-q:v', '4', outPath];
  const r = await runFF(args, { outFile: outPath });
  return r.ok;
}

/** 导出当前帧原尺寸图片（PNG） */
async function frameFull(file, timeSec, outPath) {
  const args = ['-ss', Math.max(0, Number(timeSec) || 0).toFixed(3), '-i', file, '-frames:v', '1', '-an'];
  if (/\.png$/i.test(outPath)) args.push('-compression_level', '3');
  else args.push('-q:v', '2');
  args.push(outPath);
  const r = await runFF(args, { outFile: outPath });
  return { ok: r.ok, error: r.error };
}

module.exports = {
  probe, runFF, cancelJob, clip, compress, convert, crop, cover, concat, watermark,
  editorExport, frame, frameFull, cleanName, fontFile,
  compressResumable, estimateCompress, resumeList, dropResume, audioEnhance, burnSubtitle,
  parseSubtitleFile, serializeSrt, buildAss, previewFrame, hdrKindOf, buildHdrFilters,
  getBinaries: () => ({ FFMPEG, FFPROBE }),
  _internal: { filterPreset, atempoChain }
};