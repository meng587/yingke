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
    app.state::<AppState>().inner().store.lock().unwrap()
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
    app.state::<AppState>().downloads.removed.lock().unwrap().contains(id)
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

/* ---------------- 队列调度 ---------------- */
pub fn pump(app: &AppHandle) {
    let downloads = &app.state::<AppState>().downloads;
    let conc = {
        let st = store_lock(app);
        let c = st.settings().get("concurrency").and_then(|v| v.as_i64()).unwrap_or(2);
        c.clamp(1, 6) as usize
    };
    loop {
        let tasks = store_lock(app).tasks();
        let mut next_id: Option<String> = None;
        for t in tasks.as_array().cloned().unwrap_or_default() {
            let status = t.get("status").and_then(|v| v.as_str()).unwrap_or("");
            if status != "waiting" { continue; }
            let id = t.get("id").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if id.is_empty() { continue; }
            let mut active = downloads.active.lock().unwrap();
            if active.len() >= conc { return; }
            if active.contains(&id) { continue; }
            active.insert(id.clone());
            drop(active);
            downloads.removed.lock().unwrap().remove(&id);
            next_id = Some(id);
            break;
        }
        match next_id {
            Some(id) => {
                let a = app.clone();
                tauri::async_runtime::spawn(async move { run_task(a, id).await; });
            }
            None => break,
        }
        if downloads.active.lock().unwrap().len() >= conc { break; }
    }
}

pub fn start_runner(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        loop {
            tokio::time::sleep(std::time::Duration::from_millis(250)).await;
            pump(&app);
        }
    });
}

fn spawn_pump(app: &AppHandle) {
    let a = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
        pump(&a);
    });
}

async fn run_task(app: AppHandle, id: String) {
    let task = match get_task(&app, &id) { Some(t) => t, None => { finish_active(&app, &id); return; } };
    let ctrl = Arc::new(AtomicBool::new(false));
    app.state::<AppState>().downloads.ctrls.lock().unwrap().insert(id.clone(), ctrl.clone());
    update_task(&app, &id, |t| {
        if t.get("status").and_then(|v| v.as_str()) == Some("waiting") {
            t["status"] = json!("downloading");
            t["error"] = json!("");
            t["stage"] = json!("准备下载…");
        }
    });
    emit_tasks(&app);

    let kind = task.get("kind").and_then(|v| v.as_str()).unwrap_or("video").to_string();
    let url = task.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let audio_url = task.get("audioUrl").and_then(|v| v.as_str()).unwrap_or("").to_string();

    let res: Result<(), String> = if kind == "image" && url.starts_with("data:image/") {
        run_data_image(&app, &id, &url).await
    } else if kind == "image" {
        run_simple(&app, &id, &ctrl).await
    } else if is_hls(&url) {
        run_hls_task(&app, &id, &ctrl).await
    } else if !audio_url.is_empty() {
        run_dash(&app, &id, &ctrl).await
    } else {
        run_simple(&app, &id, &ctrl).await
    };

    let removed = is_removed(&app, &id);
    if !removed {
        match res {
            Ok(()) => {}
            Err(e) => {
                if ctrl.load(Ordering::Relaxed) {
                    update_task(&app, &id, |t| {
                        t["status"] = json!("paused");
                        t["stage"] = json!("已暂停");
                    });
                } else {
                    update_task(&app, &id, |t| {
                        t["status"] = json!("failed");
                        t["error"] = json!(e);
                        t["stage"] = json!("下载失败");
                    });
                }
            }
        }
    }
    app.state::<AppState>().downloads.ctrls.lock().unwrap().remove(&id);
    finish_active(&app, &id);
    emit_tasks(&app);
    spawn_pump(&app);
}

fn finish_active(app: &AppHandle, id: &str) {
    app.state::<AppState>().downloads.active.lock().unwrap().remove(id);
}

async fn run_data_image(app: &AppHandle, id: &str, url: &str) -> Result<(), String> {
    let task = get_task(app, id).ok_or("任务不存在")?;
    let path = task.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let b64 = url.split(',').nth(1).ok_or("图片数据格式异常")?;
    let buf = base64::engine::general_purpose::STANDARD.decode(b64).map_err(|e| format!("图片数据格式异常: {}", e))?;
    if let Some(parent) = Path::new(&path).parent() { let _ = fs::create_dir_all(parent); }
    tokio::fs::write(&path, &buf).await.map_err(|e| e.to_string())?;
    let len = buf.len() as u64;
    update_task(app, id, |t| {
        t["downloadedBytes"] = json!(len);
        t["totalBytes"] = json!(len);
        t["status"] = json!("done");
        t["stage"] = json!("已完成");
        t["outPaths"] = json!([path]);
    });
    Ok(())
}

async fn update_progress(app: &AppHandle, id: &str, received: u64, total: u64, stage: String) {
    update_task(app, id, |t| {
        t["downloadedBytes"] = json!(received);
        if total > 0 { t["totalBytes"] = json!(total); }
        t["stage"] = json!(stage);
    });
    emit_tasks(app);
}

async fn run_simple(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
    let task = get_task(app, id).ok_or("任务不存在")?;
    let url = task.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let url2 = url.clone();
    let backups = str_vec(task.get("backups"));
    let alts = str_vec(task.get("altUrls"));
    let file_path = task.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let urls = url_list(&url2, &backups, &alts);
    let mut last_err = String::new();
    let a = app.clone();
    let id_owned = id.to_string();
    let mut done = false;
    for u in urls {
        if ctrl.load(Ordering::Relaxed) { return Ok(()); }
        let (ua, referer, cookie) = headers_for(&task, &u);
        let outcome = {
            let app_cb = app.clone();
            let id_cb = id.to_string();
            let seg_url = u.clone();
            http::download_resume(&u, &file_path, &ua, &referer, &cookie, ctrl, move |received, total| {
                let pct = if total > 0 { (received as f64 / total as f64 * 100.0).floor() as i64 } else { 0 };
                let stage = if total > 0 {
                    format!("下载中 {}% · {} / {}", pct, fmt_bytes(received), fmt_bytes(total))
                } else {
                    format!("下载中 · {}", fmt_bytes(received))
                };
                let _ = (&app_cb, &id_cb, &seg_url);
                update_task(&app_cb, &id_cb, |t| {
                    t["downloadedBytes"] = json!(received);
                    if total > 0 { t["totalBytes"] = json!(total); }
                    t["stage"] = json!(stage);
                });
                // 进度事件节流：仅在秒级变化时触发发送
                static LAST: std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<String, u64>>> = std::sync::OnceLock::new();
                let map = LAST.get_or_init(|| std::sync::Mutex::new(std::collections::HashMap::new()));
                let now = now_ms();
                let should = { let mut g = map.lock().unwrap(); let prev = g.get(&id_cb).copied().unwrap_or(0); if now.saturating_sub(prev) > 250 { g.insert(id_cb.clone(), now); true } else { false } };
                if should { emit_tasks(&app_cb); }
            }).await
        };
        match outcome {
            http::DlOutcome::Done { total } => {
                last_err.clear();
                // 校验是否误把 m3u8 文本当视频下载
                let is_m3u8_text = fs::read(&file_path).ok().map(|b| b.len() >= 7 && &b[..7] == b"#EXTM3U").unwrap_or(false);
                if is_m3u8_text && !is_hls(&u) {
                    let _ = fs::remove_file(&file_path);
                    let _ = total;
                    return run_hls_task(app, id, ctrl).await;
                }
                let size = fs::metadata(&file_path).map(|m| m.len()).unwrap_or(total);
                update_task(app, id, |t| {
                    t["status"] = json!("done");
                    t["stage"] = json!("已完成");
                    t["downloadedBytes"] = json!(size);
                    t["totalBytes"] = json!(size);
                    t["outPaths"] = json!([file_path]);
                });
                done = true;
                break;
            }
            http::DlOutcome::Paused { .. } => return Ok(()),
            http::DlOutcome::Error(e) => {
                last_err = e;
                if last_err.starts_with("HTTP ") {
                    let _ = fs::remove_file(&file_path);
                }
            }
        }
    }
    let _ = (&a, &id_owned);
    if !done && !last_err.is_empty() {
        return Err(last_err);
    }
    Ok(())
}

async fn download_to(
    app: &AppHandle, id: &str, url: &str, file_path: &str, task: &Value, ctrl: &Arc<AtomicBool>,
    prog_base: u64, label: &str,
) -> Result<u64, String> {
    let urls = url_list(url, &Vec::new(), &Vec::new());
    let mut last_err = String::new();
    for u in urls {
        if ctrl.load(Ordering::Relaxed) { return Ok(0); }
        let (ua, referer, cookie) = headers_for(task, &u);
        let app_cb = app.clone();
        let id_cb = id.to_string();
        let lbl = label.to_string();
        let outcome = http::download_resume(&u, file_path, &ua, &referer, &cookie, ctrl, move |received, total| {
            let pct = if total > 0 { (received as f64 / total as f64 * 100.0).floor() as i64 } else { 0 };
            let overall = prog_base + received;
            let stage = if total > 0 {
                format!("{} {}% · {}", lbl, pct, fmt_bytes(received))
            } else { format!("{} · {}", lbl, fmt_bytes(received)) };
            update_task(&app_cb, &id_cb, |t| {
                t["downloadedBytes"] = json!(overall);
                if total > 0 { t["totalBytes"] = json!(prog_base + total); }
                t["stage"] = json!(stage);
            });
            static LAST: std::sync::OnceLock<std::sync::Mutex<std::collections::HashMap<String, u64>>> = std::sync::OnceLock::new();
            let map = LAST.get_or_init(|| std::sync::Mutex::new(std::collections::HashMap::new()));
            let now = now_ms();
            let should = { let mut g = map.lock().unwrap(); let prev = g.get(&id_cb).copied().unwrap_or(0); if now.saturating_sub(prev) > 250 { g.insert(id_cb.clone(), now); true } else { false } };
            if should { emit_tasks(&app_cb); }
        }).await;
        match outcome {
            http::DlOutcome::Done { .. } => {
                return Ok(fs::metadata(file_path).map(|m| m.len()).unwrap_or(0));
            }
            http::DlOutcome::Paused { .. } => return Ok(0),
            http::DlOutcome::Error(e) => {
                last_err = e;
                if last_err.starts_with("HTTP ") { let _ = fs::remove_file(file_path); }
            }
        }
    }
    if last_err.is_empty() { Err("无可用下载地址".into()) } else { Err(last_err) }
}

async fn run_dash(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
    let task = get_task(app, id).ok_or("任务不存在")?;
    let url = task.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let audio_url = task.get("audioUrl").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let file_path = task.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let v_path = format!("{}.v.mp4", file_path);
    let a_path = format!("{}.a.m4a", file_path);
    if ctrl.load(Ordering::Relaxed) { return Ok(()); }
    update_task(app, id, |t| { t["stage"] = json!("下载视频流…"); });
    emit_tasks(app);
    let vsize = download_to(app, id, &url, &v_path, &task, ctrl, 0, "下载视频流").await?;
    if ctrl.load(Ordering::Relaxed) { return Ok(()); }
    let v_received = fs::metadata(&v_path).map(|m| m.len()).unwrap_or(0);
    let _ = &vsize;
    update_task(app, id, |t| { t["stage"] = json!("下载音频流…"); });
    emit_tasks(app);
    let _ = download_to(app, id, &audio_url, &a_path, &task, ctrl, v_received, "下载音频流").await?;
    if ctrl.load(Ordering::Relaxed) { return Ok(()); }
    // 合并音视频
    update_task(app, id, |t| { t["status"] = json!("muxing"); t["stage"] = json!("合并音视频…"); });
    emit_tasks(app);
    let _ = fs::remove_file(&file_path);
    let mut args: Vec<String> = vec!["-i".into(), v_path.clone(), "-i".into(), a_path.clone(), "-c".into(), "copy".into(), "-shortest".into(), "-movflags".into(), "+faststart".into(), file_path.clone()];
    let r = ffmpeg::run_ff(args.clone(), RunOpts::default()).await;
    let ok = r.ok && Path::new(&file_path).exists() && fs::metadata(&file_path).map(|m| m.len() >= 100).unwrap_or(false);
    if !ok {
        let _ = fs::remove_file(&file_path);
        args = vec!["-i".into(), v_path.clone(), "-i".into(), a_path.clone(),
            "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "21".into(),
            "-pix_fmt".into(), "yuv420p".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into(),
            "-movflags".into(), "+faststart".into(), file_path.clone()];
        let r2 = ffmpeg::run_ff(args, RunOpts::default()).await;
        if !(r2.ok && Path::new(&file_path).exists()) {
            return Err(format!("合并失败: {}", if r2.error.is_empty() { "音视频合流失败".into() } else { r2.error }));
        }
    }
    let _ = fs::remove_file(&v_path);
    let _ = fs::remove_file(&a_path);
    let size = fs::metadata(&file_path).map(|m| m.len()).unwrap_or(0);
    update_task(app, id, |t| {
        t["status"] = json!("done");
        t["stage"] = json!("已完成");
        t["downloadedBytes"] = json!(size);
        t["totalBytes"] = json!(size);
        t["outPaths"] = json!([file_path]);
    });
    Ok(())
}

/* ---------------- HLS 下载 ---------------- */
fn split_hls_url(raw: &str) -> (String, u32, String) {
    if let Some(hash) = raw.find('#') {
        let base = raw[..hash].to_string();
        let frag = &raw[hash + 1..];
        if let Some(rest) = frag.strip_prefix("ykh=") {
            let h = rest.split('&').next().unwrap_or("").parse::<u32>().unwrap_or(0);
            return (base, h, String::new());
        }
        if frag.starts_with("http://") || frag.starts_with("https://") {
            return (base, 0, frag.to_string());
        }
    }
    (raw.to_string(), 0, String::new())
}

fn decrypt_segment(data: Vec<u8>, key: &[u8], iv: &[u8; 16]) -> Vec<u8> {
    use cbc::cipher::block_padding::Pkcs7;
    use cbc::cipher::{BlockDecryptMut, KeyIvInit};
    if key.len() != 16 { return data; }
    let mut buf = data;
    match cbc::Decryptor::<aes::Aes128>::new_from_slices(key, iv) {
        Ok(dec) => dec.decrypt_padded_mut::<Pkcs7>(&mut buf).map(|s| s.to_vec()).unwrap_or(buf),
        Err(_) => buf,
    }
}

fn iv_from_key(key: &Option<hls::Key>, seq: u64) -> [u8; 16] {
    let mut iv = [0u8; 16];
    if let Some(k) = key {
        if !k.iv.is_empty() {
            let hex = k.iv.trim_start_matches("0x").trim_start_matches("0X");
            let padded = format!("{:0>32}", hex);
            if let Some(bytes) = hex_decode(padded.as_str()) {
                if bytes.len() == 16 { iv.copy_from_slice(&bytes); return iv; }
            }
        }
    }
    iv[8..16].copy_from_slice(&seq.to_be_bytes());
    iv
}

fn hex_decode(s: &str) -> Option<Vec<u8>> {
    if s.len() % 2 != 0 { return None; }
    let mut out = Vec::with_capacity(s.len() / 2);
    let b = s.as_bytes();
    let val = |c: u8| -> Option<u8> {
        match c { b'0'..=b'9' => Some(c - b'0'), b'a'..=b'f' => Some(c - b'a' + 10), b'A'..=b'F' => Some(c - b'A' + 10), _ => None }
    };
    let mut i = 0;
    while i < b.len() {
        out.push((val(b[i])? << 4) | val(b[i + 1])?);
        i += 2;
    }
    Some(out)
}

async fn download_hls_segments(
    app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>, pl: &hls::Playlist, dir: &Path,
    prefix: &str, ua: &str, referer: &str, track_progress: bool,
) -> Result<Vec<u8>, String> {
    let _ = fs::create_dir_all(dir);
    let hdr = format!("Referer: {}\r\nUser-Agent: {}\r\n", if referer.is_empty() { "https://www.bilibili.com/" } else { referer }, ua);
    // 密钥
    let mut key_bytes: Option<Vec<u8>> = None;
    if let Some(k) = pl.segments.iter().find_map(|s| s.key.as_ref()) {
        if !k.uri.is_empty() {
            let kr = http::get_buf(&k.uri, ua, referer, "", 20000).await;
            if !kr.ok { return Err("HLS 解密密钥获取失败".into()); }
            key_bytes = Some(kr.buf);
        }
    }
    let _ = &hdr;
    let total = pl.segments.len();
    if track_progress {
        update_task(app, id, |t| {
            t["segTotal"] = json!(total);
            t["segDone"] = json!(0);
            t["stage"] = json!(format!("下载分片 0/{}", total));
        });
        emit_tasks(app);
    }
    let mut done_count = 0usize;
    let mut last_emit = 0u64;
    let mut results: Vec<Option<Vec<u8>>> = vec![None; total];
    let concurrency = 4usize;
    let mut idx = 0usize;
    while idx < total {
        if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
        let end = (idx + concurrency).min(total);
        let mut futs = Vec::new();
        for i in idx..end {
            let seg = pl.segments[i].clone();
            let ua = ua.to_string();
            let referer = referer.to_string();
            let key = key_bytes.clone();
            futs.push(async move {
                let mut last_err = String::new();
                for attempt in 0..3 {
                    if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
                    let r = http::get_buf(&seg.url, &ua, &referer, "", 30000).await;
                    if !r.ok {
                        last_err = format!("HTTP {}", r.code);
                        tokio::time::sleep(std::time::Duration::from_millis((300u64 << attempt).min(1200))).await;
                        continue;
                    }
                    let mut data = r.buf;
                    if let (Some(k), Some(kb)) = (&seg.key, &key) {
                        if !k.uri.is_empty() {
                            let iv = iv_from_key(&Some(k.clone()), seg.seq);
                            data = decrypt_segment(data, kb, &iv);
                        }
                    }
                    if data.is_empty() { last_err = "分片内容为空".into(); continue; }
                    return Ok::<Vec<u8>, String>(data);
                }
                Err(last_err)
            });
        }
        let fetched = join_all(futs).await;
        for (off, r) in fetched.into_iter().enumerate() {
            match r {
                Ok(data) => { results[idx + off] = Some(data); done_count += 1; }
                Err(e) => {
                    if ctrl.load(Ordering::Relaxed) || e.is_empty() { return Err(String::new()); }
                    return Err(format!("分片下载失败: {}", e));
                }
            }
        }
        // 落盘，降低内存占用
        for i in idx..end {
            if let Some(data) = results[i].take() {
                let seg_file = dir.join(format!("{}_{:05}.ts", prefix, i));
                tokio::fs::write(&seg_file, &data).await.map_err(|e| e.to_string())?;
            }
        }
        idx = end;
        if track_progress {
            let now = now_ms();
            if now.saturating_sub(last_emit) > 250 || done_count >= total {
                last_emit = now;
                update_task(app, id, |t| {
                    t["segDone"] = json!(done_count);
                    t["stage"] = json!(format!("下载分片 {}/{}", done_count, total));
                });
                emit_tasks(app);
            }
        }
    }
    // 合并为临时 TS
    let out_path = dir.join(format!("{}_all.ts", prefix));
    let mut f = tokio::fs::File::create(&out_path).await.map_err(|e| e.to_string())?;
    for i in 0..total {
        let seg_file = dir.join(format!("{}_{:05}.ts", prefix, i));
        if let Ok(data) = tokio::fs::read(&seg_file).await {
            f.write_all(&data).await.map_err(|e| e.to_string())?;
            let _ = tokio::fs::remove_file(&seg_file).await;
        }
    }
    f.flush().await.ok();
    Ok(Vec::new())
}

async fn run_hls_task(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
    let task = get_task(app, id).ok_or("任务不存在")?;
    let raw_url = task.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let (master_url, want_h, frag_audio) = split_hls_url(&raw_url);
    let (mut ua, mut referer, _) = headers_for(&task, &master_url);
    if task.get("platform").and_then(|v| v.as_str()) == Some("youtube") { ua = UA_PC.into(); }
    if referer.is_empty() { referer = task.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string(); }
    let file_path = task.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let dir = PathBuf::from(format!("{}.hls", file_path));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    update_task(app, id, |t| { t["stage"] = json!("读取 HLS 播放列表…"); });
    emit_tasks(app);

    let mr = http::get_text(&master_url, &ua, &referer, "", 20000).await;
    if !mr.ok { return Err(format!("播放列表读取失败 HTTP {}", mr.code)); }
    let mut pl_url = master_url.clone();
    let mut pl = hls::parse_m3u8(&mr.body, &pl_url);
    let mut audio_url = String::new();
    if pl.has_master {
        if pl.variants.is_empty() { return Err("HLS 主列表没有可用清晰度".into()); }
        let mut pick = pl.variants[0].clone();
        if want_h > 0 {
            if let Some(v) = pl.variants.iter().find(|v| v.short_side == want_h) { pick = v.clone(); }
            else if let Some(v) = pl.variants.iter().filter(|v| v.short_side > 0 && v.short_side <= want_h)
                .max_by_key(|v| v.short_side) { pick = v.clone(); }
            else if let Some(v) = pl.variants.iter().min_by_key(|v| v.short_side) { pick = v.clone(); }
        } else {
            pick = pl.variants.iter().find(|v| v.short_side > 0 && v.short_side <= 1080).cloned()
                .unwrap_or_else(|| pl.variants.iter().max_by_key(|v| v.short_side).cloned().unwrap_or(pick));
            if let Some(best) = pl.variants.iter().max_by_key(|v| v.short_side) {
                if best.short_side <= 1080 { pick = best.clone(); }
            }
        }
        if !pl.audio.is_empty() {
            let grp = pick.group.clone();
            let au = pl.audio.iter()
                .find(|a| !grp.is_empty() && a.group == grp && a.default)
                .or_else(|| pl.audio.iter().find(|a| !grp.is_empty() && a.group == grp))
                .or_else(|| pl.audio.iter().find(|a| a.default))
                .or_else(|| pl.audio.first());
            if let Some(a) = au { audio_url = a.url.clone(); }
        }
        pl_url = pick.url.clone();
        let r2 = http::get_text(&pl_url, &ua, &referer, "", 20000).await;
        if !r2.ok { return Err(format!("子播放列表读取失败 HTTP {}", r2.code)); }
        pl = hls::parse_m3u8(&r2.body, &pl_url);
        if audio_url.is_empty() && !pl.audio.is_empty() {
            let au = pl.audio.iter().find(|a| a.default).or_else(|| pl.audio.first());
            if let Some(a) = au { audio_url = a.url.clone(); }
        }
    }
    if !frag_audio.is_empty() { audio_url = frag_audio; }
    if pl.segments.is_empty() { return Err("HLS 播放列表没有分片".into()); }

    let empty = download_hls_segments(app, id, ctrl, &pl, &dir, "v", &ua, &referer, true).await;
    if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
    empty?;
    let v_ts = dir.join("v_all.ts");

    let mut a_ts: Option<PathBuf> = None;
    if !audio_url.is_empty() {
        let ar = http::get_text(&audio_url, &ua, &referer, "", 20000).await;
        if ar.ok {
            let mut a_base = audio_url.clone();
            let mut apl = hls::parse_m3u8(&ar.body, &a_base);
            if apl.has_master && !apl.variants.is_empty() {
                let au0 = apl.audio.first().cloned();
                a_base = apl.variants[0].url.clone();
                let ar2 = http::get_text(&a_base, &ua, &referer, "", 20000).await;
                if ar2.ok {
                    apl = hls::parse_m3u8(&ar2.body, &a_base);
                    if apl.audio.is_empty() { if let Some(a) = au0 { apl.audio.push(a); } }
                }
            }
            if !apl.segments.is_empty() {
                let r = download_hls_segments(app, id, ctrl, &apl, &dir, "a", &ua, &referer, false).await;
                if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
                if r.is_ok() {
                    let p = dir.join("a_all.ts");
                    if p.exists() && fs::metadata(&p).map(|m| m.len() >= 100).unwrap_or(false) { a_ts = Some(p); }
                }
            }
        }
    }

    update_task(app, id, |t| { t["status"] = json!("muxing"); t["stage"] = json!("合并为 MP4…"); });
    emit_tasks(app);
    let _ = fs::remove_file(&file_path);
    let build_args = |reencode: bool| -> Vec<String> {
        let mut a: Vec<String> = vec!["-i".into(), v_ts.to_string_lossy().to_string()];
        if let Some(at) = &a_ts { a.push("-i".into()); a.push(at.to_string_lossy().to_string()); }
        if reencode {
            a.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "21".into(),
                "-pix_fmt".into(), "yuv420p".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into()]);
        } else {
            a.extend(["-c".into(), "copy".into(), "-bsf:a".into(), "aac_adtstoasc".into()]);
        }
        if a_ts.is_some() { a.push("-shortest".into()); }
        a.extend(["-movflags".into(), "+faststart".into(), file_path.clone()]);
        a
    };
    let r = ffmpeg::run_ff(build_args(false), RunOpts::default()).await;
    let ok = r.ok && Path::new(&file_path).exists() && fs::metadata(&file_path).map(|m| m.len() >= 100).unwrap_or(false);
    if !ok {
        let _ = fs::remove_file(&file_path);
        let r2 = ffmpeg::run_ff(build_args(true), RunOpts::default()).await;
        if !(r2.ok && Path::new(&file_path).exists()) {
            return Err(format!("HLS 合并失败: {}", if r2.error.is_empty() { "ffmpeg 合并失败".into() } else { r2.error }));
        }
    }
    let _ = fs::remove_dir_all(&dir);
    let size = fs::metadata(&file_path).map(|m| m.len()).unwrap_or(0);
    update_task(app, id, |t| {
        t["status"] = json!("done");
        t["stage"] = json!("已完成");
        t["downloadedBytes"] = json!(size);
        t["totalBytes"] = json!(size);
        t["outPaths"] = json!([file_path]);
    });
    Ok(())
}

/* ---------------- 任务操作 ---------------- */
pub fn pause(app: &AppHandle, id: &str) -> bool {
    let Some(task) = get_task(app, id) else { return false; };
    let status = task.get("status").and_then(|v| v.as_str()).unwrap_or("");
    if status == "waiting" || status == "downloading" || status == "muxing" {
        if let Some(ctrl) = app.state::<AppState>().downloads.ctrls.lock().unwrap().get(id).cloned() {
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
        let mut removed = dl(app).removed.lock().unwrap();
        removed.insert(id.to_string());
    }
    if let Some(ctrl) = app.state::<AppState>().downloads.ctrls.lock().unwrap().get(id).cloned() {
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
    app.state::<AppState>().downloads.removed.lock().unwrap().remove(id);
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
    let active = app.state::<AppState>().downloads.active.lock().unwrap().clone();
    let mut removed = 0usize;
    let mut keep: Vec<Value> = Vec::new();
    let mut st = store_lock(app);
    let mut tasks = st.tasks();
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

pub fn task_file_path(app: &AppHandle, id: &str) -> Option<String> {
    let tasks = store_lock(app).tasks();
    tasks.as_array()?.iter().find(|t| t.get("id").and_then(|v| v.as_str()) == Some(id))
        .and_then(|t| t.get("filePath").and_then(|v| v.as_str()).map(|s| s.to_string()))
}