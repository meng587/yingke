use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Stdio;
use std::sync::Mutex;

use serde_json::json;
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

/// ffmpeg 公共启动参数 + 业务参数（纯函数，便于离线校验参数顺序）。
fn build_cmd_args(args: Vec<String>) -> Vec<String> {
    let mut full: Vec<String> = vec![
        "-hide_banner".into(), "-y".into(), "-nostats".into(),
        "-progress".into(), "pipe:1".into(), "-loglevel".into(), "error".into(),
    ];
    full.extend(args);
    full
}

/// 把 ffmpeg 输出的 out_time_ms（微秒）换算为 0..99 的任务进度并映射到分段区间。
fn progress_pct(out_time_us: i64, duration: f64, progress_base: f64, progress_span: f64) -> Option<i64> {
    if duration <= 0.0 { return None; }
    let sec = out_time_us as f64 / 1_000_000.0;
    let raw = ((sec / duration) * 100.0).round().clamp(0.0, 99.0);
    Some((progress_base + progress_span * raw / 100.0).round().clamp(0.0, 99.0) as i64)
}

pub async fn run_ff(args: Vec<String>, opts: RunOpts<'_>) -> RunResult {
    let bin = resolve_bin("ffmpeg");
    let full = build_cmd_args(args);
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
                    if let Some(mapped) = progress_pct(us, opts.duration, opts.progress_base, opts.progress_span) {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn run_args_prepend_global_flags_and_keep_order() {
        let args = build_cmd_args(vec!["-i".into(), "input.mp4".into(), "out.mp4".into()]);
        assert_eq!(args, vec![
            "-hide_banner", "-y", "-nostats", "-progress", "pipe:1", "-loglevel", "error",
            "-i", "input.mp4", "out.mp4"
        ]);
    }

    #[test]
    fn progress_pct_maps_rounds_and_clamps() {
        assert_eq!(progress_pct(0, 10.0, 0.0, 100.0), Some(0));
        assert_eq!(progress_pct(5_000_000, 10.0, 0.0, 100.0), Some(50));
        assert_eq!(progress_pct(20_000_000, 10.0, 0.0, 100.0), Some(99));
        assert_eq!(progress_pct(5_000_000, 10.0, 20.0, 60.0), Some(50));
        assert_eq!(progress_pct(20_000_000, 10.0, 20.0, 60.0), Some(79));
        assert_eq!(progress_pct(5_000_000, 0.0, 0.0, 100.0), None);
    }
}
