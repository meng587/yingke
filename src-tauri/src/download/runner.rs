use super::*;
use super::hls_task::run_hls_task;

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
            let mut active = downloads.active.lock().unwrap_or_else(|e| e.into_inner());
            if active.len() >= conc { return; }
            if active.contains(&id) { continue; }
            active.insert(id.clone());
            drop(active);
            downloads.removed.lock().unwrap_or_else(|e| e.into_inner()).remove(&id);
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
        if downloads.active.lock().unwrap_or_else(|e| e.into_inner()).len() >= conc { break; }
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

pub(super) fn spawn_pump(app: &AppHandle) {
    let a = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
        pump(&a);
    });
}

pub(super) async fn run_task(app: AppHandle, id: String) {
    let task = match get_task(&app, &id) { Some(t) => t, None => { finish_active(&app, &id); return; } };
    let ctrl = Arc::new(AtomicBool::new(false));
    app.state::<AppState>().downloads.ctrls.lock().unwrap_or_else(|e| e.into_inner()).insert(id.clone(), ctrl.clone());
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
    app.state::<AppState>().downloads.ctrls.lock().unwrap_or_else(|e| e.into_inner()).remove(&id);
    finish_active(&app, &id);
    emit_tasks(&app);
    spawn_pump(&app);
}

pub(super) fn finish_active(app: &AppHandle, id: &str) {
    app.state::<AppState>().downloads.active.lock().unwrap_or_else(|e| e.into_inner()).remove(id);
}

pub(super) async fn run_data_image(app: &AppHandle, id: &str, url: &str) -> Result<(), String> {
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

pub(super) async fn run_simple(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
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
                let should = { let mut g = map.lock().unwrap_or_else(|e| e.into_inner()); let prev = g.get(&id_cb).copied().unwrap_or(0); if now.saturating_sub(prev) > 250 { g.insert(id_cb.clone(), now); true } else { false } };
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

pub(super) async fn download_to(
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
            let should = { let mut g = map.lock().unwrap_or_else(|e| e.into_inner()); let prev = g.get(&id_cb).copied().unwrap_or(0); if now.saturating_sub(prev) > 250 { g.insert(id_cb.clone(), now); true } else { false } };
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

pub(super) async fn run_dash(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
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

