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


mod compress;
mod audio;
mod subtitle;
mod transform;
mod editor;
pub use compress::{resume_list, drop_resume};
use compress::{do_clip, estimate_compress, do_compress, do_compress_resumable};
use audio::do_audio_enhance;
use subtitle::do_burn_subtitle;
use transform::{do_convert, do_crop, do_cover, do_concat, do_watermark};
use editor::do_editor;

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
mod editor_e2e_tests;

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

