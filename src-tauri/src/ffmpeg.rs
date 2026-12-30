use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Mutex;

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter};
use tokio::io::{AsyncBufReadExt, AsyncReadExt, BufReader};
use tokio::process::Command;

#[derive(Default)]
pub struct Jobs {
    inner: Mutex<JobsInner>,
}
#[derive(Default)]
struct JobsInner {
    pids: HashMap<String, u32>,
    cancelled: HashSet<String>,
}

impl Jobs {
    pub fn register(&self, id: &str, pid: u32) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.pids.insert(id.to_string(), pid);
    }
    pub fn unregister(&self, id: &str) {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.pids.remove(id);
    }
    pub fn cancel(&self, id: &str) -> bool {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.cancelled.insert(id.to_string());
        if let Some(pid) = g.pids.get(id).copied() {
            kill_pid(pid);
            return true;
        }
        false
    }
    fn take_cancelled(&self, id: &str) -> bool {
        let mut g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        g.cancelled.remove(id)
    }
}

fn kill_pid(pid: u32) {
    #[cfg(unix)]
    {
        unsafe { libc::kill(pid as i32, libc::SIGKILL); }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("taskkill")
            .args(["/PID", &pid.to_string(), "/T", "/F"])
            .creation_flags(0x08000000)
            .output();
    }
}

pub fn resolve_bin(name: &str) -> PathBuf {
    let file = if cfg!(windows) { format!("{}.exe", name) } else { name.to_string() };
    let env_key = if name == "ffmpeg" { "FFMPEG_PATH" } else { "FFPROBE_PATH" };
    if let Ok(v) = std::env::var(env_key) {
        let p = PathBuf::from(v);
        if p.exists() { return p; }
    }
    let mut cands: Vec<PathBuf> = Vec::new();
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            cands.push(dir.join("bin").join(&file));
            cands.push(dir.join("resources").join("bin").join(&file));
            if let Some(contents) = dir.parent() {
                cands.push(contents.join("Resources").join("bin").join(&file));
            }
        }
    }
    cands.push(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("..").join("bin").join(&file));
    if !cfg!(windows) {
        cands.push(PathBuf::from("/opt/homebrew/bin").join(&file));
        cands.push(PathBuf::from("/usr/local/bin").join(&file));
    }
    for c in &cands {
        if c.exists() { return c.clone(); }
    }
    cands.into_iter().next().unwrap_or_else(|| PathBuf::from(file))
}

#[cfg(test)]
pub fn clean_name(s: &str) -> String {
    let mut out = String::new();
    for ch in s.chars() {
        if matches!(ch, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\r' | '\n' | '\t') {
            out.push(' ');
        } else { out.push(ch); }
    }
    let joined = out.split_whitespace().collect::<Vec<_>>().join(" ");
    let cut: String = joined.chars().take(60).collect();
    if cut.is_empty() { "output".to_string() } else { cut }
}

fn to_f64(v: Option<&Value>) -> f64 {
    match v {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0),
        Some(Value::String(s)) => s.parse::<f64>().unwrap_or(0.0),
        _ => 0.0,
    }
}

fn str_of<'a>(v: &'a Value, key: &str) -> &'a str {
    v.get(key).and_then(|x| x.as_str()).unwrap_or("")
}

pub async fn probe(file: &str) -> Value {
    if !Path::new(file).exists() {
        return json!({ "ok": false, "error": "文件不存在" });
    }
    let bin = resolve_bin("ffprobe");
    let out = Command::new(&bin)
        .args(["-v", "error", "-print_format", "json", "-show_format", "-show_streams", file])
        .stdin(Stdio::null())
        .output()
        .await;
    let out = match out {
        Ok(o) => o,
        Err(e) => return json!({ "ok": false, "error": format!("ffprobe 启动失败: {}", e) }),
    };
    let text = String::from_utf8_lossy(&out.stdout).to_string();
    let err = String::from_utf8_lossy(&out.stderr).to_string();
    let j: Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(e) => {
            let msg: String = err.chars().rev().take(200).collect::<String>().chars().rev().collect();
            return json!({ "ok": false, "error": format!("ffprobe 解析失败 {}", if msg.is_empty() { e.to_string() } else { msg }) });
        }
    };
    let fmt = j.get("format").cloned().unwrap_or_else(|| json!({}));
    let streams = j.get("streams").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let v = streams.iter().find(|s| str_of(s, "codec_type") == "video").cloned();
    let a = streams.iter().find(|s| str_of(s, "codec_type") == "audio").cloned();

    let mut width = v.as_ref().map(|s| to_f64(s.get("width")) as i64).unwrap_or(0);
    let mut height = v.as_ref().map(|s| to_f64(s.get("height")) as i64).unwrap_or(0);
    let mut rotation = 0.0f64;
    if let Some(vv) = &v {
        if let Some(tags) = vv.get("tags") {
            if let Some(r) = tags.get("rotate") {
                rotation = to_f64(Some(r));
            }
        }
        if let Some(sd) = vv.get("side_data_list").and_then(|x| x.as_array()) {
            for item in sd {
                if let Some(r) = item.get("rotation") {
                    rotation = to_f64(Some(r));
                }
            }
        }
        if width == 0 || height == 0 {
            if let Some(st) = vv.get("width") { width = to_f64(Some(st)) as i64; }
            if let Some(st) = vv.get("height") { height = to_f64(Some(st)) as i64; }
        }
    }
    let mut fps = 0.0f64;
    if let Some(vv) = &v {
        if let Some(rfr) = vv.get("r_frame_rate").and_then(|x| x.as_str()) {
            let parts: Vec<&str> = rfr.split('/').collect();
            let n = parts.get(0).and_then(|x| x.parse::<f64>().ok()).unwrap_or(0.0);
            let d = parts.get(1).and_then(|x| x.parse::<f64>().ok()).unwrap_or(1.0);
            if d > 0.0 && n > 0.0 { fps = ((n / d) * 100.0).round() / 100.0; }
        }
    }
    let audio_bitrate = a.as_ref().map(|s| to_f64(s.get("bit_rate")) as i64).unwrap_or(0);
    let rot_abs = rotation.abs() as i64;
    let display_width = if rot_abs == 90 || rot_abs == 270 { height } else { width };
    let display_height = if rot_abs == 90 || rot_abs == 270 { width } else { height };

    let duration = {
        let fd = to_f64(fmt.get("duration"));
        if fd > 0.0 { fd } else { v.as_ref().map(|x| to_f64(x.get("duration"))).unwrap_or(0.0) }
    };

    json!({
        "ok": true,
        "duration": duration,
        "size": to_f64(fmt.get("size")) as i64,
        "bitrate": to_f64(fmt.get("bit_rate")) as i64,
        "width": width, "height": height,
        "rotation": rotation as i64,
        "displayWidth": display_width, "displayHeight": display_height,
        "fps": fps,
        "videoCodec": v.as_ref().map(|x| str_of(x, "codec_name")).unwrap_or(""),
        "audioCodec": a.as_ref().map(|x| str_of(x, "codec_name")).unwrap_or(""),
        "pixFmt": v.as_ref().map(|x| str_of(x, "pix_fmt")).unwrap_or(""),
        "colorTransfer": v.as_ref().map(|x| str_of(x, "color_transfer")).unwrap_or(""),
        "colorPrimaries": v.as_ref().map(|x| str_of(x, "color_primaries")).unwrap_or(""),
        "colorSpace": v.as_ref().map(|x| str_of(x, "color_space")).unwrap_or(""),
        "colorRange": v.as_ref().map(|x| str_of(x, "color_range")).unwrap_or(""),
        "hasVideo": v.is_some(), "hasAudio": a.is_some(),
        "sampleRate": a.as_ref().map(|x| to_f64(x.get("sample_rate")) as i64).unwrap_or(0),
        "channels": a.as_ref().map(|x| to_f64(x.get("channels")) as i64).unwrap_or(0),
        "audioBitrate": audio_bitrate,
        "videoBitrate": v.as_ref().map(|x| to_f64(x.get("bit_rate")) as i64).unwrap_or(0)
    })
}

pub struct RunOpts<'a> {
    pub job_id: Option<&'a str>,
    pub duration: f64,
    pub app: Option<&'a AppHandle>,
    pub jobs: Option<&'a Jobs>,
    pub out_file: Option<PathBuf>,
    /// 进度映射：实际进度百分比 pct 映射为 base + pct/100 * span（默认 0..100）
    pub progress_base: f64,
    pub progress_span: f64,
}

impl<'a> Default for RunOpts<'a> {
    fn default() -> Self {
        RunOpts { job_id: None, duration: 0.0, app: None, jobs: None, out_file: None, progress_base: 0.0, progress_span: 100.0 }
    }
}

pub struct RunResult {
    pub ok: bool,
    pub error: String,
    pub cancelled: bool,
}

fn remove_partial(file: Option<&Path>) {
    if let Some(p) = file {
        if p.exists() { let _ = fs::remove_file(p); }
    }
}

fn tail_chars(s: &str, n: usize) -> String {
    let v: Vec<char> = s.chars().collect();
    if v.len() <= n { s.to_string() } else { v[v.len() - n..].iter().collect() }
}

pub async fn run_ff(args: Vec<String>, opts: RunOpts<'_>) -> RunResult {
    let bin = resolve_bin("ffmpeg");
    let mut full: Vec<String> = vec!["-hide_banner".into(), "-y".into(), "-nostats".into(), "-progress".into(), "pipe:1".into(), "-loglevel".into(), "error".into()];
    full.extend(args);
    let mut cmd = Command::new(&bin);
    cmd.args(&full).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(windows)]
    { cmd.creation_flags(0x08000000); }
    let mut child = match cmd.spawn() {
        Ok(c) => c,
        Err(e) => return RunResult { ok: false, error: format!("ffmpeg 启动失败: {}", e), cancelled: false },
    };
    if let Some(id) = opts.job_id {
        if let (Some(jobs), Some(pid)) = (opts.jobs, child.id()) {
            jobs.register(id, pid);
        }
    }
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let err_task = tokio::spawn(async move {
        let mut buf = Vec::new();
        if let Some(mut se) = stderr {
            let _ = se.read_to_end(&mut buf).await;
        }
        String::from_utf8_lossy(&buf).to_string()
    });

    if let Some(so) = stdout {
        let mut lines = BufReader::new(so).lines();
        while let Ok(Some(line)) = lines.next_line().await {
            let s = line.trim();
            if let Some(rest) = s.strip_prefix("out_time_ms=") {
                if let Ok(us) = rest.parse::<i64>() {
                    if opts.duration > 0.0 {
                        let sec = us as f64 / 1_000_000.0;
                        let raw = ((sec / opts.duration) * 100.0).round().clamp(0.0, 99.0);
                        let mapped = (opts.progress_base + opts.progress_span * raw / 100.0).round().clamp(0.0, 99.0) as i64;
                        if let (Some(app), Some(job_id)) = (opts.app, opts.job_id) {
                            let _ = app.emit("job:progress", json!({ "jobId": job_id, "pct": mapped }));
                        }
                    }
                }
            }
        }
    }
    let status = child.wait().await;
    let stderr_text = err_task.await.unwrap_or_default();
    if let Some(id) = opts.job_id {
        if let Some(jobs) = opts.jobs { jobs.unregister(id); }
        let cancelled = opts.jobs.map(|j| j.take_cancelled(id)).unwrap_or(false);
        if cancelled {
            remove_partial(opts.out_file.as_deref());
            return RunResult { ok: false, error: "已取消".into(), cancelled: true };
        }
    }
    match status {
        Ok(st) if st.success() => {
            if let Some(app) = opts.app {
                if let Some(job_id) = opts.job_id {
                    let pct = (opts.progress_base + opts.progress_span).round().clamp(0.0, 100.0) as i64;
                    let _ = app.emit("job:progress", json!({ "jobId": job_id, "pct": pct }));
                }
            }
            RunResult { ok: true, error: String::new(), cancelled: false }
        }
        Ok(st) => {
            remove_partial(opts.out_file.as_deref());
            let msg = if stderr_text.trim().is_empty() { format!("ffmpeg 退出码 {:?}", st.code()) } else { stderr_text.trim().to_string() };
            RunResult { ok: false, error: tail_chars(&msg, 600), cancelled: false }
        }
        Err(e) => {
            remove_partial(opts.out_file.as_deref());
            RunResult { ok: false, error: e.to_string(), cancelled: false }
        }
    }
}

pub fn hdr_kind_of_transfer(t: &str) -> &'static str {
    match t.to_lowercase().as_str() {
        "arib-std-b67" => "hlg",
        "smpte2084" => "pq",
        _ => "",
    }
}

pub fn build_hdr_filters(kind: &str) -> String {
    let e = "(val/65535)";
    let lin = if kind == "pq" {
        let m1 = 0.1593017578125f64;
        let m2 = 78.84375f64;
        let c1 = 0.8359375f64;
        let c2 = 18.8515625f64;
        let c3 = 18.6875f64;
        let pw = format!("pow({}, {:.10})", e, 1.0 / m2);
        format!(
            "pow(max(10000*pow(max({}-{},0)/max({}-{}*{},0.00001),{:.10})/1000,0),0.535)",
            pw, c1, c2, c3, pw, 1.0 / m1
        )
    } else {
        let inv = format!("if(lte({},0.5),pow({},2)/3,(exp(({}-0.55991073)/0.17883277)+0.28466892)/12)", e, e, e);
        format!("pow(max({},0),0.64)", inv)
    };
    let lc = format!("min(max({},0),1)", lin);
    let ex = format!("65535*if(lte({},0.0031308),12.92*{},1.055*pow({},1/2.4)-0.055)", lc, lc, lc);
    let hk = [1.10985, -0.54695, -0.06285, -0.13975, 0.6574, -0.0177, -0.06525, -0.20605, 0.7712];
    let mix = format!(
        "colorchannelmixer=rr={}:rg={}:rb={}:gr={}:gg={}:gb={}:br={}:bg={}:bb={}",
        hk[0], hk[1], hk[2], hk[3], hk[4], hk[5], hk[6], hk[7], hk[8]
    );
    format!(
        "scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r='{}':g='{}':b='{}',{},colorchannelmixer=rr=2:gg=2:bb=2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709",
        ex, ex, ex, mix
    )
}

pub async fn preview_frame(file: &str, time_sec: f64, out_path: &str, transfer: &str) -> bool {
    let kind = hdr_kind_of_transfer(transfer);
    let mut parts: Vec<String> = Vec::new();
    if !kind.is_empty() { parts.push(build_hdr_filters(kind)); }
    parts.push("scale=960:-2".into());
    if out_path.to_lowercase().ends_with(".jpg") || out_path.to_lowercase().ends_with(".jpeg") {
        parts.push("format=yuvj420p".into());
    }
    let args = vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-vf".into(), parts.join(","),
        "-q:v".into(), "3".into(),
        out_path.to_string(),
    ];
    let r = run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await;
    r.ok
}

pub async fn frame(file: &str, time_sec: f64, out_path: &str) -> bool {
    let args = vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-vf".into(), "scale=640:-2".into(),
        "-q:v".into(), "4".into(),
        out_path.to_string(),
    ];
    run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await.ok
}

pub async fn frame_full(file: &str, time_sec: f64, out_path: &str) -> RunResult {
    let mut args = vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-an".into(),
    ];
    if out_path.to_lowercase().ends_with(".png") {
        args.push("-compression_level".into());
        args.push("3".into());
    } else {
        args.push("-q:v".into());
        args.push("2".into());
    }
    args.push(out_path.to_string());
    run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await
}

/* ---------------- 字幕解析 / 生成 ---------------- */
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Cue {
    #[serde(rename = "t0Ms")]
    pub t0_ms: i64,
    #[serde(rename = "t1Ms")]
    pub t1_ms: i64,
    pub text: String,
}

fn parse_sub_time(s: &str) -> i64 {
    let re = Regex::new(r"(\d+):(\d{1,2}):(\d{1,2})[.,](\d{1,3})").unwrap();
    let caps = match re.captures(s) { Some(c) => c, None => return -1 };
    let h: i64 = caps[1].parse().unwrap_or(0);
    let m: i64 = caps[2].parse().unwrap_or(0);
    let sec: i64 = caps[3].parse().unwrap_or(0);
    let frac = &caps[4];
    let mut ms: i64 = frac.parse().unwrap_or(0);
    match frac.len() {
        2 => ms *= 10,
        1 => ms *= 100,
        _ => {}
    }
    ((h * 3600 + m * 60 + sec) * 1000) + ms
}

fn clean_sub_text(t: &str) -> String {
    let re_brace = Regex::new(r"\{[^}]*\}").unwrap();
    let re_tag = Regex::new(r"<[^>]+>").unwrap();
    let s = re_brace.replace_all(t, "");
    let s = re_tag.replace_all(&s, "");
    let s = s.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " ");
    s.trim().to_string()
}

pub fn parse_subtitle_file(file: &str) -> Vec<Cue> {
    let mut raw = match fs::read_to_string(file) { Ok(s) => s, Err(_) => return Vec::new() };
    if raw.starts_with('\u{feff}') { raw = raw.trim_start_matches('\u{feff}').to_string(); }
    raw = raw.replace("\r\n", "\n").replace('\r', "\n");
    let ext = Path::new(file).extension().and_then(|s| s.to_str()).unwrap_or("").to_lowercase();
    let mut cues: Vec<Cue> = Vec::new();
    if ext == "ass" || ext == "ssa" || raw.contains("[Events]") {
        let mut section = String::new();
        let mut fmt: Option<Vec<String>> = None;
        let re_sec = Regex::new(r"^\[(.+)\]$").unwrap();
        for line in raw.split('\n') {
            if let Some(c) = re_sec.captures(line.trim()) {
                section = c[1].to_lowercase();
                continue;
            }
            if section != "events" { continue; }
            if line.to_lowercase().starts_with("format") && line.contains(':') {
                let rest = &line[line.find(':').unwrap() + 1..];
                fmt = Some(rest.split(',').map(|x| x.trim().to_lowercase()).collect());
                continue;
            }
            if !line.to_lowercase().starts_with("dialogue") || !line.contains(':') { continue; }
            let rest = &line[line.find(':').unwrap() + 1..];
            let parts: Vec<&str> = rest.split(',').collect();
            let (mut si, mut ei, mut ti) = (1usize, 2usize, 9usize);
            if let Some(f) = &fmt {
                let a = f.iter().position(|x| x == "start");
                let b = f.iter().position(|x| x == "end");
                let c = f.iter().position(|x| x == "text");
                if let (Some(a), Some(b), Some(c)) = (a, b, c) { si = a; ei = b; ti = c; }
            }
            if parts.len() <= ti.max(ei).max(si) { continue; }
            let t0 = parse_sub_time(parts[si]);
            let t1 = parse_sub_time(parts[ei]);
            let text = clean_sub_text(&parts[ti..].join(","));
            if t0 >= 0 && t1 > t0 && !text.is_empty() {
                cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
            }
        }
        cues.sort_by_key(|c| c.t0_ms);
        return cues;
    }
    // SRT / VTT：按空行分块，找含 --> 的时间行
    let re_blank = Regex::new(r"\n{2,}").unwrap();
    for blk in re_blank.split(&raw) {
        let lines: Vec<&str> = blk.split('\n').map(|x| x.trim()).collect();
        let ti = lines.iter().position(|l| l.contains("-->"));
        let ti = match ti { Some(i) => i, None => continue };
        let tp: Vec<&str> = lines[ti].split("-->").collect();
        if tp.len() < 2 { continue; }
        let t0 = parse_sub_time(tp[0]);
        let t1 = parse_sub_time(tp[1]);
        let text = clean_sub_text(&lines[ti + 1..].join("\n"));
        if t0 >= 0 && t1 > t0 && !text.is_empty() {
            cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
        }
    }
    cues.sort_by_key(|c| c.t0_ms);
    cues
}

fn pad2(n: i64) -> String { format!("{:02}", n) }
fn pad3(n: i64) -> String { format!("{:03}", n) }

fn srt_time(ms: i64) -> String {
    let v = ms.max(0);
    let hr = v / 3_600_000;
    let min = (v / 60_000) % 60;
    let sec = (v / 1000) % 60;
    let frac = v % 1000;
    format!("{}:{}:{},{}", pad2(hr), pad2(min), pad2(sec), pad3(frac))
}

pub fn serialize_srt(cues: &[Cue]) -> String {
    let mut out = String::new();
    let mut idx = 1;
    for c in cues {
        if c.t0_ms < 0 || c.t1_ms <= c.t0_ms || c.text.trim().is_empty() { continue; }
        let text = c.text.replace('\r', "").trim().to_string();
        out.push_str(&format!("{}\n{} --> {}\n{}\n\n", idx, srt_time(c.t0_ms), srt_time(c.t1_ms), text));
        idx += 1;
    }
    out
}

fn ass_time(ms: i64) -> String {
    let v = ms.max(0);
    let cs = (v / 10) % 100;
    let sec = (v / 1000) % 60;
    let min = (v / 60_000) % 60;
    let hr = v / 3_600_000;
    format!("{}:{}:{}.{}", hr, pad2(min), pad2(sec), pad2(cs))
}

pub fn build_ass(cues: &[Cue], disp_w: i64, disp_h: i64, font_size: i64, pos_ratio: Option<f64>, pos: Option<i64>) -> String {
    let w = (if disp_w <= 0 { 1280 } else { disp_w }) & !1;
    let h = (if disp_h <= 0 { 720 } else { disp_h }) & !1;
    let fs = font_size.clamp(12, 48);
    let font_px = ((fs as f64 * h as f64 / 1080.0).round() as i64).max(8);
    let ratio = match pos_ratio {
        Some(r) if r > 0.03 && r < 0.99 => r,
        _ => match pos.unwrap_or(2).clamp(0, 2) {
            0 => 0.10,
            1 => 0.50,
            _ => 0.90,
        },
    };
    let font_name = if cfg!(windows) { "Microsoft YaHei" } else { "PingFang SC" };
    let outline = ((font_px as f64 * 0.10).round() as i64).max(1);
    let margin_lr = (w as f64 * 0.05).round() as i64;
    let cx = (w as f64 / 2.0).round() as i64;
    let cy = (h as f64 * ratio).round() as i64;
    let mut out = format!(
        "[Script Info]\nScriptType: v4.00+\nPlayResX: {}\nPlayResY: {}\nWrapStyle: 0\nScaledBorderAndShadow: yes\nYCbCr Matrix: TV.709\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,{},{},&H00FFFFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,{},0,5,{},{},0,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n",
        w, h, font_name, font_px, outline, margin_lr, margin_lr
    );
    let mut n = 0;
    for c in cues {
        if n >= 900 { break; }
        let text = c.text.trim();
        if text.is_empty() || c.t1_ms <= c.t0_ms { continue; }
        let body = text.replace('\r', "").replace('\n', "\\N");
        out.push_str(&format!("Dialogue: 0,{},{},Default,,0,0,0,,{{\\an5\\pos({},{})}}{}\n", ass_time(c.t0_ms), ass_time(c.t1_ms), cx, cy, body));
        n += 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_file(tag: &str, ext: &str) -> PathBuf {
        let n = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let d = std::env::temp_dir().join(format!("yk-ffmpeg-{}-{}-{}", tag, std::process::id(), n));
        fs::create_dir_all(&d).unwrap();
        d.join(format!("sub.{}", ext))
    }

    #[test]
    fn clean_name_strips_illegal_chars_and_limits_length() {
        assert_eq!(clean_name("a/b\\c:d*e?f\"g<h>i|j"), "a b c d e f g h i j");
        assert_eq!(clean_name("   "), "output");
        let long = "字".repeat(80);
        assert_eq!(clean_name(&long).chars().count(), 60);
    }

    #[test]
    fn hdr_kind_maps_standard_transfers() {
        assert_eq!(hdr_kind_of_transfer("arib-std-b67"), "hlg");
        assert_eq!(hdr_kind_of_transfer("SMPTE2084"), "pq");
        assert_eq!(hdr_kind_of_transfer("bt709"), "");
        assert!(build_hdr_filters("pq").contains("colorchannelmixer"));
        assert!(build_hdr_filters("hlg").contains("colorchannelmixer"));
    }

    #[test]
    fn parse_super_title_and_ass_cues() {
        let srt = temp_file("srt", "srt");
        fs::write(&srt, "\u{feff}1\r\n00:00:01,500 --> 00:00:03,250\r\n<b>第一句</b>\r\n\r\n2\r\n00:00:04.000 --> 00:00:05.000\r\n{\\an8}第二句\\N换行\r\n").unwrap();
        let cues = parse_subtitle_file(srt.to_str().unwrap());
        assert_eq!(cues.len(), 2);
        assert_eq!((cues[0].t0_ms, cues[0].t1_ms, cues[0].text.as_str()), (1500, 3250, "第一句"));
        assert_eq!((cues[1].t0_ms, cues[1].t1_ms), (4000, 5000));
        assert_eq!(cues[1].text, "第二句\n换行");
        let _ = fs::remove_dir_all(srt.parent().unwrap());

        let ass = temp_file("ass", "ass");
        fs::write(&ass, "[Script Info]\nTitle: t\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,你好,世界\nDialogue: 0,0:00:04.00,0:00:03.00,Default,,0,0,0,,倒序忽略\n").unwrap();
        let cues = parse_subtitle_file(ass.to_str().unwrap());
        assert_eq!(cues.len(), 1);
        assert_eq!((cues[0].t0_ms, cues[0].t1_ms, cues[0].text.as_str()), (1000, 2500, "你好,世界"));
        let _ = fs::remove_dir_all(ass.parent().unwrap());
    }

    #[test]
    fn serialize_srt_skips_invalid_and_formats_time() {
        let cues = vec![
            Cue { t0_ms: 500, t1_ms: 1250, text: "Hello".into() },
            Cue { t0_ms: 2000, t1_ms: 2000, text: "bad".into() },
            Cue { t0_ms: 3000, t1_ms: 4000, text: "   ".into() },
            Cue { t0_ms: 3_600_001, t1_ms: 3_600_999, text: "tail\nline".into() },
        ];
        let out = serialize_srt(&cues);
        assert!(out.contains("1\n00:00:00,500 --> 00:00:01,250\nHello\n\n"));
        assert!(out.contains("2\n01:00:00,001 --> 01:00:00,999\ntail\nline\n\n"));
        assert!(!out.contains("bad"));
    }

    #[test]
    fn build_ass_contains_expected_geometry_and_escaped_text() {
        let cues = vec![Cue { t0_ms: 1000, t1_ms: 2500, text: "第一行\nSecond".into() }];
        let ass = build_ass(&cues, 1920, 1080, 24, Some(0.9), None);
        assert!(ass.contains("PlayResX: 1920\nPlayResY: 1080"));
        assert!(ass.contains("\\an5\\pos(960,972)"));
        assert!(ass.contains("Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\an5\\pos(960,972)}第一行\\NSecond"));
        assert!(ass.contains("TV.709"));

        let fallback = build_ass(&[], 0, 0, 999, Some(2.0), Some(1));
        assert!(fallback.contains("PlayResX: 1280\nPlayResY: 720"));
        // 非法 posRatio 回退 pos=1（居中），字号被限制在 48
        let line = build_ass(&cues, 1280, 720, 48, None, Some(1)).lines().find(|l| l.starts_with("Dialogue:")).unwrap().to_string();
        assert!(line.contains("\\pos(640,360)"));

        let bad_pos = build_ass(&cues, 1280, 720, 24, Some(1.5), Some(0));
        assert!(bad_pos.contains("\\pos(640,72)"));
    }

    #[test]
    fn clean_sub_text_strips_ass_tags_and_preserves_missing_delimiter() {
        let c = Cue { t0_ms: 0, t1_ms: 1000, text: clean_sub_text("{\\b1}<i>Hi</i>\\Nworld\\h!") };
        assert_eq!(c.text, "Hi\nworld !");
    }
}
