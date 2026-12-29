// 映刻 · 媒体处理层（Rust 版，对应 Electron src/main/ffmpeg.js）
// 覆盖：无损剪切 / 压缩（含 H.265 候选与分片续跑）/ 转封装 / 裁剪 / 封面 / 拼接 / 去水印 / 音频增强 / 字幕烧录 / 剪辑导出 / 压缩估算
use std::fs;
use std::path::{Path, PathBuf};

use regex::Regex;
use serde_json::{json, Value};
use sha1::{Digest, Sha1};
use tauri::{AppHandle, Emitter};
use tokio::process::Command;

use crate::ffmpeg::{self, Cue, Jobs, RunOpts, RunResult};
use crate::store::{clean_name_for_api, now_ms};

pub struct Ctx<'a> {
    pub app: Option<&'a AppHandle>,
    pub jobs: &'a Jobs,
    pub out_dir: &'a Path,
    pub tmp_dir: &'a Path,
    pub job_id: Option<String>,
}

impl<'a> Ctx<'a> {
    fn out_path(&self, name: &str) -> String {
        let base = clean_name_for_api(name);
        let _ = fs::create_dir_all(self.out_dir);
        let (stem, ext) = match base.rfind('.') {
            Some(i) if i > 0 => (base[..i].to_string(), base[i..].to_string()),
            _ => (base.clone(), String::new()),
        };
        let mut p = self.out_dir.join(&base);
        let mut i = 1;
        while p.exists() {
            p = self.out_dir.join(format!("{}_{}{}", stem, i, ext));
            i += 1;
        }
        p.to_string_lossy().to_string()
    }
    fn emit(&self, pct: i64) {
        if let (Some(app), Some(id)) = (self.app, &self.job_id) {
            let _ = app.emit("job:progress", json!({ "jobId": id, "pct": pct.clamp(0, 100) }));
        }
    }
    async fn run(&self, args: Vec<String>, duration: f64, out_file: Option<&str>) -> RunResult {
        self.run_mapped(args, duration, out_file, 0.0, 100.0).await
    }
    async fn run_mapped(&self, args: Vec<String>, duration: f64, out_file: Option<&str>, base: f64, span: f64) -> RunResult {
        ffmpeg::run_ff(args, RunOpts {
            job_id: self.job_id.as_deref(),
            duration,
            app: self.app,
            jobs: Some(self.jobs),
            out_file: out_file.map(PathBuf::from),
            progress_base: base,
            progress_span: span,
        }).await
    }
}

/* ---------------- 通用小工具 ---------------- */
fn sget<'a>(v: &'a Value, k: &str) -> &'a str {
    v.get(k).and_then(|x| x.as_str()).unwrap_or("")
}
fn fget(v: &Value, k: &str) -> f64 {
    match v.get(k) {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0),
        Some(Value::String(s)) => s.trim().parse::<f64>().unwrap_or(0.0),
        _ => 0.0,
    }
}
fn has_f(v: &Value, k: &str) -> bool {
    match v.get(k) {
        Some(Value::Number(_)) => true,
        Some(Value::String(s)) => s.trim().parse::<f64>().is_ok(),
        _ => false,
    }
}
fn bget(v: &Value, k: &str) -> bool {
    v.get(k).and_then(|x| x.as_bool()).unwrap_or(false)
}
fn arr<'a>(v: &'a Value, k: &str) -> &'a [Value] {
    v.get(k).and_then(|x| x.as_array()).map(|a| a.as_slice()).unwrap_or(&[])
}
fn clampf(v: f64, a: f64, b: f64) -> f64 {
    if v < a { a } else if v > b { b } else { v }
}
fn even(n: f64) -> i64 {
    let mut r = n.round() as i64;
    if r % 2 != 0 { r -= 1; }
    r
}
fn clean_name(s: &str) -> String {
    clean_name_for_api(s)
}
fn file_stem(p: &str) -> String {
    Path::new(p).file_stem().and_then(|s| s.to_str()).unwrap_or("video").to_string()
}
fn ext_lower(p: &str) -> String {
    Path::new(p).extension().and_then(|s| s.to_str()).unwrap_or("").to_lowercase()
}

fn probe_ok(info: &Value) -> bool {
    info.get("ok").and_then(|v| v.as_bool()).unwrap_or(false)
}
fn info_f64(info: &Value, k: &str) -> f64 { fget(info, k) }
fn info_has_audio(info: &Value) -> bool { bget(info, "hasAudio") }
fn info_has_video(info: &Value) -> bool { bget(info, "hasVideo") }

fn fg_path(p: &str) -> String {
    p.replace('\\', "/").replace('\'', "").replace(':', "\\:")
}

async fn run_measure(args: Vec<String>, timeout_ms: u64) -> (bool, String, String) {
    let bin = ffmpeg::resolve_bin("ffmpeg");
    let mut cmd = Command::new(bin);
    cmd.args(&args).stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .kill_on_drop(true);
    let child = match cmd.spawn() {
        Ok(c) => c,
        Err(_) => return (false, String::new(), String::new()),
    };
    let fut = child.wait_with_output();
    match tokio::time::timeout(std::time::Duration::from_millis(timeout_ms), fut).await {
        Ok(Ok(o)) => {
            let out = String::from_utf8_lossy(&o.stdout).to_string();
            let mut err = String::from_utf8_lossy(&o.stderr).to_string();
            if err.chars().count() > 20000 { let tail: String = err.chars().rev().take(12000).collect::<String>().chars().rev().collect(); err = tail; }
            (o.status.success(), out, err)
        }
        _ => (false, String::new(), String::new()),
    }
}

/* ---------------- 编码器探测 ---------------- */
async fn video_encoders() -> Vec<String> {
    let args: Vec<String> = ["-hide_banner", "-encoders"].iter().map(|s| s.to_string()).collect();
    let (_, out, err) = run_measure(args, 10000).await;
    let text = format!("{}\n{}", out, err);
    let mut set: Vec<String> = Vec::new();
    for line in text.lines() {
        let t = line.trim();
        if !t.starts_with('V') { continue; }
        let parts: Vec<&str> = t.split_whitespace().collect();
        if parts.len() >= 2 && parts[0].len() >= 6 && !set.iter().any(|x| x == parts[1]) {
            set.push(parts[1].to_string());
        }
    }
    set
}

async fn hevc_candidates() -> Vec<String> {
    let encs = video_encoders().await;
    let mut list: Vec<String> = Vec::new();
    if cfg!(target_os = "macos") {
        if encs.iter().any(|x| x == "hevc_videotoolbox") { list.push("hevc_videotoolbox".into()); }
    } else if cfg!(windows) {
        for e in ["hevc_nvenc", "hevc_qsv", "hevc_amf"] {
            if encs.iter().any(|x| x == e) { list.push(e.to_string()); }
        }
    }
    if encs.iter().any(|x| x == "libx265") { list.push("libx265".into()); }
    list
}

struct Plan { mb: f64, audio_kbps: f64, video_kbps: f64, max_height: i64 }

fn plan_target_compress(info: &Value, target_mb: f64, keep_audio: bool) -> Result<Plan, String> {
    let dur = info_f64(info, "duration");
    if dur <= 0.0 { return Err("无法读取视频时长，不能按目标大小压缩".into()); }
    let mb = clampf(if target_mb == 0.0 { 30.0 } else { target_mb }, 1.0, 2048.0);
    let total_kbps = mb * 1024.0 * 1024.0 * 8.0 / dur / 1000.0;
    let has_audio = keep_audio && info_has_audio(info);
    let audio_kbps = if has_audio { if total_kbps >= 500.0 { 128.0 } else { 96.0 } } else { 0.0 };
    let video_kbps = (total_kbps - audio_kbps).floor().max(150.0);
    let mut max_height = 0i64;
    if video_kbps < 1800.0 { max_height = 720; }
    else if video_kbps < 3800.0 { max_height = 1080; }
    Ok(Plan { mb, audio_kbps, video_kbps, max_height })
}

fn audio_args_for(kind: &str, info: &Value, keep_audio: bool, target_audio_kbps: f64) -> Vec<String> {
    let has_audio = info_has_audio(info) && keep_audio;
    if !has_audio { return vec!["-an".into()]; }
    let kb = match kind {
        "balanced" => 128.0,
        "small" => 96.0,
        "target" => if target_audio_kbps > 0.0 { target_audio_kbps } else { 128.0 },
        _ => 192.0,
    };
    vec!["-c:a".into(), "aac".into(), "-b:a".into(), format!("{}k", kb.round() as i64)]
}

fn x264_args_for(kind: &str, video_kbps: f64) -> Vec<String> {
    if kind == "original" {
        return vec!["-c:v", "libx264", "-preset", "medium", "-crf", "20", "-pix_fmt", "yuv420p"].iter().map(|s| s.to_string()).collect();
    }
    let kb = match kind {
        "small" => 900.0,
        "target" => { let v = if video_kbps > 0.0 { video_kbps } else { 900.0 }; v.max(150.0) },
        _ => 2200.0,
    };
    vec![
        "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-b:v".into(), format!("{}k", kb.round() as i64),
        "-maxrate".into(), format!("{}k", (kb * 1.2).round() as i64),
        "-bufsize".into(), format!("{}k", (kb * 2.0).round() as i64),
        "-pix_fmt".into(), "yuv420p".into(),
    ]
}

fn hevc_args_for(enc: &str, kind: &str, video_kbps: f64, info: &Value) -> Vec<String> {
    let mut args: Vec<String> = vec!["-c:v".into(), enc.into(), "-pix_fmt".into(), "yuv420p".into(), "-tag:v".into(), "hvc1".into()];
    if enc == "hevc_videotoolbox" { args.push("-allow_sw".into()); args.push("1".into()); }
    if enc == "libx265" {
        args.push("-preset".into()); args.push("medium".into());
        if kind == "original" {
            args.push("-crf".into()); args.push("23".into());
        } else {
            let kb = match kind {
                "balanced" => 1600.0,
                "small" => 650.0,
                _ => { let v = if video_kbps > 0.0 { video_kbps } else { 900.0 }; v.max(150.0) },
            };
            args.extend(["-b:v".into(), format!("{}k", kb.round() as i64),
                "-maxrate".into(), format!("{}k", (kb * 1.2).round() as i64),
                "-bufsize".into(), format!("{}k", (kb * 2.0).round() as i64)]);
        }
        args.push("-x265-params".into()); args.push("log-level=error".into());
    } else {
        let kb = match kind {
            "original" => (info_f64(info, "bitrate") * 0.72 / 1000.0).max(1200.0).round(),
            "balanced" => 1600.0,
            "small" => 650.0,
            _ => { let v = if video_kbps > 0.0 { video_kbps } else { 900.0 }; v.max(150.0) },
        };
        args.extend(["-b:v".into(), format!("{}k", kb.round() as i64),
            "-maxrate".into(), format!("{}k", (kb * 1.2).round() as i64),
            "-bufsize".into(), format!("{}k", (kb * 2.0).round() as i64)]);
    }
    args
}

/* ---------------- 1. 无损剪切 ---------------- */
async fn do_clip(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪切", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let start = fget(opts, "start").max(0.0);
    let end = fget(opts, "end").max(start + 0.1);
    let dur = (end - start).max(0.1);
    let args: Vec<String> = vec!["-ss".into(), format!("{:.3}", start), "-i".into(), input.clone(), "-t".into(), format!("{:.3}", dur),
        "-c".into(), "copy".into(), "-avoid_negative_ts".into(), "make_zero".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let r = ctx.run(args, 0.0, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 2. 压缩估算 ---------------- */
fn estimate_compress(info: &Value, level: &str, target_mb: f64) -> Value {
    if !probe_ok(info) { return json!({ "bytes": 0, "sec": 0 }); }
    let dur = info_f64(info, "duration");
    let bits = if level == "small" { 900000.0 + 96000.0 } else if level == "balanced" { 2200000.0 + 128000.0 } else { 0.0 };
    let bytes = if level == "target" {
        (clampf(if target_mb == 0.0 { 30.0 } else { target_mb }, 1.0, 2048.0) * 1048576.0).round()
    } else if level == "original" {
        (info_f64(info, "bitrate") * dur / 8.0 * 0.92).round()
    } else {
        (bits * dur / 8.0).round()
    };
    let speed = match level { "small" => 5.5, "balanced" => 4.2, "target" => 4.2, _ => 1.8 };
    let sec = if dur > 0.0 { ((dur / speed).round() as i64).max(3) } else { 0 };
    json!({ "bytes": bytes as i64, "sec": sec })
}

/* ---------------- 3. 压缩 ---------------- */
async fn do_compress(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let kind = if sget(opts, "level").is_empty() { "balanced" } else { sget(opts, "level") };
    let keep_audio = opts.get("keepAudio").and_then(|v| v.as_bool()) != Some(false);
    let mut plan: Option<Plan> = None;
    if kind == "target" {
        match plan_target_compress(&info, fget(opts, "targetMb"), keep_audio) {
            Ok(p) => plan = Some(p),
            Err(e) => return json!({ "ok": false, "error": e }),
        }
    }
    let suffix = match kind {
        "original" => "原画压缩".to_string(),
        "balanced" => "720P压缩".to_string(),
        "small" => "480P压缩".to_string(),
        _ => format!("目标{}MB", plan.as_ref().map(|p| p.mb.round() as i64).unwrap_or(30)),
    };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let disp_h = info_f64(&info, "displayHeight");
    let mut vf = String::new();
    if kind == "balanced" && disp_h > 720.0 { vf = "scale=-2:720".into(); }
    else if kind == "small" && disp_h > 480.0 { vf = "scale=-2:480".into(); }
    else if kind == "target" {
        if let Some(p) = &plan {
            if p.max_height > 0 && disp_h > p.max_height as f64 { vf = format!("scale=-2:{}", p.max_height); }
        }
    }
    let mut attempts: Vec<(String, Vec<String>)> = Vec::new();
    if bget(opts, "hevc") {
        for enc in hevc_candidates().await {
            attempts.push((enc.clone(), hevc_args_for(&enc, kind, plan.as_ref().map(|p| p.video_kbps).unwrap_or(0.0), &info)));
        }
    }
    attempts.push(("libx264".into(), x264_args_for(kind, plan.as_ref().map(|p| p.video_kbps).unwrap_or(0.0))));
    let mut last_err = String::new();
    for (enc, vargs) in attempts {
        let mut args: Vec<String> = vec!["-i".into(), input.clone()];
        if !vf.is_empty() { args.push("-vf".into()); args.push(vf.clone()); }
        args.extend(vargs);
        args.extend(audio_args_for(kind, &info, keep_audio, plan.as_ref().map(|p| p.audio_kbps).unwrap_or(128.0)));
        args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
        let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
        if r.ok { return json!({ "ok": true, "path": out, "encoder": enc }); }
        if r.cancelled { return json!({ "ok": false, "error": r.error, "cancelled": true }); }
        last_err = r.error;
    }
    json!({ "ok": false, "error": if last_err.is_empty() { "压缩失败".into() } else { last_err } })
}

/* ---------------- 4. 分片压缩（可续跑） ---------------- */
fn compress_args(level: &str, info: &Value, keep_audio: bool) -> Vec<String> {
    let mut args: Vec<String> = Vec::new();
    let disp_h = info_f64(info, "displayHeight");
    if level == "balanced" && disp_h > 720.0 { args.extend(["-vf".into(), "scale=-2:720".into()]); }
    if level == "small" && disp_h > 480.0 { args.extend(["-vf".into(), "scale=-2:480".into()]); }
    args.extend(x264_args_for(level, 0.0));
    args.extend(audio_args_for(level, info, keep_audio, 128.0));
    args
}

async fn do_compress_resumable(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let level = if sget(opts, "level").is_empty() { "balanced" } else { sget(opts, "level") };
    let keep_audio = opts.get("keepAudio").and_then(|v| v.as_bool()) != Some(false);
    let mtime = fs::metadata(&input).ok().and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
    let size = info_f64(&info, "size") as u64;
    let key_src = format!("{}|{}|{}|{}|{}", input, level, if keep_audio { "1" } else { "0" }, mtime, size);
    let mut hasher = Sha1::new();
    hasher.update(key_src.as_bytes());
    let key: String = format!("{:x}", hasher.finalize()).chars().take(12).collect();
    let work_dir = ctx.tmp_dir.join("resume").join(&key);
    let _ = fs::create_dir_all(&work_dir);
    let total = info_f64(&info, "duration");
    let chunk = 60.0f64;
    let count = ((total / chunk).ceil() as i64).max(1);
    let enc = compress_args(level, &info, keep_audio);
    let mut done_count = 0i64;
    for i in 0..count {
        let part = work_dir.join(format!("p{}.mp4", i));
        let part_s = part.to_string_lossy().to_string();
        let ok_chunk = fs::metadata(&part).map(|m| m.len() > 1024).unwrap_or(false);
        if ok_chunk {
            done_count += 1;
            ctx.emit((((i + 1) as f64 / count as f64) * 95.0).round().min(95.0) as i64);
            continue;
        }
        let start = i as f64 * chunk;
        let len = chunk.min((total - start).max(0.1));
        let mut args: Vec<String> = vec!["-ss".into(), format!("{}", start), "-t".into(), format!("{}", len), "-i".into(), input.clone()];
        args.extend(enc.clone());
        args.extend(["-movflags".into(), "+faststart".into(), part_s.clone()]);
        let base = (i as f64 / count as f64) * 95.0;
        let span = 95.0 / count as f64;
        let r = ctx.run_mapped(args, len, None, base, span).await;
        if r.cancelled {
            let _ = fs::remove_file(&part);
            return json!({ "ok": false, "error": format!("已取消，已完成 {}/{} 段，可继续", done_count, count),
                "cancelled": true, "resumable": true, "key": key, "done": done_count, "total": count });
        }
        if !r.ok {
            let _ = fs::remove_file(&part);
            return json!({ "ok": false, "error": r.error, "resumable": true, "key": key, "done": done_count, "total": count });
        }
        done_count += 1;
    }
    let suffix = match level { "original" => "原画压缩", "balanced" => "720P压缩", _ => "480P压缩" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let list_file = work_dir.join("list.txt");
    let mut lines: Vec<String> = Vec::new();
    for i in 0..count {
        let p = work_dir.join(format!("p{}.mp4", i)).to_string_lossy().replace('\\', "/").replace('\'', "'\\''");
        lines.push(format!("file '{}'", p));
    }
    let _ = fs::write(&list_file, format!("{}\n", lines.join("\n")));
    ctx.emit(97);
    let args: Vec<String> = vec!["-f".into(), "concat".into(), "-safe".into(), "0".into(), "-i".into(),
        list_file.to_string_lossy().to_string(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let rc = ctx.run(args, total, Some(&out)).await;
    if !rc.ok {
        return json!({ "ok": false, "error": rc.error, "cancelled": rc.cancelled, "resumable": true, "key": key, "done": count, "total": count });
    }
    let _ = fs::remove_dir_all(&work_dir);
    json!({ "ok": true, "path": out })
}

pub fn resume_list(tmp_dir: &Path) -> Value {
    let dir = tmp_dir.join("resume");
    let mut out: Vec<Value> = Vec::new();
    let rd = match fs::read_dir(&dir) { Ok(r) => r, Err(_) => return json!([]) };
    let re = Regex::new(r"^p\d+\.mp4$").unwrap();
    for ent in rd.flatten() {
        let key = ent.file_name().to_string_lossy().to_string();
        let d = ent.path();
        let mut parts = 0i64;
        let mut bytes = 0u64;
        if let Ok(rd2) = fs::read_dir(&d) {
            for e2 in rd2.flatten() {
                if re.is_match(&e2.file_name().to_string_lossy()) {
                    parts += 1;
                    bytes += e2.metadata().map(|m| m.len()).unwrap_or(0);
                }
            }
        }
        if parts > 0 {
            out.push(json!({ "key": key, "parts": parts, "bytes": bytes, "at": now_ms() }));
        }
    }
    json!(out)
}

pub fn drop_resume(tmp_dir: &Path, key: &str) -> bool {
    if key.is_empty() || key.contains('/') || key.contains('\\') || key.contains("..") { return true; }
    let _ = fs::remove_dir_all(tmp_dir.join("resume").join(key));
    true
}

/* ---------------- 5. 音频增强 ---------------- */
async fn measure_loudnorm(input: &str, db: f64) -> Option<Value> {
    let af = format!("loudnorm=I={}:TP=-1.5:LRA=11:print_format=json", db);
    let args: Vec<String> = vec!["-hide_banner".into(), "-nostats".into(), "-i".into(), input.into(), "-vn".into(),
        "-af".into(), af, "-f".into(), "null".into(), "-".into()];
    let (_, _, err) = run_measure(args, 60000).await;
    let re = Regex::new(r#"\{[^{}]*"input_i"[^{}]*\}"#).unwrap();
    let m = re.find(&err)?;
    let j: Value = serde_json::from_str(m.as_str()).ok()?;
    for k in ["input_i", "input_tp", "input_lra", "input_thresh", "target_offset"] {
        let s = j.get(k).and_then(|v| v.as_str()).unwrap_or("");
        if s.parse::<f64>().is_err() { return None; }
    }
    let input_i = j.get("input_i").and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok()).unwrap_or(-99.0);
    if !(input_i > -70.0) { return None; }
    Some(j)
}

async fn measure_noise_floor_db(input: &str) -> f64 {
    let af = "aresample=16000,asetnsamples=n=1600:p=0,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=RMS_level,ametadata=print:key=lavfi.astats.Overall.RMS_level:file=-";
    let args: Vec<String> = vec!["-hide_banner".into(), "-nostats".into(), "-i".into(), input.into(), "-vn".into(),
        "-t".into(), "180".into(), "-af".into(), af.into(), "-f".into(), "null".into(), "-".into()];
    let (_, out, _) = run_measure(args, 45000).await;
    let re = Regex::new(r"lavfi\.astats\.Overall\.RMS_level=(-?[0-9.]+|-inf)").unwrap();
    let mut vals: Vec<f64> = Vec::new();
    for c in re.captures_iter(&out) {
        if let Ok(v) = c[1].parse::<f64>() {
            if v.is_finite() && v < 0.0 && v > -90.0 { vals.push(v); }
        }
    }
    if vals.len() < 3 { return -30.0; }
    vals.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let q = vals[((vals.len() - 1) as f64 * 0.1).floor() as usize];
    clampf(q, -50.0, -20.0)
}

async fn do_audio_enhance(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
    let mode = if sget(opts, "mode") == "denoise" { "denoise" } else { "loudnorm" };
    let suffix = if mode == "denoise" { "降噪" } else { "响度标准化" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let db = clampf(if has_f(opts, "targetDb") { fget(opts, "targetDb") } else { -16.0 }, -30.0, -8.0);
    let lv = if has_f(opts, "strength") { clampf(fget(opts, "strength").round(), 0.0, 2.0) } else { 1.0 };
    let nr = if lv == 0.0 { 8 } else if lv == 2.0 { 18 } else { 12 };
    let af = if mode == "denoise" {
        let floor = measure_noise_floor_db(&input).await;
        format!("afftdn=nf={:.1}:nr={}:tn=1,highpass=f=80", floor, nr)
    } else {
        match measure_loudnorm(&input, db).await {
            Some(m) => {
                let g = |k: &str| m.get(k).and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok()).unwrap_or(0.0);
                format!("loudnorm=I={}:TP=-1.5:LRA=11:measured_I={:.2}:measured_TP={:.2}:measured_LRA={:.2}:measured_thresh={:.2}:offset={:.2}:linear=true:print_format=summary",
                    db, g("input_i"), g("input_tp"), g("input_lra"), g("input_thresh"), g("target_offset"))
            }
            None => format!("loudnorm=I={}:TP=-1.5:LRA=11", db),
        }
    };
    let args: Vec<String> = vec!["-i".into(), input, "-c:v".into(), "copy".into(), "-af".into(), af,
        "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 6. 字幕烧录 ---------------- */
fn collect_cues(raw: &[Value]) -> Vec<Cue> {
    let mut cues: Vec<Cue> = Vec::new();
    for c in raw {
        if !c.is_object() { continue; }
        let t0 = fget(c, "t0Ms").round() as i64;
        let t1 = fget(c, "t1Ms").round() as i64;
        if t0 < 0 || t1 <= t0 { continue; }
        let text: String = sget(c, "text").replace('\r', "").trim().to_string();
        if text.is_empty() { continue; }
        let text: String = text.chars().take(4000).collect();
        cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
        if cues.len() >= 2000 { break; }
    }
    cues
}

fn hdr_kind(info: &Value) -> &'static str {
    ffmpeg::hdr_kind_of_transfer(sget(info, "colorTransfer"))
}

async fn do_burn_subtitle(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let cues: Vec<Cue> = if opts.get("cues").map(|v| v.is_array()).unwrap_or(false) {
        let c = collect_cues(arr(opts, "cues"));
        if c.is_empty() { return json!({ "ok": false, "error": "当前字幕没有可烧录的条目（可能文本为空或偏移后时间无效）" }); }
        c
    } else {
        let srt = sget(opts, "subtitle").to_string();
        if srt.is_empty() || !Path::new(&srt).exists() { return json!({ "ok": false, "error": "字幕文件不存在" }); }
        let c = ffmpeg::parse_subtitle_file(&srt);
        if c.is_empty() { return json!({ "ok": false, "error": "字幕文件没有解析到条目，请确认是 SRT / ASS / VTT" }); }
        c
    };
    let disp_w = { let v = info_f64(&info, "displayWidth"); if v > 0.0 { v } else { info_f64(&info, "width").max(1280.0) } };
    let disp_h = { let v = info_f64(&info, "displayHeight"); if v > 0.0 { v } else { info_f64(&info, "height").max(720.0) } };
    let fs = clampf(if has_f(opts, "fontSize") { fget(opts, "fontSize").round() } else { 24.0 }, 12.0, 48.0) as i64;
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_字幕", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let _ = fs::create_dir_all(ctx.tmp_dir);
    let ass_path = ctx.tmp_dir.join(format!("sub_{}_{}.ass", now_ms(), (now_ms() % 99991) + 1));
    let ass_s = ass_path.to_string_lossy().to_string();
    let pos_ratio = if has_f(opts, "posRatio") { Some(fget(opts, "posRatio")) } else { None };
    let pos = if has_f(opts, "pos") { Some(fget(opts, "pos") as i64) } else { None };
    let content = ffmpeg::build_ass(&cues, disp_w as i64, disp_h as i64, fs, pos_ratio, pos);
    if let Err(e) = fs::write(&ass_path, content) {
        return json!({ "ok": false, "error": format!("写入字幕样式失败: {}", e) });
    }
    let p = ass_s.replace('\\', "/").replace(':', "\\:").replace('\'', "\\'");
    let mut vf_parts: Vec<String> = Vec::new();
    let hdr = hdr_kind(&info);
    if !hdr.is_empty() { vf_parts.push(ffmpeg::build_hdr_filters(hdr)); }
    vf_parts.push(format!("subtitles='{}'", p));
    let mut args: Vec<String> = vec!["-i".into(), input, "-vf".into(), vf_parts.join(","),
        "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(),
        "-color_primaries".into(), "bt709".into(), "-color_trc".into(), "bt709".into(),
        "-colorspace".into(), "bt709".into(), "-color_range".into(), "tv".into()];
    if info_has_audio(&info) { args.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "160k".into()]); }
    args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    let _ = fs::remove_file(&ass_path);
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 7. 转封装 ---------------- */
async fn do_convert(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let fmt = if sget(opts, "format").is_empty() { "mp4" } else { sget(opts, "format") };
    let raw_stem = if sget(opts, "name").is_empty() { file_stem(&input) } else { sget(opts, "name").to_string() };
    let stem = clean_name(&raw_stem);
    let suffix = match fmt { "m4a" => ".m4a", "wav" => ".wav", "flv" => ".flv", _ => "_转MP4.mp4" };
    let out = ctx.out_path(&format!("{}{}", stem, suffix));
    let args: Vec<String> = if fmt == "m4a" {
        if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
        vec!["-i".into(), input.clone(), "-vn".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into(), out.clone()]
    } else if fmt == "wav" {
        if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
        vec!["-i".into(), input.clone(), "-vn".into(), "-c:a".into(), "pcm_s16le".into(), out.clone()]
    } else if fmt == "flv" {
        vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-f".into(), "flv".into(), out.clone()]
    } else {
        vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()]
    };
    let mut r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if !r.ok && fmt == "flv" && !r.cancelled {
        let _ = fs::remove_file(&out);
        let mut args2: Vec<String> = vec!["-i".into(), input, "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(),
            "-crf".into(), "21".into(), "-pix_fmt".into(), "yuv420p".into()];
        if info_has_audio(&info) { args2.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "128k".into()]); }
        args2.extend(["-f".into(), "flv".into(), out.clone()]);
        r = ctx.run(args2, info_f64(&info, "duration"), Some(&out)).await;
    }
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 8. 裁剪画幅 ---------------- */
async fn do_crop(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let rot = ((fget(opts, "rotate") % 360.0) + 360.0) % 360.0;
    let swap = rot == 90.0 || rot == 270.0;
    let dw = info_f64(&info, "displayWidth");
    let dh = info_f64(&info, "displayHeight");
    let w_max = if swap { dh } else { dw };
    let h_max = if swap { dw } else { dh };
    let w_in = fget(opts, "w"); let h_in = fget(opts, "h");
    let w = even(clampf(if w_in > 0.0 { w_in } else { w_max }, 2.0, w_max)) as f64;
    let h = even(clampf(if h_in > 0.0 { h_in } else { h_max }, 2.0, h_max)) as f64;
    let x = even(clampf(fget(opts, "x"), 0.0, (w_max - w).max(0.0))) as f64;
    let y = even(clampf(fget(opts, "y"), 0.0, (h_max - h).max(0.0))) as f64;
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}x{}", file_stem(&input), w as i64, h as i64) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let rot_vf = if rot == 90.0 { "transpose=1" } else if rot == 270.0 { "transpose=2" } else if rot == 180.0 { "transpose=1,transpose=1" } else { "" };
    let vf = format!("{}{}crop={}:{}:{}:{}", if rot_vf.is_empty() { String::new() } else { format!("{},", rot_vf) }, "", w as i64, h as i64, x as i64, y as i64);
    let mut args: Vec<String> = vec!["-i".into(), input, "-vf".into(), vf, "-c:v".into(), "libx264".into(),
        "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(), "-pix_fmt".into(), "yuv420p".into()];
    if info_has_audio(&info) { args.extend(["-c:a".into(), "copy".into()]); }
    args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 9. 封面 ---------------- */
async fn do_cover(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let dur = info_f64(&info, "duration");
    let t = clampf(fget(opts, "time"), 0.0, (dur - 0.05).max(0.0));
    let fmt = sget(opts, "format").to_lowercase();
    let ext = if fmt == "jpg" || fmt == "jpeg" { "jpg" } else { "png" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_封面", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.{}", clean_name(&raw_name), ext));
    let mut args: Vec<String> = vec!["-ss".into(), format!("{:.3}", t), "-i".into(), input, "-frames:v".into(), "1".into()];
    if ext == "jpg" {
        let q = clampf(if has_f(opts, "quality") { fget(opts, "quality").round() } else { 92.0 }, 60.0, 100.0);
        args.push("-q:v".into());
        args.push(format!("{}", (((100.0 - q) / 3.0).round() + 1.0).max(2.0) as i64));
    }
    args.push(out.clone());
    let r = ctx.run(args, 0.0, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 10. 拼接 ---------------- */
async fn do_concat(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let raw_clips: Vec<Value> = arr(opts, "clips").iter().filter(|c| !sget(c, "path").is_empty()).cloned().collect();
    if raw_clips.is_empty() { return json!({ "ok": false, "error": "没有片段" }); }
    let spec = if sget(opts, "spec").is_empty() { "source" } else { sget(opts, "spec") };
    if raw_clips.len() == 1 && spec == "source" {
        let c = &raw_clips[0];
        let mut p = json!({
            "input": sget(c, "path"),
            "start": if has_f(c, "start") { fget(c, "start") } else { 0.0 },
            "end": if has_f(c, "end") && fget(c, "end") > 0.0 { fget(c, "end") } else { 999999.0 },
        });
        if !sget(opts, "name").is_empty() { p["name"] = json!(sget(opts, "name")); }
        return do_clip(ctx, &p).await;
    }
    let mut infos: Vec<Value> = Vec::new();
    for c in &raw_clips {
        let info = ffmpeg::probe(sget(c, "path")).await;
        if !probe_ok(&info) {
            let base = Path::new(sget(c, "path")).file_name().and_then(|s| s.to_str()).unwrap_or("");
            return json!({ "ok": false, "error": format!("无法读取片段: {}", base) });
        }
        infos.push(info);
    }
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_拼接", file_stem(sget(&raw_clips[0], "path"))) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let full = raw_clips.iter().enumerate().all(|(i, c)| {
        let start = fget(c, "start");
        let end = fget(c, "end");
        !(start > 0.05) && !(end > 0.0 && end < info_f64(&infos[i], "duration") - 0.05) && !bget(c, "mute")
    });
    let first = &infos[0];
    let same = infos.iter().all(|x| {
        info_f64(x, "width") == info_f64(first, "width") && info_f64(x, "height") == info_f64(first, "height")
            && sget(x, "videoCodec") == sget(first, "videoCodec") && sget(x, "audioCodec") == sget(first, "audioCodec")
            && info_has_audio(x) == info_has_audio(first)
    });
    let total_dur: f64 = raw_clips.iter().enumerate().map(|(i, c)| {
        let s = fget(c, "start");
        let e = if fget(c, "end") > 0.0 { fget(c, "end").min(info_f64(&infos[i], "duration")) } else { info_f64(&infos[i], "duration") };
        (e - s).max(0.0)
    }).sum();
    if full && same && spec == "source" {
        let list_file = ctx.tmp_dir.join(format!("concat_{}.txt", ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()))));
        let _ = fs::create_dir_all(ctx.tmp_dir);
        let mut lines = vec!["ffconcat version 1.0".to_string()];
        for c in &raw_clips {
            let p = sget(c, "path").replace('\\', "/").replace('\'', "'\\''");
            lines.push(format!("file '{}'", p));
        }
        let _ = fs::write(&list_file, lines.join("\n"));
        let args: Vec<String> = vec!["-f".into(), "concat".into(), "-safe".into(), "0".into(), "-i".into(),
            list_file.to_string_lossy().to_string(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()];
        let r = ctx.run(args, total_dur, Some(&out)).await;
        let _ = fs::remove_file(&list_file);
        return if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) };
    }
    // 重编码路线
    let mut w = even(info_f64(first, "displayWidth").max(1.0));
    let mut h = even(info_f64(first, "displayHeight").max(1.0));
    if w <= 0 { w = 1280; }
    if h <= 0 { h = 720; }
    if spec == "1080" || spec == "720" {
        let (long_edge, short_edge) = if spec == "1080" { (1920i64, 1080i64) } else { (1280, 720) };
        if h > w { w = short_edge; h = long_edge; } else { w = long_edge; h = short_edge; }
    } else if w > 1920 {
        h = even(h as f64 * 1920.0 / w as f64);
        w = 1920;
    }
    let fps = 30i64;
    let mut args: Vec<String> = Vec::new();
    for (i, c) in raw_clips.iter().enumerate() {
        let s = fget(c, "start").max(0.0);
        let info = &infos[i];
        let e = if fget(c, "end") > 0.0 { fget(c, "end").min(info_f64(info, "duration")) } else { info_f64(info, "duration") };
        let d = (e - s).max(0.05);
        args.extend(["-ss".into(), format!("{:.3}", s), "-t".into(), format!("{:.3}", d), "-i".into(), sget(c, "path").to_string()]);
    }
    let n = raw_clips.len();
    let mut parts: Vec<String> = Vec::new();
    let mut concat_labels: Vec<String> = Vec::new();
    let mut silent_idx = 0usize;
    for (i, c) in raw_clips.iter().enumerate() {
        parts.push(format!("[{}:v]scale={}:{}:force_original_aspect_ratio=decrease,pad={}:{}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps={},format=yuv420p[v{}]",
            i, w, h, w, h, fps, i));
        if info_has_audio(&infos[i]) {
            let vol = if bget(c, "mute") { "volume=0" } else { "volume=1" };
            parts.push(format!("[{}:a]aresample=44100,aformat=channel_layouts=stereo,{}[a{}]", i, vol, i));
        } else {
            let sidx = silent_idx;
            silent_idx += 1;
            args.extend(["-f".into(), "lavfi".into(), "-t".into(), "3600".into(), "-i".into(),
                "anullsrc=channel_layout=stereo:sample_rate=44100".into()]);
            parts.push(format!("[{}:a]aformat=channel_layouts=stereo[a{}]", n + sidx, i));
        }
        concat_labels.push(format!("[v{}][a{}]", i, i));
    }
    parts.push(format!("{}concat=n={}:v=1:a=1[vc][ac]", concat_labels.join(""), n));
    args.extend(["-filter_complex".into(), parts.join(";"), "-map".into(), "[vc]".into(), "-map".into(), "[ac]".into(),
        "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "160k".into(),
        "-movflags".into(), "+faststart".into(), "-shortest".into(), out.clone()]);
    let r = ctx.run(args, total_dur, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 11. 去水印 ---------------- */
async fn do_watermark(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let w_max = info_f64(&info, "displayWidth");
    let h_max = info_f64(&info, "displayHeight");
    let boxes: Vec<&Value> = arr(opts, "boxes").iter().filter(|b| fget(b, "w") > 2.0 && fget(b, "h") > 2.0).collect();
    if boxes.is_empty() { return json!({ "ok": false, "error": "请先在画面上框选水印区域" }); }
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_去水印", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let dur = info_f64(&info, "duration");
    let mut parts: Vec<String> = Vec::new();
    let mut cur = "[0:v]".to_string();
    for (i, b) in boxes.iter().enumerate() {
        let x = even(clampf(fget(b, "x"), 0.0, (w_max - 2.0).max(0.0))) as f64;
        let y = even(clampf(fget(b, "y"), 0.0, (h_max - 2.0).max(0.0))) as f64;
        let mut w = even(clampf(fget(b, "w"), 4.0, (w_max - x).max(4.0))) as f64;
        let mut h = even(clampf(fget(b, "h"), 4.0, (h_max - y).max(4.0))) as f64;
        if w > w_max - x { w = even(w_max - x) as f64; }
        if h > h_max - y { h = even(h_max - y) as f64; }
        let mode = if sget(b, "mode").is_empty() { "mosaic" } else { sget(b, "mode") };
        let strength = clampf(if fget(b, "strength") == 0.0 { 8.0 } else { fget(b, "strength") }, 1.0, 10.0);
        let t0 = fget(b, "t0");
        let t1 = fget(b, "t1");
        let mut enable = String::new();
        if !(t0 <= 0.001 && (t1 <= 0.0 || t1 >= dur - 0.05)) {
            let e = if t1 > 0.0 { t1 } else { dur };
            enable = format!(":enable='between(t,{:.3},{:.3})'", t0, e);
        }
        if mode == "erase" && enable.is_empty() {
            let dx = x.max(1.0);
            let dy = y.max(1.0);
            let dw = w.max(4.0).min(w_max - dx - 1.0).max(4.0);
            let dh = h.max(4.0).min(h_max - dy - 1.0).max(4.0);
            let next = format!("[e{}]", i);
            parts.push(format!("{}delogo=x={}:y={}:w={}:h={}{}", cur, dx as i64, dy as i64, dw as i64, dh as i64, next));
            cur = next;
            continue;
        }
        let next = format!("[v{}]", i);
        parts.push(format!("{}split=2[b{}a][b{}b]", cur, i, i));
        if mode == "mosaic" {
            let block = (4.0 + strength * 2.0).round();
            let bw = (w / block).round().max(1.0);
            let bh = (h / block).round().max(1.0);
            parts.push(format!("[b{}b]crop={}:{}:{}:{},scale={}:{}:flags=neighbor,scale={}:{}:flags=neighbor[reg{}]",
                i, w as i64, h as i64, x as i64, y as i64, bw as i64, bh as i64, w as i64, h as i64, i));
        } else {
            let radius = (2.0 + strength * 2.0).round();
            parts.push(format!("[b{}b]crop={}:{}:{}:{},boxblur={}:2[reg{}]",
                i, w as i64, h as i64, x as i64, y as i64, radius as i64, i));
        }
        parts.push(format!("[b{}a][reg{}]overlay={}:{}{}{}", i, i, x as i64, y as i64, enable, next));
        cur = next;
    }
    let fc = parts.join(";");
    let mut args: Vec<String> = vec!["-i".into(), input, "-filter_complex".into(), fc, "-map".into(), cur];
    if info_has_audio(&info) { args.extend(["-map".into(), "0:a:0?".into(), "-c:a".into(), "copy".into()]); }
    args.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(), "-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, dur, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 12. 剪辑导出 ---------------- */
fn atempo_chain(speed: f64) -> String {
    let mut out: Vec<f64> = Vec::new();
    let mut s = speed;
    while s > 2.0 { out.push(2.0); s /= 2.0; }
    while s < 0.5 { out.push(0.5); s /= 0.5; }
    out.push((s * 1000.0).round() / 1000.0);
    out.iter().map(|x| format!("atempo={}", x)).collect::<Vec<_>>().join(",")
}

fn filter_preset(key: &str, strength: f64) -> String {
    let k = clampf(if strength == 0.0 { 100.0 } else { strength }, 0.0, 100.0) / 100.0;
    match key {
        "warm" => format!("eq=contrast={:.3}:saturation={:.3}:brightness={:.3},colorbalance=rs={:.3}:gs={:.3}:bs={:.3}",
            1.0 + 0.06 * k, 1.0 + 0.18 * k, 0.02 * k, 0.06 * k, 0.02 * k, -0.06 * k),
        "cool" => format!("eq=contrast={:.3}:saturation={:.3},colorbalance=rs={:.3}:bs={:.3}",
            1.0 + 0.05 * k, 1.0 + 0.05 * k, -0.05 * k, 0.08 * k),
        "vivid" => format!("eq=contrast={:.3}:saturation={:.3}:brightness={:.3}",
            1.0 + 0.12 * k, 1.0 + 0.35 * k, 0.01 * k),
        "retro" => format!("curves=r='0/0 0.5/0.58 1/0.95':g='0/0 0.5/0.5 1/0.9':b='0/0.08 0.5/0.42 1/0.75',eq=saturation={:.3}:contrast={:.3}",
            1.0 - 0.2 * k, 1.0 - 0.05 * k),
        "fresh" => format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3}",
            0.04 * k, 1.0 + 0.04 * k, 1.0 + 0.1 * k),
        "sunset" => format!("colorbalance=rs={:.3}:gs={:.3}:bs={:.3},eq=saturation={:.3}",
            0.12 * k, 0.02 * k, -0.12 * k, 1.0 + 0.2 * k),
        "night" => format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3},colorbalance=bs={:.3}:rs={:.3}",
            -0.05 * k, 1.0 + 0.1 * k, 1.0 + 0.1 * k, 0.1 * k, -0.04 * k),
        "matte" => format!("curves=all='0/0.08 0.5/0.52 1/0.95',eq=saturation={:.3}:contrast={:.3}",
            1.0 - 0.15 * k, 1.0 - 0.05 * k),
        "jelly" => format!("eq=saturation={:.3}:contrast={:.3}:brightness={:.3},colorbalance=bs={:.3}",
            1.0 + 0.5 * k, 1.0 + 0.08 * k, 0.02 * k, 0.04 * k),
        _ => String::new(),
    }
}

fn ratio_of(key: &str) -> Option<(f64, f64)> {
    match key {
        "1:1" => Some((1.0, 1.0)),
        "4:3" => Some((4.0, 3.0)),
        "16:9" => Some((16.0, 9.0)),
        "9:16" => Some((9.0, 16.0)),
        "3:4" => Some((3.0, 4.0)),
        "21:9" => Some((21.0, 9.0)),
        _ => None,
    }
}

async fn has_drawtext() -> bool {
    let args: Vec<String> = vec!["-hide_banner".into(), "-filters".into()];
    let (_, out, err) = run_measure(args, 10000).await;
    let re = Regex::new(r"(^|\s)drawtext(\s|$)").unwrap();
    re.is_match(&out) || re.is_match(&err)
}

fn has_adjust(a: &Value) -> bool {
    if !a.is_object() { return false; }
    fget(a, "brightness").abs() > 0.01 || fget(a, "contrast").abs() > 0.01 || fget(a, "saturation").abs() > 0.01
}

fn adjust_filter(a: &Value) -> String {
    if !has_adjust(a) { return String::new(); }
    let b = clampf(fget(a, "brightness"), -1.0, 1.0);
    let c = clampf(1.0 + fget(a, "contrast") / 100.0, 0.2, 3.0);
    let sat = clampf(1.0 + fget(a, "saturation") / 100.0, 0.0, 3.0);
    format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3}", b, c, sat)
}

fn font_file() -> String {
    let cands: Vec<&str> = if cfg!(windows) {
        vec!["C:/Windows/Fonts/msyh.ttc", "C:/Windows/Fonts/msyhbd.ttc", "C:/Windows/Fonts/simhei.ttf", "C:/Windows/Fonts/simsun.ttc"]
    } else {
        vec!["/System/Library/Fonts/STHeiti Medium.ttc", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf", "/System/Library/Fonts/PingFang.ttc", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"]
    };
    for c in &cands { if Path::new(c).exists() { return c.to_string(); } }
    cands[0].to_string()
}

struct PipRt { idx: i32, w: i64, h: i64, x: f64, y: f64, start_ms: f64, end_ms: f64 }
struct Seg { s: f64, e: f64, gap_before_ms: f64 }

fn bgm_chain(idx: i32, volume: f64, out_dur: f64, fade_in: f64, fade_out: f64, label: &str) -> String {
    let bv = clampf(volume, 0.0, 4.0);
    let mut s = format!("[{}:a]aformat=sample_rates=44100:channel_layouts=stereo,volume={:.3}", idx, bv);
    let fi = clampf(fade_in, 0.0, 30.0f64.min(out_dur));
    let fo = clampf(fade_out, 0.0, 30.0f64.min(out_dur));
    if fi > 0.01 { s.push_str(&format!(",afade=t=in:st=0:d={:.3}", fi)); }
    if fo > 0.01 {
        let st = (out_dur - fo).max(0.0);
        s.push_str(&format!(",afade=t=out:st={:.3}:d={:.3}", st, fo));
    }
    s.push_str(&format!(",atrim=0:{:.3},asetpts=PTS-STARTPTS[{}]", out_dur, label));
    s
}

async fn do_editor(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let dur = info_f64(&info, "duration");
    let src_w = info_f64(&info, "displayWidth");
    let src_h = info_f64(&info, "displayHeight");
    let seg_vals: Vec<Value> = if opts.get("segments").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
        arr(opts, "segments").to_vec()
    } else { vec![json!({ "s": 0, "e": dur })] };
    let mut segs: Vec<Seg> = Vec::new();
    for sv in &seg_vals {
        let s = fget(sv, "s").max(0.0);
        let e = if has_f(sv, "e") { fget(sv, "e").min(dur) } else { dur };
        let gap = clampf(fget(sv, "gapBeforeMs"), 0.0, 10000.0);
        if e - s > 0.03 { segs.push(Seg { s, e, gap_before_ms: gap }); }
    }
    if segs.is_empty() { return json!({ "ok": false, "error": "没有有效片段" }); }
    if !segs.is_empty() { segs[0].gap_before_ms = 0.0; }
    let speed = clampf(if fget(opts, "speed") == 0.0 { 1.0 } else { fget(opts, "speed") }, 0.25, 4.0);
    let src_dur: f64 = segs.iter().map(|s| s.e - s.s).sum();
    let gap_sec: f64 = segs.iter().map(|s| s.gap_before_ms / 1000.0).sum();
    let out_dur = src_dur / speed + gap_sec;

    let rotated = fget(opts, "rotate");
    let orig_direct = bget(opts, "origDirect")
        && segs.len() == 1 && segs[0].s <= 0.02 && segs[0].e >= dur - 0.05
        && (speed - 1.0).abs() < 1e-9
        && sget(opts, "cropRatio").is_empty() && (rotated == 0.0) && !bget(opts, "mirror")
        && (sget(opts, "filterKey").is_empty() || sget(opts, "filterKey") == "original")
        && !has_adjust(opts.get("adjust").unwrap_or(&Value::Null))
        && arr(opts, "texts").is_empty()
        && opts.get("pip").map(|p| p.is_object() && sget(p, "path").is_empty()).unwrap_or(true)
        && arr(opts, "pips").is_empty()
        && !segs.iter().any(|s| s.gap_before_ms > 0.0)
        && opts.get("bgm").map(|b| sget(b, "path").is_empty()).unwrap_or(true)
        && !bget(opts, "muted")
        && (!has_f(opts, "volume") || (fget(opts, "volume") - 1.0).abs() < 0.01)
        && (sget(opts, "resolution").is_empty() || sget(opts, "resolution") == "source")
        && fget(opts, "fps") == 0.0
        && matches!(ext_lower(&input).as_str(), "mp4" | "m4v" | "mov");
    if orig_direct {
        let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪辑", file_stem(&input)) } else { sget(opts, "name").to_string() };
        let out_direct = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
        let args: Vec<String> = vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out_direct.clone()];
        let r = ctx.run(args, dur, Some(&out_direct)).await;
        if r.ok { return json!({ "ok": true, "path": out_direct, "direct": true }); }
        if r.cancelled { return json!({ "ok": false, "cancelled": true }); }
    }

    let rotate_raw = fget(opts, "rotate");
    let rotate = ((rotate_raw % 360.0) + 360.0) % 360.0;
    let mut cw = src_w;
    let mut ch = src_h;
    let ratio_key = sget(opts, "cropRatio");
    if let Some((rw, rh)) = ratio_of(ratio_key) {
        let r = if rotate == 90.0 || rotate == 270.0 { rh / rw } else { rw / rh };
        if src_w / src_h > r { cw = (src_h * r).round(); ch = src_h; } else { cw = src_w; ch = (src_w / r).round(); }
    }
    let out_h: f64 = match sget(opts, "resolution") { "2160" => 2160.0, "1440" => 1440.0, "1080" => 1080.0, "720" => 720.0, "480" => 480.0, _ => 0.0 };
    let mut ow = cw;
    let mut oh = ch;
    let allow_upscale = bget(opts, "allowUpscale");
    if out_h > 0.0 && (ch > out_h || (allow_upscale && ch < out_h)) { oh = out_h; ow = (cw * out_h / ch).round(); }
    ow = even(ow) as f64; oh = even(oh) as f64;
    if rotate == 90.0 || rotate == 270.0 { std::mem::swap(&mut ow, &mut oh); }
    ow = ow.max(2.0); oh = oh.max(2.0);

    let mut args: Vec<String> = vec!["-i".into(), input.clone()];
    let mut next_input: i32 = 1;
    let mut bgm_idx: i32 = -1;
    let mut pip_rt: Vec<PipRt> = Vec::new();
    let mut pip_list: Vec<Value> = if opts.get("pips").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
        arr(opts, "pips").to_vec()
    } else if opts.get("pip").map(|p| !sget(p, "path").is_empty()).unwrap_or(false) {
        vec![opts.get("pip").cloned().unwrap_or(Value::Null)]
    } else { Vec::new() };
    pip_list.retain(|x| x.is_object() && !sget(x, "path").is_empty());
    if pip_list.len() > 4 { pip_list.truncate(4); }
    for pp in &pip_list {
        let pi = ffmpeg::probe(sget(pp, "path")).await;
        if !(probe_ok(&pi) && info_has_video(&pi)) { continue; }
        let idx = next_input; next_input += 1;
        args.extend(["-stream_loop".into(), "-1".into(), "-i".into(), sget(pp, "path").to_string()]);
        let sc_raw = fget(pp, "scale");
        let sc = clampf(if sc_raw == 0.0 { 0.32 } else { sc_raw }, 0.08, 1.0);
        let w = even(ow * sc) as f64;
        let pw = { let v = info_f64(&pi, "displayWidth"); if v > 0.0 { v } else { info_f64(&pi, "width").max(16.0) } };
        let ph = { let v = info_f64(&pi, "displayHeight"); if v > 0.0 { v } else { info_f64(&pi, "height").max(9.0) } };
        let h = even(w * ph / pw) as f64;
        let x_raw = fget(pp, "x"); let y_raw = fget(pp, "y");
        pip_rt.push(PipRt { idx, w: w as i64, h: h as i64,
            x: clampf(if x_raw == 0.0 { 0.62 } else { x_raw }, 0.0, 1.0),
            y: clampf(if y_raw == 0.0 { 0.06 } else { y_raw }, 0.0, 1.0),
            start_ms: fget(pp, "startMs"), end_ms: fget(pp, "endMs") });
    }
    let mut bgm_dur = 0.0f64;
    if let Some(bgm) = opts.get("bgm") {
        let bp = sget(bgm, "path");
        if !bp.is_empty() {
            let bi = ffmpeg::probe(bp).await;
            if probe_ok(&bi) && info_has_audio(&bi) {
                bgm_idx = next_input; next_input += 1;
                args.extend(["-stream_loop".into(), "-1".into(), "-i".into(), bp.to_string()]);
                bgm_dur = info_f64(&bi, "duration");
            }
        }
    }
    let _ = bgm_dur;

    /* ---- finishEditor ---- */
    let n = segs.len();
    let mut parts: Vec<String> = Vec::new();
    let mut v_labels: Vec<String> = Vec::new();
    let mut a_labels: Vec<String> = Vec::new();
    let has_video = info_has_video(&info);
    if has_video {
        let mut pre = "[0:v]".to_string();
        if ratio_of(ratio_key).is_some() {
            let x0 = even((src_w - even(cw) as f64) / 2.0);
            let y0 = even((src_h - even(ch) as f64) / 2.0);
            parts.push(format!("[0:v]crop={}:{}:{}:{}[vcrop]", even(cw), even(ch), x0, y0));
            pre = "[vcrop]".into();
        }
        if n > 1 {
            let mut outs = String::new();
            for i in 0..n { outs.push_str(&format!("[vsplit{}]", i)); }
            parts.push(format!("{}split={}{}", pre, n, outs));
        } else {
            parts.push(format!("{}null[vsplit0]", pre));
        }
        for (i, sg) in segs.iter().enumerate() {
            let mut vf = format!("[vsplit{}]trim=start={:.3}:end={:.3},setpts=PTS-STARTPTS", i, sg.s, sg.e);
            if (speed - 1.0).abs() > 1e-9 { vf.push_str(&format!(",setpts=PTS/{}", speed)); }
            if i > 0 && sg.gap_before_ms > 0.0 {
                vf.push_str(&format!(",tpad=start_mode=add:start_duration={:.3}:color=black", sg.gap_before_ms / 1000.0));
            }
            parts.push(format!("{}[vseg{}]", vf, i));
            v_labels.push(format!("[vseg{}]", i));
        }
        let mut chain: Vec<String> = Vec::new();
        if rotate == 90.0 { chain.push("transpose=1".into()); }
        else if rotate == 180.0 { chain.push("hflip,vflip".into()); }
        else if rotate == 270.0 { chain.push("transpose=2".into()); }
        if bget(opts, "mirror") { chain.push("hflip".into()); }
        chain.push(format!("scale={}:{}:force_original_aspect_ratio=decrease,pad={}:{}:(ow-iw)/2:(oh-ih)/2:black,setsar=1", ow as i64, oh as i64, ow as i64, oh as i64));
        chain.push("format=yuv420p".into());
        let preset = filter_preset(sget(opts, "filterKey"), fget(opts, "filterStrength"));
        if !preset.is_empty() { chain.push(preset); }
        let adj = adjust_filter(opts.get("adjust").unwrap_or(&Value::Null));
        if !adj.is_empty() { chain.push(adj); }
        // 文本 / 贴纸
        let mut rot_texts: Vec<(usize, f64, f64, String)> = Vec::new();
        let texts: Vec<(usize, &Value)> = arr(opts, "texts").iter().enumerate().filter(|(_, t)| !sget(t, "text").trim().is_empty()).collect();
        if !texts.is_empty() && !has_drawtext().await {
            // 跳过文本层
        } else if !texts.is_empty() {
            let ff = font_file();
            let job_tag = ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()));
            for (ti, t) in texts.iter() {
                let tf = ctx.tmp_dir.join(format!("text_{}_{}.txt", job_tag, ti));
                let _ = fs::create_dir_all(ctx.tmp_dir);
                let _ = fs::write(&tf, sget(t, "text"));
                let tf_s = tf.to_string_lossy().to_string();
                let sz = (ow * clampf(if fget(t, "size") == 0.0 { 0.06 } else { fget(t, "size") }, 0.015, 0.25)).round().max(8.0);
                let raw_color = if sget(t, "color").is_empty() { "#FFFFFF" } else { sget(t, "color") };
                let color: String = raw_color.replace('#', "").chars().take(6).collect();
                let x_raw = fget(t, "x"); let y_raw = fget(t, "y");
                let nx = clampf(if x_raw == 0.0 { 0.5 } else { x_raw }, 0.0, 1.0);
                let ny = clampf(if y_raw == 0.0 { 0.5 } else { y_raw }, 0.0, 1.0);
                let mut en = String::new();
                let t0 = fget(t, "startMs") / 1000.0;
                let t1 = fget(t, "endMs") / 1000.0;
                if t1 > 0.0 && (t0 > 0.01 || t1 < out_dur - 0.05) {
                    en = format!(":enable='between(t,{:.3},{:.3})'", t0.max(0.0), t1.min(out_dur));
                }
                let border = (sz / 16.0).round().max(1.0);
                let outline_off = t.get("outline").and_then(|v| v.as_bool()) == Some(false);
                let border_part = if outline_off { ":borderw=0".to_string() } else { format!(":borderw={}:bordercolor=black@0.75", border as i64) };
                let bg_on = bget(t, "bgOn");
                let bg_part = if bg_on { format!(":box=1:boxcolor=black@0.42:boxborderw={}", (sz * 0.18).round().max(4.0) as i64) } else { String::new() };
                let base = format!("drawtext=fontfile='{}':textfile='{}':fontsize={}:fontcolor=0x{}{}{}",
                    fg_path(&ff), fg_path(&tf_s), sz as i64, color, border_part, bg_part);
                if fget(t, "rot").abs() > 0.5 {
                    let ang = fget(t, "rot") * std::f64::consts::PI / 180.0;
                    let cv = format!("color=c=black@0.0:s={}x{},format=rgba,{}:x=(w-text_w)/2:y=(h-text_h)/2,rotate={:.5}:ow=iw:oh=ih:c=none[rtxt{}]",
                        ow as i64, oh as i64, base, ang, ti);
                    parts.push(cv);
                    rot_texts.push((*ti, nx, ny, en));
                } else {
                    chain.push(format!("{}:x=(w*{:.4})-(text_w/2):y=(h*{:.4})-(text_h/2){}", base, nx, ny, en));
                }
            }
        }
        parts.push(format!("{}concat=n={}:v=1:a=0[vcat]", v_labels.join(""), n));
        let mut cur_v = "vcat".to_string();
        if !chain.is_empty() {
            parts.push(format!("[vcat]{}[vbase]", chain.join(",")));
            cur_v = "vbase".into();
        }
        for (k, pp) in pip_rt.iter().enumerate() {
            let ox = ((ow - pp.w as f64) * pp.x).round() as i64;
            let oy = ((oh - pp.h as f64) * pp.y).round() as i64;
            let p0 = (pp.start_ms / 1000.0).max(0.0);
            let p1 = pp.end_ms / 1000.0;
            let mut p_en = String::new();
            if p0 > 0.01 || (p1 > 0.01 && p1 < out_dur - 0.05) {
                let end = if p1 > 0.0 { p1.min(out_dur) } else { out_dur };
                p_en = format!(":enable='between(t,{:.3},{:.3})'", p0, end);
            }
            parts.push(format!("[{}:v]scale={}:{},setsar=1[pipv{}]", pp.idx, pp.w, pp.h, k));
            parts.push(format!("[{}][pipv{}]overlay={}:{}:eof_action=pass{}[vpip{}]", cur_v, k, ox, oy, p_en, k));
            cur_v = format!("vpip{}", k);
        }
        for (k, rt) in rot_texts.iter().enumerate() {
            let ox = (rt.1 * ow).round() as i64;
            let oy = (rt.2 * oh).round() as i64;
            parts.push(format!("[{}][rtxt{}]overlay={}-overlay_w/2:{}-overlay_h/2:shortest=0{}[vrt{}]", cur_v, rt.0, ox, oy, rt.3, k));
            cur_v = format!("vrt{}", k);
        }
        if cur_v != "vout" { parts.push(format!("[{}]null[vout]", cur_v)); }
    }

    // 音频
    let want_audio = info_has_audio(&info) && !bget(opts, "muted");
    let has_bgm = bgm_idx >= 0;
    if want_audio {
        if n > 1 {
            let mut outs = String::new();
            for i in 0..n { outs.push_str(&format!("[asplit{}]", i)); }
            parts.push(format!("[0:a]asplit={}{}", n, outs));
        } else {
            parts.push("[0:a]anull[asplit0]".into());
        }
        for (i, sg) in segs.iter().enumerate() {
            let mut af = format!("[asplit{}]atrim=start={:.3}:end={:.3},asetpts=PTS-STARTPTS", i, sg.s, sg.e);
            if (speed - 1.0).abs() > 1e-9 { af.push_str(&format!(",{}", atempo_chain(speed))); }
            if i > 0 && sg.gap_before_ms > 0.0 {
                let d = sg.gap_before_ms.round() as i64; af.push_str(&format!(",adelay={0}|{0}|{0}|{0}|{0}|{0}|{0}|{0}", d));
            }
            parts.push(format!("{}[aseg{}]", af, i));
            a_labels.push(format!("[aseg{}]", i));
        }
        parts.push(format!("{}concat=n={}:v=0:a=1[acat]", a_labels.join(""), n));
        let vol = clampf(if !has_f(opts, "volume") { 1.0 } else { fget(opts, "volume") }, 0.0, 4.0);
        let vol_str = if (vol - 1.0).abs() > 0.01 { format!("volume={:.3}", vol) } else { "anull".into() };
        if has_bgm {
            let bgm = opts.get("bgm").cloned().unwrap_or_else(|| json!({}));
            let bvol = if has_f(&bgm, "volume") { fget(&bgm, "volume") } else { 0.25 };
            parts.push(bgm_chain(bgm_idx, bvol, out_dur, fget(&bgm, "fadeIn"), fget(&bgm, "fadeOut"), "abgm"));
            let duck = bgm.get("duck").and_then(|v| v.as_bool()) != Some(false);
            if duck {
                parts.push(format!("[acat]{},aformat=sample_rates=44100:channel_layouts=stereo,asplit=2[amain][asc]", vol_str));
                parts.push("[abgm][asc]sidechaincompress=threshold=0.05:ratio=8:attack=15:release=280[abgmduck]".into());
                parts.push("[amain][abgmduck]amix=inputs=2:duration=first:dropout_transition=0[aout]".into());
            } else {
                parts.push(format!("[acat]{}[amain]", vol_str));
                parts.push("[amain][abgm]amix=inputs=2:duration=first:dropout_transition=0[aout]".into());
            }
        } else {
            parts.push(format!("[acat]{}[aout]", vol_str));
        }
    } else if has_bgm {
        let bgm = opts.get("bgm").cloned().unwrap_or_else(|| json!({}));
        let bvol = if has_f(&bgm, "volume") { fget(&bgm, "volume") } else { 0.25 };
        parts.push(bgm_chain(bgm_idx, bvol, out_dur, fget(&bgm, "fadeIn"), fget(&bgm, "fadeOut"), "aout"));
    }

    let mut args2 = args.clone();
    args2.extend(["-filter_complex".into(), parts.join(";")]);
    if has_video { args2.extend(["-map".into(), "[vout]".into()]); }
    if want_audio || has_bgm { args2.extend(["-map".into(), "[aout]".into()]); } else { args2.push("-an".into()); }
    if has_video {
        args2.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-pix_fmt".into(), "yuv420p".into()]);
        let bq = if sget(opts, "bitrate").is_empty() { "mid" } else { sget(opts, "bitrate") };
        let crf = match bq { "low" => "26", "high" => "18", _ => "21" };
        args2.extend(["-crf".into(), crf.into()]);
        let fps = fget(opts, "fps");
        if fps > 0.0 { args2.extend(["-r".into(), format!("{}", fps)]); }
    }
    if want_audio || has_bgm { args2.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "192k".into()]); }
    args2.extend(["-t".into(), format!("{:.3}", out_dur), "-movflags".into(), "+faststart".into()]);
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪辑", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    args2.push(out.clone());
    let r = ctx.run(args2, out_dur, Some(&out)).await;
    // 清理临时文本
    let job_tag = ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()));
    for ti in 0..arr(opts, "texts").len() {
        let _ = fs::remove_file(ctx.tmp_dir.join(format!("text_{}_{}.txt", job_tag, ti)));
    }
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 调度入口 ---------------- */
pub async fn run_tool(app: &AppHandle, jobs: &Jobs, out_dir: &Path, tmp_dir: &Path, payload: &Value) -> Value {
    run_tool_opt(Some(app), jobs, out_dir, tmp_dir, payload).await
}

pub async fn run_tool_opt(app: Option<&AppHandle>, jobs: &Jobs, out_dir: &Path, tmp_dir: &Path, payload: &Value) -> Value {
    let tool = sget(payload, "tool").to_string();
    let job_id = payload.get("jobId").and_then(|v| v.as_str()).map(|s| s.to_string());
    let params = payload.get("params").cloned().unwrap_or_else(|| json!({}));
    let ctx = Ctx { app, jobs, out_dir, tmp_dir, job_id };
    match tool.as_str() {
        "clip" => do_clip(&ctx, &params).await,
        "compress" => do_compress(&ctx, &params).await,
        "compressResume" => do_compress_resumable(&ctx, &params).await,
        "audioEnhance" => do_audio_enhance(&ctx, &params).await,
        "subtitle" => do_burn_subtitle(&ctx, &params).await,
        "estimate" => {
            let input = sget(&params, "input").to_string();
            let info = ffmpeg::probe(&input).await;
            if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
            let level = if sget(&params, "level").is_empty() { "balanced" } else { sget(&params, "level") };
            let target_mb = if has_f(&params, "targetMb") { fget(&params, "targetMb") } else { 30.0 };
            json!({ "ok": true, "estimate": estimate_compress(&info, level, target_mb), "info": info })
        }
        "convert" => do_convert(&ctx, &params).await,
        "crop" => do_crop(&ctx, &params).await,
        "cover" => do_cover(&ctx, &params).await,
        "concat" => do_concat(&ctx, &params).await,
        "watermark" => do_watermark(&ctx, &params).await,
        "editor" => do_editor(&ctx, &params).await,
        "extractAudio" => {
            let mut p = params.clone();
            p["format"] = json!("m4a");
            do_convert(&ctx, &p).await
        }
        _ => json!({ "ok": false, "error": format!("未知工具: {}", tool) }),
    }
}



#[cfg(test)]
mod tests {
    use super::*;
    use std::process::Command as StdCommand;

    fn check(r: &Value, name: &str) {
        let ok = r.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
        if !ok {
            panic!("[{}] failed: {}", name, r);
        }
        let p = sget(r, "path");
        assert!(!p.is_empty(), "[{}] missing path", name);
        let size = fs::metadata(p).map(|m| m.len()).unwrap_or(0);
        assert!(size > 0, "[{}] output empty: {}", name, p);
        println!("[{}] OK {} ({} bytes)", name, p, size);
    }

    #[tokio::test]
    async fn smoke_all_media_tools() {
        let root = std::env::temp_dir().join("yk-tauri-smoke");
        let _ = fs::remove_dir_all(&root);
        let out_dir = root.join("out");
        let tmp_dir = root.join("tmp");
        fs::create_dir_all(&out_dir).unwrap();
        fs::create_dir_all(&tmp_dir).unwrap();
        let sample = root.join("sample.mp4");
        let bin = ffmpeg::resolve_bin("ffmpeg");
        let st = StdCommand::new(&bin).args([
            "-y", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=4",
            "-f", "lavfi", "-i", "sine=frequency=440:duration=4",
            "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-shortest", sample.to_str().unwrap(),
        ]).status().expect("run ffmpeg");
        assert!(st.success());
        let sample_s = sample.to_string_lossy().to_string();
        let jobs = Jobs::default();
        let run = |payload: Value| {
            let out_dir = out_dir.clone();
            let tmp_dir = tmp_dir.clone();
            let jobs = &jobs;
            async move { run_tool_opt(None, jobs, &out_dir, &tmp_dir, &payload).await }
        };

        // clip
        let r = run(json!({"tool":"clip","params":{"input":sample_s,"start":1,"end":2.5,"name":"测试剪切"}})).await;
        check(&r, "clip");

        // estimate
        let r = run(json!({"tool":"estimate","params":{"input":sample_s,"level":"target","targetMb":10}})).await;
        assert!(r["ok"].as_bool().unwrap_or(false), "{}", r);
        assert!(r["estimate"]["bytes"].as_f64().unwrap_or(0.0) > 0.0);

        // compress (small)
        let r = run(json!({"tool":"compress","params":{"input":sample_s,"level":"small","keepAudio":true,"hevc":false,"name":"测试压缩"}})).await;
        check(&r, "compress");
        println!("compress encoder: {}", r["encoder"]);

        // compressResume
        let r = run(json!({"tool":"compressResume","params":{"input":sample_s,"level":"small","keepAudio":true,"name":"测试续跑"}})).await;
        check(&r, "compressResume");

        // audioEnhance loudnorm
        let r = run(json!({"tool":"audioEnhance","params":{"input":sample_s,"mode":"loudnorm","targetDb":-16,"name":"测试响度"}})).await;
        check(&r, "audioEnhance-loudnorm");
        // audioEnhance denoise
        let r = run(json!({"tool":"audioEnhance","params":{"input":sample_s,"mode":"denoise","strength":1,"name":"测试降噪"}})).await;
        check(&r, "audioEnhance-denoise");

        // subtitle burn with cues
        let r = run(json!({"tool":"subtitle","params":{"input":sample_s,"cues":[{"t0Ms":0,"t1Ms":1800,"text":"你好世界"},{"t0Ms":2000,"t1Ms":3500,"text":"映刻 Tauri"}],"fontSize":24,"posRatio":0.9,"name":"测试字幕"}})).await;
        check(&r, "subtitle");

        // convert m4a / flv
        let r = run(json!({"tool":"convert","params":{"input":sample_s,"format":"m4a","name":"测试音频"}})).await;
        check(&r, "convert-m4a");
        let r = run(json!({"tool":"convert","params":{"input":sample_s,"format":"flv","name":"测试转封装"}})).await;
        check(&r, "convert-flv");

        // crop
        let r = run(json!({"tool":"crop","params":{"input":sample_s,"rotate":0,"w":320,"h":180,"x":20,"y":20,"name":"测试裁剪"}})).await;
        check(&r, "crop");

        // cover
        let r = run(json!({"tool":"cover","params":{"input":sample_s,"time":1,"format":"jpg","quality":90,"name":"测试封面"}})).await;
        check(&r, "cover");

        // concat (reencode 720)
        let r = run(json!({"tool":"concat","params":{"name":"测试拼接","spec":"720","clips":[{"path":sample_s,"start":0,"end":2},{"path":sample_s,"start":1,"end":3,"mute":true}]}})).await;
        check(&r, "concat-720");
        // concat copy
        let r = run(json!({"tool":"concat","params":{"name":"测试拼接直拷","spec":"source","clips":[{"path":sample_s},{"path":sample_s}]}})).await;
        check(&r, "concat-copy");

        // watermark mosaic + erase
        let r = run(json!({"tool":"watermark","params":{"input":sample_s,"name":"测试水印马赛克","boxes":[{"x":20,"y":20,"w":120,"h":60,"mode":"mosaic","strength":8,"t0":0,"t1":0}]}})).await;
        check(&r, "watermark-mosaic");
        let r = run(json!({"tool":"watermark","params":{"input":sample_s,"name":"测试水印抹除","boxes":[{"x":30,"y":30,"w":100,"h":50,"mode":"erase","strength":8,"t0":0,"t1":0}]}})).await;
        check(&r, "watermark-erase");

        // editor: trim + speed + gap + filter + text + pip + bgm
        let r = run(json!({"tool":"editor","params":{
            "input":sample_s,"name":"测试剪辑","segments":[{"s":0,"e":2,"gapBeforeMs":0},{"s":2.5,"e":4,"gapBeforeMs":300}],
            "speed":1.25,"resolution":"480","fps":30,"bitrate":"mid","cropRatio":"16:9","rotate":0,"mirror":false,
            "filterKey":"warm","filterStrength":80,"adjust":{"brightness":0.05,"contrast":10,"saturation":5},
            "texts":[{"text":"测试字幕 Text","x":0.5,"y":0.8,"size":0.08,"color":"#FFFFFF","outline":true,"bgOn":true,"startMs":0,"endMs":0}],
            "pips":[{"path":sample_s,"scale":0.3,"x":0.7,"y":0.08,"startMs":500,"endMs":2500}],
            "bgm":{"path":sample_s,"volume":0.25,"fadeIn":0.3,"fadeOut":0.3,"duck":true},
            "muted":false,"volume":1,"origDirect":false,"allowUpscale":false
        }})).await;
        check(&r, "editor-full");

        // editor direct copy
        let r = run(json!({"tool":"editor","params":{
            "input":sample_s,"name":"测试剪辑直出","segments":[{"s":0,"e":4}],"speed":1,"resolution":"source",
            "filterKey":"original","origDirect":true,"muted":false,"volume":1
        }})).await;
        check(&r, "editor-direct");

        // probe
        let info = ffmpeg::probe(&sample_s).await;
        assert!(info["ok"].as_bool().unwrap_or(false));
        println!("ALL MEDIA SMOKE TESTS PASSED");
    }
}
