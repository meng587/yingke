// 映刻 · Rust 下载队列（对应 Electron 版 src/main/downloader.js）
use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

use base64::Engine;
use futures_util::future::join_all;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager};
use tokio::io::AsyncWriteExt;

use crate::ffmpeg::{self, RunOpts};
use crate::hls;
use crate::http::{self, UA_ANDROID, UA_IOS, UA_PC};
use crate::store::now_ms;
use crate::AppState;

#[derive(Default)]
pub struct Downloads {
    pub active: std::sync::Mutex<HashSet<String>>,
    pub ctrls: std::sync::Mutex<HashMap<String, Arc<AtomicBool>>>,
    pub removed: std::sync::Mutex<HashSet<String>>,
}

fn is_hls(u: &str) -> bool { u.to_lowercase().contains(".m3u8") }

fn fmt_bytes(n: u64) -> String {
    if n == 0 { return "0B".into(); }
    if n < 1024 { return format!("{}B", n); }
    if n < 1048576 { return format!("{:.1}KB", n as f64 / 1024.0); }
    if n < 1073741824 { return format!("{:.1}MB", n as f64 / 1048576.0); }
    format!("{:.2}GB", n as f64 / 1073741824.0)
}

pub fn sanitize_name(s: &str) -> String {
    let mut out = String::new();
    for ch in s.chars() {
        if matches!(ch, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\r' | '\n' | '\t') { out.push(' '); }
        else { out.push(ch); }
    }
    let joined = out.split_whitespace().collect::<Vec<_>>().join(" ");
    let trimmed = joined.trim_start_matches('.').to_string();
    let cut: String = trimmed.chars().take(50).collect();
    if cut.trim().is_empty() { format!("video_{}", now_ms()) } else { cut }
}

fn guess_ua(url: &str, platform: &str) -> (String, String) {
    let low = url.to_lowercase();
    if low.contains("bilivideo.com") || low.contains("hdslb.com") || low.contains("bilibili") {
        return (UA_PC.into(), "https://www.bilibili.com/".into());
    }
    if low.contains("googlevideo.com") { return (UA_IOS.into(), "https://www.youtube.com/".into()); }
    match platform {
        "youtube" => (UA_IOS.into(), "https://www.youtube.com/".into()),
        "bilibili" => (UA_PC.into(), "https://www.bilibili.com/".into()),
        "xigua" => (UA_IOS.into(), "https://www.ixigua.com/".into()),
        "weibo" => (UA_IOS.into(), "https://m.weibo.cn/".into()),
        "xhs" => (UA_IOS.into(), "https://www.xiaohongshu.com/".into()),
        "csdn" => (UA_PC.into(), "https://edu.csdn.net/".into()),
        "wenku" => (UA_PC.into(), "https://wenku.baidu.com/".into()),
        "kuaishou" => (UA_ANDROID.into(), "https://www.kuaishou.com/".into()),
        _ => (UA_IOS.into(), "https://www.douyin.com/".into()),
    }
}

fn headers_for(task: &Value, url: &str) -> (String, String, String) {
    let platform = task.get("platform").and_then(|v| v.as_str()).unwrap_or("generic");
    let (mut ua, mut referer) = guess_ua(url, platform);
    // 下载策略：tumblr 用 WhatsApp UA，其余沿用平台默认
    if platform == "tumblr" { ua = "WhatsApp/2.0".into(); referer = "https://www.tumblr.com/".into(); }
    let task_ref = task.get("referer").and_then(|v| v.as_str()).unwrap_or("");
    if !task_ref.is_empty() { referer = task_ref.to_string(); }
    (ua, referer, String::new())
}

fn str_vec(v: Option<&Value>) -> Vec<String> {
    match v {
        Some(Value::Array(a)) => a.iter().filter_map(|x| x.as_str()).map(|s| s.to_string()).collect(),
        Some(Value::String(s)) if !s.is_empty() => vec![s.clone()],
        _ => Vec::new(),
    }
}

fn url_list(primary: &str, backups: &[String], alts: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for u in std::iter::once(primary).chain(backups.iter().map(|s| s.as_str())).chain(alts.iter().map(|s| s.as_str())) {
        if u.len() > 10 && !out.iter().any(|x| x == u) { out.push(u.to_string()); }
    }
    out
}

/* ---------------- Store 协作 ---------------- */
fn dl<'a>(app: &'a AppHandle) -> &'a Downloads {
    &app.state::<AppState>().inner().downloads
}

fn store_lock<'a>(app: &'a AppHandle) -> std::sync::MutexGuard<'a, crate::store::Store> {
    app.state::<AppState>().inner().store.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn emit_tasks(app: &AppHandle) {
    let tasks = store_lock(app).tasks();
    let _ = app.emit("tasks:update", tasks);
}

fn get_task(app: &AppHandle, id: &str) -> Option<Value> {
    let tasks = store_lock(app).tasks();
    tasks.as_array().and_then(|arr| arr.iter().find(|t| t.get("id").and_then(|v| v.as_str()) == Some(id)).cloned())
}

fn update_task<F>(app: &AppHandle, id: &str, f: F) -> Option<Value>
where F: FnOnce(&mut Value) {
    let mut st = store_lock(app);
    let mut tasks = st.tasks();
    let arr = tasks.as_array_mut()?;
    let t = arr.iter_mut().find(|t| t.get("id").and_then(|v| v.as_str()) == Some(id))?;
    f(t);
    let out = t.clone();
    st.set_tasks(tasks);
    Some(out)
}

fn is_removed(app: &AppHandle, id: &str) -> bool {
    app.state::<AppState>().downloads.removed.lock().unwrap_or_else(|e| e.into_inner()).contains(id)
}

/* ---------------- 创建任务 ---------------- */
fn pick_ext(kind: &str, url: &str, has_audio: bool) -> String {
    if kind == "image" {
        let low = url.to_lowercase();
        if low.starts_with("data:image/") {
            if low.starts_with("data:image/png") { return ".png".into(); }
            if low.starts_with("data:image/webp") { return ".webp".into(); }
            return ".jpg".into();
        }
        let bare = url.split('?').next().unwrap_or(url).split('#').next().unwrap_or(url).to_lowercase();
        for ext in [".png", ".webp", ".jpeg", ".jpg"] {
            if bare.ends_with(ext) { return if ext == ".jpeg" { ".jpg".into() } else { ext.into() }; }
        }
        return ".jpg".into();
    }
    if is_hls(url) { return ".mp4".into(); }
    if has_audio { return ".mp4".into(); }
    let bare = url.split('?').next().unwrap_or(url).split('#').next().unwrap_or(url).to_lowercase();
    for ext in [".mp4", ".mov", ".m4v", ".webm", ".flv", ".ts"] {
        if bare.ends_with(ext) { return ext.into(); }
    }
    ".mp4".into()
}

pub struct NewTask {
    pub url: String,
    pub backups: Vec<String>,
    pub audio_url: String,
    pub audio_backups: Vec<String>,
    pub alt_urls: Vec<String>,
    pub kind: String,
    pub title: String,
    pub platform: String,
    pub platform_name: String,
    pub source_url: String,
    pub variant_label: String,
    pub variant_height: i64,
    pub referer: String,
    pub cover: String,
    pub image_index: Option<usize>,
}

fn create_task(app: &AppHandle, nt: NewTask) -> Option<Value> {
    let url = nt.url.trim().to_string();
    if url.is_empty() { return None; }
    let kind = if nt.kind.is_empty() { "video".to_string() } else { nt.kind.clone() };
    let title = if nt.title.trim().is_empty() { "视频".to_string() } else { nt.title.trim().to_string() };
    let mut base = sanitize_name(&title);
    if kind != "image" {
        let low = base.to_lowercase();
        for ext in [".mp4", ".m4v", ".mov", ".webm", ".flv", ".mkv", ".ts", ".m3u8"] {
            if low.ends_with(ext) {
                let n = base.len() - ext.len();
                base.truncate(n);
                break;
            }
        }
        if base.trim().is_empty() { base = format!("video_{}", now_ms()); }
    }
    if kind == "image" {
        if let Some(i) = nt.image_index { base = format!("{}_{}", sanitize_name(&title), i + 1); }
    }
    let ext = pick_ext(&kind, &url, !nt.audio_url.is_empty());
    let download_dir = store_lock(app).download_dir.clone();
    let _ = fs::create_dir_all(&download_dir);
    let used: HashSet<String> = store_lock(app).tasks().as_array().cloned().unwrap_or_default().iter()
        .filter_map(|t| t.get("fileName").and_then(|v| v.as_str()).map(|s| s.to_string())).collect();
    let mut file_name = format!("{}{}", base, ext);
    let mut n = 1usize;
    while used.contains(&file_name) || download_dir.join(&file_name).exists() {
        n += 1;
        file_name = format!("{}_{}{}", base, n, ext);
    }
    let file_path = download_dir.join(&file_name).to_string_lossy().to_string();
    let id = format!("t{:x}{}", now_ms(), rand_suffix());
    let task = json!({
        "id": id, "title": title, "platform": nt.platform, "platformName": nt.platform_name,
        "url": url, "audioUrl": nt.audio_url, "backups": nt.backups, "audioBackups": nt.audio_backups,
        "altUrls": nt.alt_urls, "sourceUrl": nt.source_url, "variantLabel": nt.variant_label,
        "variantHeight": nt.variant_height, "referer": nt.referer, "kind": kind,
        "stage": "排队中", "filePath": file_path, "fileName": file_name,
        "totalBytes": 0, "downloadedBytes": 0, "segDone": 0, "segTotal": 0,
        "cover": nt.cover, "status": "waiting", "error": "", "createdAt": now_ms(), "outPaths": []
    });
    {
        let mut st = store_lock(app);
        let mut tasks = st.tasks();
        if let Some(arr) = tasks.as_array_mut() { arr.insert(0, task.clone()); }
        st.set_tasks(tasks);
    }
    emit_tasks(app);
    pump(app);
    Some(task)
}

fn rand_suffix() -> String {
    use std::sync::atomic::AtomicU64;
    static COUNTER: AtomicU64 = AtomicU64::new(0);
    let n = COUNTER.fetch_add(1, Ordering::Relaxed) ^ (now_ms() << 8);
    format!("{:x}", n & 0xffffffffff)
}

fn alt_urls_from_item(item: &Value, primary: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    if let Some(arr) = item.get("variants").and_then(|v| v.as_array()) {
        for v in arr {
            if let Some(u) = v.get("url").and_then(|x| x.as_str()) {
                if u.len() > 10 && u != primary && !out.iter().any(|x| x == u) { out.push(u.to_string()); }
            }
            if let Some(bs) = v.get("backups").and_then(|b| b.as_array()) {
                for b in bs {
                    if let Some(u) = b.as_str() {
                        if u.len() > 10 && u != primary && !out.iter().any(|x| x == u) { out.push(u.to_string()); }
                    }
                }
            }
        }
    }
    out
}

pub fn add_from_item(app: &AppHandle, item: &Value, variant_index: usize) -> Result<Value, String> {
    let vi = variant_index;
    let v = item.get("variants").and_then(|v| v.as_array()).and_then(|a| a.get(vi)).cloned();
    let url = v.as_ref().and_then(|x| x.get("url").and_then(|u| u.as_str()))
        .or_else(|| item.get("videoUrl").and_then(|u| u.as_str())).unwrap_or("").to_string();
    if url.is_empty() { return Err("没有可下载的地址".into()); }
    let backups = str_vec(v.as_ref().and_then(|x| x.get("backups")));
    let audio_url = v.as_ref().and_then(|x| x.get("audioUrl").and_then(|u| u.as_str()))
        .or_else(|| item.get("audioUrl").and_then(|u| u.as_str())).unwrap_or("").to_string();
    let audio_backups = str_vec(v.as_ref().and_then(|x| x.get("audioBackups")));
    let alt_urls = alt_urls_from_item(item, &url);
    let title = item.get("title").and_then(|v| v.as_str()).unwrap_or("视频").to_string();
    let platform = item.get("platform").and_then(|v| v.as_str()).unwrap_or("generic").to_string();
    let platform_name = item.get("platformName").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let source_url = item.get("sourceUrl").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let referer = item.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let cover = item.get("cover").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let variant_label = v.as_ref().and_then(|x| x.get("label").and_then(|l| l.as_str())).unwrap_or("").to_string();
    let variant_height = v.as_ref().and_then(|x| x.get("height").and_then(|h| h.as_i64())).unwrap_or(0);
    create_task(app, NewTask {
        url, backups, audio_url, audio_backups, alt_urls, kind: "video".into(), title, platform,
        platform_name, source_url, variant_label, variant_height, referer, cover, image_index: None,
    }).ok_or_else(|| "创建任务失败".into())
}

pub fn add_variant(app: &AppHandle, item: &Value, variant_index: usize) -> Result<Value, String> {
    let v = item.get("variants").and_then(|x| x.as_array()).and_then(|a| a.get(variant_index)).cloned();
    let v = v.ok_or_else(|| "无效清晰度".to_string())?;
    let url = v.get("url").and_then(|x| x.as_str()).unwrap_or("").to_string();
    if url.is_empty() { return Err("无效清晰度".into()); }
    let backups = str_vec(v.get("backups"));
    let audio_url = v.get("audioUrl").and_then(|x| x.as_str()).map(|s| s.to_string())
        .unwrap_or_else(|| item.get("audioUrl").and_then(|x| x.as_str()).unwrap_or("").to_string());
    let audio_backups = str_vec(v.get("audioBackups"));
    let alt_urls = alt_urls_from_item(item, &url);
    let nt = NewTask {
        url,
        backups,
        audio_url,
        audio_backups,
        alt_urls,
        kind: "video".into(),
        title: item.get("title").and_then(|x| x.as_str()).unwrap_or("视频").to_string(),
        platform: item.get("platform").and_then(|x| x.as_str()).unwrap_or("generic").to_string(),
        platform_name: item.get("platformName").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        source_url: item.get("sourceUrl").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        variant_label: v.get("label").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        variant_height: v.get("height").and_then(|x| x.as_i64()).unwrap_or(0),
        referer: item.get("referer").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        cover: item.get("cover").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        image_index: None,
    };
    create_task(app, nt).ok_or_else(|| "创建任务失败".into())
}

pub fn add_images(app: &AppHandle, item: &Value, only_indices: Option<Vec<usize>>) -> usize {
    let imgs = item.get("images").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let mut count = 0usize;
    for (i, u) in imgs.iter().enumerate() {
        if let Some(list) = &only_indices {
            if !list.contains(&i) { continue; }
        }
        let url = match u.as_str() { Some(u) if !u.is_empty() => u.to_string(), _ => continue };
        let title = item.get("title").and_then(|v| v.as_str()).unwrap_or("图文").to_string();
        let t = create_task(app, NewTask {
            url: url.clone(), backups: Vec::new(), audio_url: String::new(), audio_backups: Vec::new(),
            alt_urls: Vec::new(), kind: "image".into(), title, platform: "generic".into(),
            platform_name: item.get("platformName").and_then(|v| v.as_str()).unwrap_or("图文").to_string(),
            source_url: item.get("sourceUrl").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            variant_label: String::new(), variant_height: 0,
            referer: item.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            cover: url, image_index: Some(i),
        });
        if t.is_some() { count += 1; }
    }
    count
}

pub fn save_text(app: &AppHandle, item: &Value, kind: &str) -> Value {
    let text = item.get("docText").and_then(|v| v.as_str()).unwrap_or("");
    if text.trim().is_empty() { return json!({"ok": false, "error": "没有可下载的文档文本"}); }
    let is_md = kind == "md";
    let title = item.get("title").and_then(|v| v.as_str()).unwrap_or("文档");
    let heading_src: String = title.replace(['\\', '/', ':', '*', '?', '"', '<', '>', '|', '\r', '\n', '\t'], " ")
        .split_whitespace().collect::<Vec<_>>().join(" ").chars().take(40).collect();
    let heading_title = if heading_src.is_empty() { "文档".to_string() } else { heading_src };
    let safe_src: String = title.replace(['\\', '/', ':', '*', '?', '"', '<', '>', '|', '\r', '\n', '\t'], " ")
        .split_whitespace().collect::<Vec<_>>().join(" ").chars().take(50).collect();
    let safe = if safe_src.is_empty() { "文档".to_string() } else { safe_src };
    let ext = if is_md { ".md" } else { ".txt" };
    let download_dir = store_lock(app).download_dir.clone();
    let _ = fs::create_dir_all(&download_dir);
    let used: HashSet<String> = store_lock(app).tasks().as_array().cloned().unwrap_or_default().iter()
        .filter_map(|t| t.get("fileName").and_then(|v| v.as_str()).map(|s| s.to_string())).collect();
    let mut file_name = format!("{}{}", safe, ext);
    let mut n = 1usize;
    while used.contains(&file_name) || download_dir.join(&file_name).exists() {
        n += 1;
        file_name = format!("{}_{}{}", safe, n, ext);
    }
    let file_path = download_dir.join(&file_name);
    let heading = if heading_title.is_empty() { String::new() }
        else if is_md { format!("# {}\n\n", heading_title) } else { format!("{}\n\n", heading_title) };
    match fs::write(&file_path, format!("{}{}", heading, text)) {
        Ok(_) => json!({"ok": true, "path": file_path.to_string_lossy(), "fileName": file_name}),
        Err(e) => json!({"ok": false, "error": e.to_string()}),
    }
}

mod runner;
mod hls_task;
pub use runner::{pump, start_runner};

/* ---------------- 任务操作 ---------------- */
pub fn pause(app: &AppHandle, id: &str) -> bool {
    let Some(task) = get_task(app, id) else { return false; };
    let status = task.get("status").and_then(|v| v.as_str()).unwrap_or("");
    if status == "waiting" || status == "downloading" || status == "muxing" {
        if let Some(ctrl) = app.state::<AppState>().downloads.ctrls.lock().unwrap_or_else(|e| e.into_inner()).get(id).cloned() {
            ctrl.store(true, Ordering::Relaxed);
        }
        update_task(app, id, |t| {
            t["status"] = json!("paused");
            t["stage"] = json!("已暂停");
        });
        emit_tasks(app);
        return true;
    }
    false
}

pub fn resume(app: &AppHandle, id: &str) -> bool {
    let Some(task) = get_task(app, id) else { return false; };
    let status = task.get("status").and_then(|v| v.as_str()).unwrap_or("");
    if status == "paused" || status == "failed" {
        update_task(app, id, |t| {
            t["status"] = json!("waiting");
            t["error"] = json!("");
            t["stage"] = json!("排队中");
        });
        emit_tasks(app);
        pump(app);
    }
    true
}

pub fn remove(app: &AppHandle, id: &str) -> bool {
    {
        let mut removed = dl(app).removed.lock().unwrap_or_else(|e| e.into_inner());
        removed.insert(id.to_string());
    }
    if let Some(ctrl) = app.state::<AppState>().downloads.ctrls.lock().unwrap_or_else(|e| e.into_inner()).get(id).cloned() {
        ctrl.store(true, Ordering::Relaxed);
    }
    let mut removed_task: Option<Value> = None;
    {
        let mut st = store_lock(app);
        let mut tasks = st.tasks();
        if let Some(arr) = tasks.as_array_mut() {
            if let Some(pos) = arr.iter().position(|t| t.get("id").and_then(|v| v.as_str()) == Some(id)) {
                removed_task = Some(arr.remove(pos));
            }
        }
        st.set_tasks(tasks);
    }
    let Some(t) = removed_task else { return false; };
    let fp = t.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if !fp.is_empty() {
        let _ = fs::remove_file(&fp);
        for suf in [".v.mp4", ".a.m4a", ".ts"] { let _ = fs::remove_file(format!("{}{}", fp, suf)); }
        let _ = fs::remove_dir_all(format!("{}.hls", fp));
    }
    for p in str_vec(t.get("outPaths")) { let _ = fs::remove_file(p); }
    app.state::<AppState>().downloads.removed.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
    emit_tasks(app);
    true
}

pub fn pause_all(app: &AppHandle) -> bool {
    // 先把任务快照取出来并释放存储锁，再逐个暂停（pause 内部会再次加锁）
    let snapshot = store_lock(app).tasks().as_array().cloned().unwrap_or_default();
    for t in snapshot {
        let status = t.get("status").and_then(|v| v.as_str()).unwrap_or("");
        if status == "waiting" || status == "downloading" || status == "muxing" {
            if let Some(id) = t.get("id").and_then(|v| v.as_str()) { pause(app, id); }
        }
    }
    true
}

pub fn resume_all(app: &AppHandle) -> bool {
    let snapshot = store_lock(app).tasks().as_array().cloned().unwrap_or_default();
    for t in snapshot {
        if t.get("status").and_then(|v| v.as_str()) == Some("paused") {
            if let Some(id) = t.get("id").and_then(|v| v.as_str()) { resume(app, id); }
        }
    }
    true
}

pub fn clear_finished(app: &AppHandle) -> usize {
    let active = app.state::<AppState>().downloads.active.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let mut removed = 0usize;
    let mut keep: Vec<Value> = Vec::new();
    let mut st = store_lock(app);
    let tasks = st.tasks();
    let arr = tasks.as_array().cloned().unwrap_or_default();
    for t in arr {
        let id = t.get("id").and_then(|v| v.as_str()).unwrap_or("");
        let status = t.get("status").and_then(|v| v.as_str()).unwrap_or("");
        if (status == "done" || status == "failed") && !active.contains(id) {
            let fp = t.get("filePath").and_then(|v| v.as_str()).unwrap_or("");
            if !fp.is_empty() { let _ = fs::remove_file(fp); }
            for p in str_vec(t.get("outPaths")) { let _ = fs::remove_file(p); }
            removed += 1;
        } else {
            keep.push(t);
        }
    }
    st.set_tasks(json!(keep));
    drop(st);
    emit_tasks(app);
    removed
}

