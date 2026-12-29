// 映刻 · Tauri 2（Rust）桌面端入口
// 前端继续复用 renderer/ 下的现有页面，由 tauri-bridge.js 把 window.api 映射到本进程的 api_invoke。
mod autoclean;
mod download;
mod ffmpeg;
mod hls;
mod http;
mod media;
mod parse;
mod rules;
mod store;
mod update;
mod webparse;

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use ffmpeg::{Cue, Jobs};
use serde_json::{json, Value};
use store::{clean_name_for_api, now_ms, Store};
use tauri::window::{ProgressBarState, ProgressBarStatus};
use tauri::{AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, PhysicalSize, State, UserAttentionType, WebviewUrl, WebviewWindow, WebviewWindowBuilder};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_notification::NotificationExt;

pub struct AppState {
    pub store: Mutex<Store>,
    pub jobs: Jobs,
    pub downloads: download::Downloads,
    pub rules: rules::RulesState,
}


/// 解析主入口：原生/通用页面解析失败或拿不到媒体时，走隐藏浏览器（真 WebView 渲染）兜底
async fn parse_with_fallback(app: &AppHandle, text: &str, settings: &Value, data_dir: &Path) -> (Result<Value, parse::PErr>, &'static str) {
    let first = parse::parse_url(text, settings, data_dir).await;
    match first {
        Ok(item) if parse::has_media_pub(&item) => (Ok(item), ""),
        other => {
            let link = parse::first_url(text);
            let pf = parse::detect_platform(&link);
            if (link.starts_with("http://") || link.starts_with("https://")) && pf != "direct" {
                if let Some(rendered) = webparse::fetch_rendered(app, &link, &pf).await {
                    let html = rendered.get("html").and_then(|v| v.as_str()).unwrap_or("");
                    if html.len() > 200 {
                        let extra: Vec<String> = rendered.get("urls").and_then(|v| v.as_array())
                            .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
                            .unwrap_or_default();
                        let cookie = parse::cookie_for_platform(&pf, settings);
                        if let Ok(it) = parse::parse_rendered(&link, &pf, html, data_dir, &extra, &cookie).await {
                            if parse::has_media_pub(&it) {
                                return (Ok(it), "web");
                            }
                        }
                    }
                }
            }
            (other, "")
        }
    }
}

fn arg_str(args: &[Value], i: usize) -> String {
    args.get(i).and_then(|v| v.as_str()).unwrap_or("").to_string()
}

fn arg_value(args: &[Value], i: usize) -> Value {
    args.get(i).cloned().unwrap_or(Value::Null)
}

fn reveal_in_folder(path: &str) -> bool {
    let p = Path::new(path);
    if !p.exists() { return false; }
    #[cfg(target_os = "macos")]
    {
        return std::process::Command::new("open").args(["-R", path]).status().map(|s| s.success()).unwrap_or(false);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("explorer")
            .arg(format!("/select,{}", path))
            .creation_flags(0x08000000)
            .spawn();
        return true;
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let parent = p.parent().map(|x| x.to_string_lossy().to_string()).unwrap_or_default();
        return std::process::Command::new("xdg-open").arg(parent).status().map(|s| s.success()).unwrap_or(false);
    }
}

fn open_path(path: &str) -> String {
    #[cfg(target_os = "macos")]
    {
        match std::process::Command::new("open").arg(path).status() {
            Ok(s) if s.success() => return String::new(),
            Ok(_) => return "打开失败".into(),
            Err(e) => return e.to_string(),
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        match std::process::Command::new("explorer").arg(path).creation_flags(0x08000000).spawn() {
            Ok(_) => return String::new(),
            Err(e) => return e.to_string(),
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        match std::process::Command::new("xdg-open").arg(path).spawn() {
            Ok(_) => return String::new(),
            Err(e) => return e.to_string(),
        }
    }
}

fn platform_name() -> &'static str {
    if cfg!(target_os = "macos") { "darwin" }
    else if cfg!(windows) { "win32" }
    else { "linux" }
}

fn file_path_to_string(fp: tauri_plugin_dialog::FilePath) -> Option<String> {
    fp.into_path().ok().map(|p| p.to_string_lossy().to_string())
}

#[tauri::command]
async fn api_invoke(
    app: AppHandle,
    state: State<'_, AppState>,
    channel: String,
    args: Vec<Value>,
) -> Result<Value, String> {
    match channel.as_str() {
        /* ---------------- 应用信息 ---------------- */
        "app:info" => {
            let (dl, out) = {
                let st = state.store.lock().unwrap();
                (st.download_dir.to_string_lossy().to_string(), st.output_dir.to_string_lossy().to_string())
            };
            Ok(json!({
                "version": app.package_info().version.to_string(),
                "name": "映刻",
                "platform": platform_name(),
                "isPackaged": !cfg!(debug_assertions),
                "justUpdated": std::env::args().any(|a| a == "--updated"),
                "downloadDir": dl,
                "outputDir": out
            }))
        }

        /* ---------------- 剪贴板 ---------------- */
        "clip:read" => Ok(json!(app.clipboard().read_text().unwrap_or_default())),
        "clip:write" => {
            let text = arg_str(&args, 0);
            app.clipboard().write_text(text).map_err(|e| e.to_string())?;
            Ok(json!(true))
        }

        /* ---------------- 文件选择 ---------------- */
        "dialog:pick" => {
            let opts = arg_value(&args, 0);
            let kind = opts.get("kind").and_then(|v| v.as_str()).unwrap_or("video");
            let title = opts.get("title").and_then(|v| v.as_str()).unwrap_or("选择文件");
            let multi = opts.get("multi").and_then(|v| v.as_bool()).unwrap_or(false);
            let (fname, exts): (&str, &[&str]) = match kind {
                "audio" => ("音频文件", &["mp3", "m4a", "aac", "wav", "flac", "ogg"]),
                "subtitle" => ("字幕文件", &["srt", "ass", "ssa", "vtt"]),
                "image" => ("图片文件", &["jpg", "jpeg", "png", "webp", "bmp"]),
                _ => ("视频文件", &["mp4", "mov", "mkv", "avi", "flv", "ts", "m4v", "webm", "wmv", "3gp"]),
            };
            let dlg = app.dialog().file().set_title(title).add_filter(fname, exts);
            let picked: Vec<tauri_plugin_dialog::FilePath> = if multi {
                dlg.blocking_pick_files().unwrap_or_default()
            } else {
                dlg.blocking_pick_file().into_iter().collect()
            };
            let paths: Vec<String> = picked.into_iter().filter_map(file_path_to_string).collect();
            Ok(json!(paths))
        }
        "dialog:saveFile" => {
            let payload = arg_value(&args, 0);
            let src = payload.get("srcPath").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let default_name = payload.get("defaultName").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let as_folder = payload.get("asFolder").and_then(|v| v.as_bool()).unwrap_or(false);
            if src.is_empty() || !Path::new(&src).exists() {
                return Ok(json!({ "ok": false, "error": "源文件不存在" }));
            }
            let name = if default_name.is_empty() {
                Path::new(&src).file_name().and_then(|s| s.to_str()).unwrap_or("output").to_string()
            } else { default_name };
            let dst: Option<PathBuf> = if as_folder {
                app.dialog().file().set_title("选择保存目录").blocking_pick_folder()
                    .and_then(file_path_to_string).map(|d| PathBuf::from(d).join(&name))
            } else {
                app.dialog().file().set_title("保存到…").set_file_name(&name).blocking_save_file()
                    .and_then(file_path_to_string).map(PathBuf::from)
            };
            let dst = match dst {
                Some(d) => d,
                None => return Ok(json!({ "ok": false, "canceled": true })),
            };
            if let Some(parent) = dst.parent() { let _ = fs::create_dir_all(parent); }
            match fs::copy(&src, &dst) {
                Ok(_) => Ok(json!({ "ok": true, "path": dst.to_string_lossy() })),
                Err(e) => Ok(json!({ "ok": false, "error": e.to_string() })),
            }
        }

        /* ---------------- 系统打开 / 定位 ---------------- */
        "shell:showItem" => Ok(json!(reveal_in_folder(&arg_str(&args, 0)))),
        "shell:openPath" => Ok(json!(open_path(&arg_str(&args, 0)))),

        /* ---------------- 设置 ---------------- */
        "settings:get" => {
            let st = state.store.lock().unwrap();
            Ok(st.settings())
        }
        "settings:set" => {
            let patch = arg_value(&args, 0);
            let mut st = state.store.lock().unwrap();
            Ok(st.set_settings(&patch))
        }
        "settings:reset" => {
            let mut st = state.store.lock().unwrap();
            Ok(st.reset_settings())
        }

        /* ---------------- 历史 / 存储 ---------------- */
        "history:list" => {
            let st = state.store.lock().unwrap();
            Ok(st.history())
        }
        "history:remove" => {
            let mut st = state.store.lock().unwrap();
            Ok(st.remove_history(&arg_str(&args, 0)))
        }
        "history:clear" => {
            let mut st = state.store.lock().unwrap();
            Ok(json!(st.clear_history()))
        }
        "storage:stats" => {
            let st = state.store.lock().unwrap();
            Ok(st.storage_stats())
        }
        "storage:clearCache" => {
            let st = state.store.lock().unwrap();
            let (freed, removed) = st.clear_cache();
            Ok(json!({ "ok": true, "freed": freed, "removed": removed }))
        }
        "storage:clearOutputs" => {
            let mut st = state.store.lock().unwrap();
            let freed = st.clear_outputs();
            Ok(json!({ "ok": true, "freed": freed }))
        }

        /* ---------------- 最近导出 ---------------- */
        "exports:list" => {
            let mut st = state.store.lock().unwrap();
            Ok(st.prune_exports())
        }
        "exports:add" => {
            let rec = arg_value(&args, 0);
            let path = rec.get("path").and_then(|v| v.as_str()).unwrap_or("");
            let tool = rec.get("tool").and_then(|v| v.as_str()).unwrap_or("");
            let mut st = state.store.lock().unwrap();
            st.add_export(path, tool);
            Ok(st.exports())
        }
        "exports:remove" => {
            let mut st = state.store.lock().unwrap();
            Ok(st.remove_export(&arg_str(&args, 0)))
        }
        "exports:clear" => {
            let mut st = state.store.lock().unwrap();
            Ok(json!(st.clear_exports()))
        }
        "exports:reveal" => Ok(json!(reveal_in_folder(&arg_str(&args, 0)))),
        "exports:open" => {
            let err = open_path(&arg_str(&args, 0));
            Ok(json!({ "ok": err.is_empty(), "error": err }))
        }
        "exports:resume" => {
            let tmp = state.store.lock().unwrap().tmp_dir.clone();
            Ok(media::resume_list(&tmp))
        }
        "exports:dropResume" => {
            let tmp = state.store.lock().unwrap().tmp_dir.clone();
            Ok(json!(media::drop_resume(&tmp, &arg_str(&args, 0))))
        }

        /* ---------------- 下载任务 ---------------- */
        "tasks:list" => {
            let st = state.store.lock().unwrap();
            Ok(st.tasks())
        }
        "tasks:pause" => Ok(json!(download::pause(&app, &arg_str(&args, 0)))),
        "tasks:resume" => Ok(json!(download::resume(&app, &arg_str(&args, 0)))),
        "tasks:remove" => Ok(json!(download::remove(&app, &arg_str(&args, 0)))),
        "tasks:pauseAll" => Ok(json!(download::pause_all(&app))),
        "tasks:resumeAll" => Ok(json!(download::resume_all(&app))),
        "tasks:clearFinished" => Ok(json!(download::clear_finished(&app))),
        "tasks:saveAs" => {
            let id = arg_str(&args, 0);
            let file_path = {
                let st = state.store.lock().unwrap();
                let tasks = st.tasks();
                tasks.as_array().cloned().unwrap_or_default().into_iter()
                    .find(|t| t.get("id").and_then(|v| v.as_str()) == Some(id.as_str()))
                    .and_then(|t| t.get("filePath").and_then(|v| v.as_str()).map(|s| s.to_string()))
            };
            let src = match file_path {
                Some(p) if Path::new(&p).exists() => p,
                _ => return Ok(json!({ "ok": false, "error": "文件不存在" })),
            };
            let name = Path::new(&src).file_name().and_then(|s| s.to_str()).unwrap_or("output.mp4").to_string();
            let ext = Path::new(&src).extension().and_then(|s| s.to_str()).unwrap_or("mp4").to_string();
            let dst = app.dialog().file().set_title("导出到…").set_file_name(&name)
                .add_filter("媒体文件", &[ext.as_str()]).blocking_save_file().and_then(file_path_to_string);
            match dst {
                None => Ok(json!({ "ok": false, "canceled": true })),
                Some(d) => match fs::copy(&src, &d) {
                    Ok(_) => Ok(json!({ "ok": true, "path": d })),
                    Err(e) => Ok(json!({ "ok": false, "error": e.to_string() })),
                },
            }
        }

        /* ---------------- 解析 ---------------- */
        "parse:run" => {
            let text = arg_str(&args, 0);
            let settings = state.store.lock().unwrap().settings();
            let data_dir = state.store.lock().unwrap().data_dir.clone();
            let t0 = now_ms();
            let guess_link = parse::first_url(&text);
            let guess_pf = parse::detect_platform(&guess_link);
            let base_strategy = if matches!(guess_pf.as_str(), "douyin" | "xhs" | "kuaishou" | "bilibili" | "wenku") { "native" } else { "page" };
            let (outcome, fallback_used) = parse_with_fallback(&app, &text, &settings, &data_dir).await;
            let strategy = if fallback_used.is_empty() { base_strategy } else { fallback_used };
            match outcome {
                Ok(item) => {
                    let link = item.get("sourceUrl").and_then(|v| v.as_str()).map(|s| s.to_string())
                        .filter(|s| !s.is_empty()).unwrap_or_else(|| parse::first_url(&text));
                    let ms = (now_ms() - t0) as i64;
                    {
                        let pf = item.get("platform").and_then(|v| v.as_str()).unwrap_or(&guess_pf);
                        let mut st = state.store.lock().unwrap();
                        st.record_parse(pf, strategy, true, ms, "", &link);
                        if !link.is_empty() { st.add_history(&link); }
                    }
                    let _ = app.emit("parse:tip", json!({ "stage": "done" }));
                    Ok(json!({ "ok": true, "item": item }))
                }
                Err(e) => {
                    let platform = e.platform.clone();
                    let category = parse::classify_error(&e.raw);
                    let has_cookie = parse::has_cookie(&platform, &settings);
                    let can_login = parse::can_login(&platform);
                    {
                        let mut st = state.store.lock().unwrap();
                        st.record_parse(&platform, strategy, false, (now_ms() - t0) as i64, &e.raw, &guess_link);
                    }
                    let mut msg = e.msg.clone();
                    if has_cookie && (category == "需要登录" || category == "风控验证") && !msg.contains("Cookie 可能已失效") {
                        msg.push_str(" 已填写的登录 Cookie 可能已失效，可在「我的」重新登录对应平台后再试。");
                    }
                    let _ = app.emit("parse:tip", json!({ "stage": "done" }));
                    Ok(json!({
                        "ok": false, "error": msg, "raw": e.raw, "platform": platform,
                        "category": category, "hasCookie": has_cookie, "canLogin": can_login
                    }))
                }
            }
        }
        "parse:stats" => {
            let st = state.store.lock().unwrap();
            Ok(st.parse_stats_panel())
        }
        "parse:diag" => {
            let st = state.store.lock().unwrap();
            Ok(json!(st.parse_diag_lines(30)))
        }
        "parse:resetStats" => {
            let mut st = state.store.lock().unwrap();
            st.reset_parse_stats();
            Ok(json!(true))
        }
        "parse:probeUrl" => {
            let payload = arg_value(&args, 0);
            let url = payload.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let referer = payload.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let cookie = payload.get("cookie").and_then(|v| v.as_str()).unwrap_or("").to_string();
            Ok(parse::probe_url_meta(&url, &referer, http::UA_PC, &cookie).await)
        }

        /* ---------------- 下载 ---------------- */
        "dl:item" => {
            let item = arg_value(&args, 0);
            let vi = args.get(1).and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            match download::add_from_item(&app, &item, vi) {
                Ok(t) => Ok(json!({ "ok": true, "task": t })),
                Err(e) => Ok(json!({ "ok": false, "error": e })),
            }
        }
        "dl:variant" => {
            let item = arg_value(&args, 0);
            let vi = args.get(1).and_then(|v| v.as_u64()).unwrap_or(0) as usize;
            match download::add_variant(&app, &item, vi) {
                Ok(t) => Ok(json!({ "ok": true, "task": t })),
                Err(e) => Ok(json!({ "ok": false, "error": e })),
            }
        }
        "dl:images" => {
            let item = arg_value(&args, 0);
            let only: Option<Vec<usize>> = args.get(1).and_then(|v| v.as_array()).map(|arr| {
                arr.iter().filter_map(|x| x.as_u64().map(|n| n as usize)).collect()
            });
            let count = download::add_images(&app, &item, only);
            Ok(json!({ "ok": count > 0, "count": count }))
        }
        "dl:text" => {
            let item = arg_value(&args, 0);
            let kind = args.get(1).and_then(|v| v.as_str()).unwrap_or("txt").to_string();
            Ok(download::save_text(&app, &item, &kind))
        }
        "dl:collection" => {
            let payload = arg_value(&args, 0);
            let part = payload.get("part").cloned().unwrap_or(Value::Null);
            let platform = payload.get("platform").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let parent = payload.get("parent").cloned().unwrap_or(Value::Null);
            let settings = state.store.lock().unwrap().settings();
            match parse::parse_collection_part(&part, &platform, &settings).await {
                Ok(mut it) => {
                    let pt = parent.get("title").and_then(|v| v.as_str()).unwrap_or("");
                    let st = part.get("title").and_then(|v| v.as_str()).unwrap_or("");
                    if !pt.is_empty() && !st.is_empty() { it["title"] = json!(format!("{} - {}", pt, st)); }
                    if it.get("sourceUrl").and_then(|v| v.as_str()).map(|s| s.is_empty()).unwrap_or(true) {
                        it["sourceUrl"] = parent.get("sourceUrl").cloned().unwrap_or(Value::Null);
                    }
                    it["platformName"] = parent.get("platformName").cloned().unwrap_or_else(|| json!("B 站"));
                    match download::add_from_item(&app, &it, 0) {
                        Ok(t) => Ok(json!({ "ok": true, "task": t })),
                        Err(e) => Ok(json!({ "ok": false, "error": e })),
                    }
                }
                Err(e) => Ok(json!({ "ok": false, "error": e.msg })),
            }
        }
        "auth:login" => {
            let platform = arg_str(&args, 0);
            Ok(run_login_window(&app, &platform).await)
        }

        /* ---------------- 规则 / 更新（待迁移） ---------------- */
        "rules:status" => Ok(rules::status(&app)),
        "rules:check" => Ok(rules::check(&app).await),
        "update:check" => Ok(check_update(&app).await),
        "update:download" => Ok(update::download(&app, &arg_value(&args, 0)).await),
        "update:install" => {
            let payload = arg_value(&args, 0);
            let r = update::install(&app, &payload);
            if r.get("ok").and_then(|v| v.as_bool()).unwrap_or(false) {
                let h = app.clone();
                tauri::async_runtime::spawn(async move {
                    tokio::time::sleep(Duration::from_millis(1400)).await;
                    h.exit(0);
                });
            }
            Ok(r)
        }

        /* ---------------- 媒体探测 / 抽帧 / 字幕 ---------------- */
        "media:probe" => {
            let file = arg_str(&args, 0);
            Ok(ffmpeg::probe(&file).await)
        }
        "media:previewFrame" => {
            let payload = arg_value(&args, 0);
            let file = payload.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if file.is_empty() { return Ok(json!({ "ok": false, "error": "缺少视频文件" })); }
            let time_sec = payload.get("timeSec").and_then(|v| v.as_f64()).unwrap_or(0.2);
            let key = payload.get("key").and_then(|v| v.as_str()).map(|s| s.to_string()).unwrap_or_else(|| format!("x{}", now_ms()));
            let transfer = payload.get("transfer").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let thumbs_dir = {
                let st = state.store.lock().unwrap();
                st.tmp_dir.join("thumbs")
            };
            let _ = fs::create_dir_all(&thumbs_dir);
            let out = thumbs_dir.join(format!("sp_{}.jpg", key));
            let out_s = out.to_string_lossy().to_string();
            let ok = ffmpeg::preview_frame(&file, time_sec, &out_s, &transfer).await;
            if ok { Ok(json!({ "ok": true, "path": out_s })) } else { Ok(json!({ "ok": false })) }
        }
        "media:thumb" => {
            let file = arg_str(&args, 0);
            let time_sec = args.get(1).and_then(|v| v.as_f64()).unwrap_or(0.1);
            let key = args.get(2).and_then(|v| v.as_str()).map(|s| s.to_string()).unwrap_or_else(|| format!("x{}", now_ms()));
            let thumbs_dir = {
                let st = state.store.lock().unwrap();
                st.tmp_dir.join("thumbs")
            };
            let _ = fs::create_dir_all(&thumbs_dir);
            let out = thumbs_dir.join(format!("th_{}.jpg", key));
            let out_s = out.to_string_lossy().to_string();
            let ok = ffmpeg::frame(&file, time_sec, &out_s).await;
            if ok { Ok(json!({ "ok": true, "path": out_s })) } else { Ok(json!({ "ok": false })) }
        }
        "media:saveFrame" => {
            let payload = arg_value(&args, 0);
            let file = payload.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if file.is_empty() { return Ok(json!({ "ok": false, "error": "缺少视频文件" })); }
            let time_sec = payload.get("timeSec").and_then(|v| v.as_f64()).unwrap_or(0.0);
            let raw_name = payload.get("name").and_then(|v| v.as_str()).map(|s| s.to_string())
                .unwrap_or_else(|| format!("{}_帧", Path::new(&file).file_stem().and_then(|s| s.to_str()).unwrap_or("video")));
            let safe = clean_name_for_api(&raw_name);
            let out = {
                let st = state.store.lock().unwrap();
                st.tmp_dir.join(format!("frame_{}.png", now_ms()))
            };
            let out_s = out.to_string_lossy().to_string();
            let r = ffmpeg::frame_full(&file, time_sec, &out_s).await;
            if !r.ok { return Ok(json!({ "ok": false, "error": if r.error.is_empty() { "导出失败".into() } else { r.error } })); }
            Ok(json!({ "ok": true, "path": out_s, "name": format!("{}.png", safe) }))
        }
        "media:parseSub" => {
            let file = arg_str(&args, 0);
            let cues = ffmpeg::parse_subtitle_file(&file);
            let ok = !cues.is_empty();
            Ok(json!({ "ok": ok, "cues": cues, "error": if ok { "" } else { "字幕文件没有解析到条目，请确认是 SRT / ASS / VTT" } }))
        }
        "subtitle:save" => {
            let payload = arg_value(&args, 0);
            let format = if payload.get("format").and_then(|v| v.as_str()).unwrap_or("srt").to_lowercase() == "ass" { "ass" } else { "srt" };
            let raw_cues = payload.get("cues").and_then(|v| v.as_array()).cloned().unwrap_or_default();
            let mut cues: Vec<Cue> = Vec::new();
            for c in raw_cues {
                let t0 = c.get("t0Ms").and_then(|v| v.as_f64()).map(|x| x.round() as i64).unwrap_or(-1);
                let t1 = c.get("t1Ms").and_then(|v| v.as_f64()).map(|x| x.round() as i64).unwrap_or(-1);
                let text: String = c.get("text").and_then(|v| v.as_str()).unwrap_or("").replace('\r', "").trim().chars().take(4000).collect();
                if t0 < 0 || t1 <= t0 || text.is_empty() { continue; }
                cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
                if cues.len() >= 2000 { break; }
            }
            if cues.is_empty() { return Ok(json!({ "ok": false, "error": "没有可导出的字幕条目" })); }
            let raw_name = payload.get("name").and_then(|v| v.as_str()).unwrap_or("字幕");
            let base = clean_name_for_api(raw_name);
            let default_name = format!("{}.{}", base, format);
            let dlg = app.dialog().file().set_title("导出字幕").set_file_name(&default_name)
                .add_filter(if format == "ass" { "ASS 字幕" } else { "SRT 字幕" }, &[format]);
            let dst = match dlg.blocking_save_file().and_then(file_path_to_string) {
                Some(p) => p,
                None => return Ok(json!({ "ok": false, "canceled": true })),
            };
            let content = if format == "ass" {
                let fs_size = payload.get("fontSize").and_then(|v| v.as_f64()).map(|v| v.round() as i64).unwrap_or(24);
                let ratio = payload.get("posRatio").and_then(|v| v.as_f64());
                ffmpeg::build_ass(&cues, 1920, 1080, fs_size, ratio, None)
            } else {
                ffmpeg::serialize_srt(&cues)
            };
            if let Some(parent) = Path::new(&dst).parent() { let _ = fs::create_dir_all(parent); }
            match fs::write(&dst, content) {
                Ok(_) => Ok(json!({ "ok": true, "path": dst })),
                Err(e) => Ok(json!({ "ok": false, "error": e.to_string() })),
            }
        }

        /* ---------------- 媒体任务（Rust ffmpeg 工具链） ---------------- */
        "media:run" => {
            let payload = arg_value(&args, 0);
            let tool = payload.get("tool").and_then(|v| v.as_str()).unwrap_or("").to_string();
            let (out_dir, tmp_dir) = {
                let st = state.store.lock().unwrap();
                (st.output_dir.clone(), st.tmp_dir.clone())
            };
            let r = media::run_tool(&app, &state.jobs, &out_dir, &tmp_dir, &payload).await;
            if r.get("ok").and_then(|v| v.as_bool()).unwrap_or(false) {
                if let Some(p) = r.get("path").and_then(|v| v.as_str()) {
                    let mut st = state.store.lock().unwrap();
                    st.add_export(p, &tool);
                }
            }
            Ok(r)
        }
        "job:cancel" => {
            let id = arg_str(&args, 0);
            state.jobs.cancel(&id);
            Ok(json!(true))
        }

        "window:setTheme" => {
            let t = arg_str(&args, 0);
            if let Some(w) = app.get_webview_window("main") {
                let theme = if t == "dark" { Some(tauri::Theme::Dark) } else if t == "light" { Some(tauri::Theme::Light) } else { None };
                let _ = w.set_theme(theme);
            }
            Ok(json!(true))
        }

        /* ---------------- 桌面系统集成：任务栏/Dock 进度、通知、注意提醒 ---------------- */
        "window:setProgress" => {
            let p = arg_value(&args, 0);
            let status = match p.get("status").and_then(|v| v.as_str()).unwrap_or("none") {
                "normal" => ProgressBarStatus::Normal,
                "indeterminate" => ProgressBarStatus::Indeterminate,
                "paused" => ProgressBarStatus::Paused,
                "error" => ProgressBarStatus::Error,
                _ => ProgressBarStatus::None,
            };
            let progress = p.get("value").and_then(|v| v.as_f64()).map(|v| v.clamp(0.0, 100.0) as u64);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.set_progress_bar(ProgressBarState { status: Some(status), progress });
            }
            Ok(json!(true))
        }
        "window:attention" => {
            let on = args.first().and_then(|v| v.as_bool()).unwrap_or(false);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.request_user_attention(if on { Some(UserAttentionType::Informational) } else { None });
            }
            Ok(json!(true))
        }
        "notify:send" => {
            let p = arg_value(&args, 0);
            let title = p.get("title").and_then(|v| v.as_str()).unwrap_or("映刻").to_string();
            let body = p.get("body").and_then(|v| v.as_str()).unwrap_or("").to_string();
            match app.notification().builder().title(title).body(body).show() {
                Ok(_) => Ok(json!({ "ok": true })),
                Err(e) => Ok(json!({ "ok": false, "error": e.to_string() })),
            }
        }

        other => Err(format!("未知调用: {}", other)),
    }
}



fn login_cfg(platform: &str) -> Option<(&'static str, &'static str, &'static str, &'static str)> {
    // (登录地址, cookie 域名后缀, settings 字段, 平台名)
    match platform {
        "bilibili" => Some(("https://passport.bilibili.com/login", "bilibili.com", "cookieBilibili", "B站")),
        "douyin" => Some(("https://www.douyin.com/", "douyin.com", "cookieDouyin", "抖音")),
        "xhs" => Some(("https://www.xiaohongshu.com/", "xiaohongshu.com", "cookieXhs", "小红书")),
        "kuaishou" => Some(("https://www.kuaishou.com/", "kuaishou.com", "cookieKuaishou", "快手")),
        "weibo" => Some(("https://m.weibo.cn/", "weibo.cn", "cookieWeibo", "微博")),
        "xigua" => Some(("https://www.ixigua.com/", "ixigua.com", "cookieXigua", "西瓜视频")),
        "youtube" => Some(("https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F", "youtube.com", "cookieYoutube", "YouTube")),
        "wenku" => Some(("https://wenku.baidu.com/", "baidu.com", "cookieBaidu", "百度文库")),
        _ => None,
    }
}

fn cookie_domain_match(cookie_domain: &str, want: &str) -> bool {
    let d = cookie_domain.trim_start_matches('.').to_lowercase();
    let w = want.trim_start_matches('.').to_lowercase();
    if d.is_empty() { return false; }
    d == w || d.ends_with(&format!(".{}", w))
}

fn collect_cookie_header(list: Vec<tauri::webview::Cookie<'static>>, domain: &str) -> Result<String, String> {
    let mut parts: Vec<String> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    for c in list {
        let cd = c.domain().unwrap_or("");
        if !cookie_domain_match(cd, domain) { continue; }
        let name = c.name().to_string();
        if name.is_empty() || seen.contains(&name) { continue; }
        seen.push(name.clone());
        parts.push(format!("{}={}", name, c.value()));
    }
    if parts.is_empty() {
        return Err("未获取到登录 Cookie，请登录成功后再关闭窗口".into());
    }
    Ok(parts.join("; "))
}

/// 打开平台官方登录页的 Tauri 窗口；用户关闭窗口时读取该 webview 中对应域名的 Cookie。
async fn run_login_window(app: &AppHandle, platform: &str) -> Value {
    let Some((url_s, domain, key, zh)) = login_cfg(platform) else {
        return json!({ "ok": false, "error": "不支持该平台" });
    };
    let label = format!("login-{}", platform);
    if let Some(old) = app.get_webview_window(&label) {
        let _ = old.destroy();
    }
    let url = match tauri::Url::parse(url_s) {
        Ok(u) => u,
        Err(e) => return json!({ "ok": false, "error": format!("登录地址无效: {}", e) }),
    };
    let (tx, rx) = std::sync::mpsc::channel::<Result<String, String>>();
    let win = match WebviewWindowBuilder::new(app, &label, WebviewUrl::External(url))
        .title(format!("映刻 · {}登录", zh))
        .inner_size(1080.0, 760.0)
        .center()
        .resizable(true)
        .user_agent(http::UA_PC)
        .build()
    {
        Ok(w) => w,
        Err(e) => return json!({ "ok": false, "error": format!("打开登录窗口失败: {}", e) }),
    };
    let tx_slot: Arc<Mutex<Option<std::sync::mpsc::Sender<Result<String, String>>>>> = Arc::new(Mutex::new(Some(tx)));
    let win_c = win.clone();
    win.on_window_event(move |ev| {
        if let tauri::WindowEvent::CloseRequested { api, .. } = ev {
            api.prevent_close();
            let taken = tx_slot.lock().ok().and_then(|mut g| g.take());
            if let Some(tx) = taken {
                let w = win_c.clone();
                let dom = domain.to_string();
                tauri::async_runtime::spawn(async move {
                    let w2 = w.clone();
                    let res = tauri::async_runtime::spawn_blocking(move || {
                        let list = w2.cookies().map_err(|e| format!("读取 Cookie 失败: {}", e))?;
                        collect_cookie_header(list, &dom)
                    }).await.unwrap_or_else(|e| Err(format!("读取 Cookie 失败: {}", e)));
                    let _ = w.destroy();
                    let _ = tx.send(res);
                });
            }
        }
    });
    // 等待窗口关闭或超时（不阻塞界面线程）
    let res = tauri::async_runtime::spawn_blocking(move || {
        rx.recv_timeout(Duration::from_secs(300)).unwrap_or_else(|_| Err("登录超时，请重新打开登录窗口".into()))
    }).await.unwrap_or_else(|e| Err(e.to_string()));
    match res {
        Ok(ck) if ck.len() >= 4 => {
            let patch = json!({ key: ck });
            {
                let st = app.state::<AppState>();
                let mut g = st.inner().store.lock().unwrap();
                g.set_settings(&patch);
            }
            json!({ "ok": true, "cookie": ck })
        }
        Ok(_) => json!({ "ok": false, "error": "未获取到有效 Cookie，请登录成功后再关闭窗口" }),
        Err(msg) => {
            // 超时：关闭仍在打开的登录窗口
            if let Some(w) = app.get_webview_window(&label) { let _ = w.destroy(); }
            json!({ "ok": false, "error": msg })
        }
    }
}

fn ver_parts(v: &str) -> Vec<i64> {
    v.trim().trim_start_matches('v').trim_start_matches('V')
        .split(|c: char| !c.is_ascii_digit()).filter(|x| !x.is_empty())
        .filter_map(|x| x.parse::<i64>().ok()).collect()
}

fn ver_cmp(a: &str, b: &str) -> i32 {
    let (a, b) = (ver_parts(a), ver_parts(b));
    for i in 0..3 {
        let x = *a.get(i).unwrap_or(&0);
        let y = *b.get(i).unwrap_or(&0);
        if x > y { return 1; }
        if x < y { return -1; }
    }
    0
}

async fn check_update(app: &AppHandle) -> Value {
    let current = app.package_info().version.to_string();
    let sources = [
        ("AtomGit", "https://api.atomgit.com/api/v5/repos/ZhangMC666/yingke/raw/latest.json?ref=main"),
        ("GitHub", "https://raw.githubusercontent.com/meng587/yingke/main/latest.json"),
    ];
    let mut errors: Vec<String> = Vec::new();
    let mut manifest: Option<Value> = None;
    let mut source = "";
    for (name, url) in sources {
        let r = http::get_text(url, "yingke-updater/1.0", "", "", 8000).await;
        if !r.ok || !r.body.trim_start().starts_with('{') {
            errors.push(format!("{}: HTTP {}", name, if r.code == 0 { "err".to_string() } else { r.code.to_string() }));
            continue;
        }
        match serde_json::from_str::<Value>(&r.body) {
            Ok(v) if v.get("version").and_then(|x| x.as_str()).map(|s| !s.is_empty()).unwrap_or(false)
                && v.get("assets").map(|x| x.is_object()).unwrap_or(false) => {
                manifest = Some(v);
                source = name;
                break;
            }
            Ok(_) => errors.push(format!("{}: 更新清单格式无效", name)),
            Err(e) => errors.push(format!("{}: {}", name, e)),
        }
    }
    let Some(m) = manifest else {
        return json!({ "ok": false, "error": format!("无法获取更新信息（{}）", errors.join("；")), "currentVersion": current });
    };
    let latest = m.get("version").and_then(|v| v.as_str()).unwrap_or("0").to_string();
    let min_ver = m.get("minVersion").or_else(|| m.get("min_version")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let notes = m.get("notes").or_else(|| m.get("body")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let platform = if cfg!(target_os = "macos") { "darwin" } else if cfg!(windows) { "win32" } else { "linux" };
    let arch = if cfg!(target_arch = "aarch64") { "arm64" } else if cfg!(target_arch = "x86_64") { "x64" } else { "other" };
    let asset = m.get("assets").and_then(|a| {
        if let Some(obj) = a.as_object() {
            obj.get(&format!("{}-{}", platform, arch)).or_else(|| obj.get(platform)).cloned()
        } else if let Some(arr) = a.as_array() {
            arr.iter().find(|x| {
                x.get("platform").and_then(|v| v.as_str()).map(|p| p == platform).unwrap_or(true)
                    && x.get("arch").and_then(|v| v.as_str()).map(|p| p == arch).unwrap_or(true)
            }).cloned()
        } else { None }
    });
    let has_update = ver_cmp(&latest, &current) > 0;
    let required = !min_ver.is_empty() && ver_cmp(&current, &min_ver) < 0;
    let mut out = json!({
        "ok": true, "current": current, "currentVersion": current, "latest": latest,
        "minVersion": min_ver, "required": required, "hasUpdate": has_update || required,
        "notes": notes, "source": source, "asset": asset
    });
    if (has_update || required) && out.get("asset").map(|a| a.is_null()).unwrap_or(true) {
        out["ok"] = json!(false);
        out["error"] = json!(format!("新版本暂未提供适配当前系统的安装包（{}-{}）", platform, arch));
    }
    out
}


fn setup_chinese_menu(app: &tauri::AppHandle) -> tauri::Result<()> {
    use tauri::menu::{Menu, MenuItem, PredefinedMenuItem as P, Submenu};

    let open_video = MenuItem::with_id(app, "file.openVideo", "打开本地视频剪辑…", true, Some("CmdOrCtrl+O"))?;
    let open_dl = MenuItem::with_id(app, "file.openDownloads", "打开下载目录", true, None::<&str>)?;
    let open_out = MenuItem::with_id(app, "file.openOutputs", "打开输出目录", true, None::<&str>)?;
    let check_update = MenuItem::with_id(app, "help.checkUpdate", "检查更新…", true, None::<&str>)?;
    let check_rules = MenuItem::with_id(app, "help.checkRules", "更新解析规则", true, None::<&str>)?;
    let help_about = MenuItem::with_id(app, "help.about", "关于映刻", true, None::<&str>)?;
    let page_parse = MenuItem::with_id(app, "page.parse", "解析下载", true, Some("CmdOrCtrl+1"))?;
    let page_tasks = MenuItem::with_id(app, "page.tasks", "下载任务", true, Some("CmdOrCtrl+2"))?;
    let page_tools = MenuItem::with_id(app, "page.tools", "影音工具", true, Some("CmdOrCtrl+3"))?;
    let page_mine = MenuItem::with_id(app, "page.mine", "我的", true, Some("CmdOrCtrl+4"))?;
    let fullscreen = MenuItem::with_id(app, "view.fullscreen", "切换全屏", true, Some("F11"))?;

    #[cfg(target_os = "macos")]
    let app_settings = MenuItem::with_id(app, "app.settings", "设置…", true, Some("CmdOrCtrl+,"))?;

    #[cfg(target_os = "macos")]
    let app_menu = Submenu::with_items(app, "映刻", true, &[
        &P::about(app, Some("关于映刻"), None)?,
        &P::separator(app)?,
        &app_settings,
        &P::separator(app)?,
        &P::hide(app, Some("隐藏映刻"))?,
        &P::hide_others(app, Some("隐藏其他"))?,
        &P::show_all(app, Some("全部显示"))?,
        &P::separator(app)?,
        &P::quit(app, Some("退出映刻"))?,
    ])?;

    #[cfg(target_os = "macos")]
    let file_menu = Submenu::with_items(app, "文件", true, &[
        &open_video,
        &P::separator(app)?,
        &open_dl,
        &open_out,
        &P::separator(app)?,
        &P::close_window(app, Some("关闭窗口"))?,
    ])?;
    #[cfg(not(target_os = "macos"))]
    let file_menu = Submenu::with_items(app, "文件", true, &[
        &open_video,
        &P::separator(app)?,
        &open_dl,
        &open_out,
        &P::separator(app)?,
        &P::quit(app, Some("退出映刻"))?,
    ])?;

    let edit_menu = Submenu::with_items(app, "编辑", true, &[
        &P::undo(app, Some("撤销"))?,
        &P::redo(app, Some("重做"))?,
        &P::separator(app)?,
        &P::cut(app, Some("剪切"))?,
        &P::copy(app, Some("复制"))?,
        &P::paste(app, Some("粘贴"))?,
        &P::select_all(app, Some("全选"))?,
    ])?;

    let view_menu = Submenu::with_items(app, "显示", true, &[
        &page_parse,
        &page_tasks,
        &page_tools,
        &page_mine,
        &P::separator(app)?,
        &fullscreen,
    ])?;

    #[cfg(target_os = "macos")]
    let window_menu = Submenu::with_items(app, "窗口", true, &[
        &P::minimize(app, Some("最小化"))?,
        &P::maximize(app, Some("缩放"))?,
    ])?;

    #[cfg(target_os = "macos")]
    let help_menu = Submenu::with_items(app, "帮助", true, &[
        &check_update,
        &check_rules,
    ])?;
    #[cfg(not(target_os = "macos"))]
    let help_menu = Submenu::with_items(app, "帮助", true, &[
        &check_update,
        &check_rules,
        &P::separator(app)?,
        &help_about,
    ])?;

    #[cfg(target_os = "macos")]
    let menu = Menu::with_items(app, &[&app_menu, &file_menu, &edit_menu, &view_menu, &window_menu, &help_menu])?;
    #[cfg(not(target_os = "macos"))]
    let menu = Menu::with_items(app, &[&file_menu, &edit_menu, &view_menu, &help_menu])?;
    app.set_menu(menu)?;
    Ok(())
}

#[derive(Clone, Copy)]
struct WorkArea { x: i32, y: i32, w: u32, h: u32, scale: f64 }

fn monitor_work_area(m: &tauri::Monitor) -> WorkArea {
    let wa = m.work_area();
    WorkArea { x: wa.position.x, y: wa.position.y, w: wa.size.width, h: wa.size.height, scale: m.scale_factor() }
}

fn available_work_areas(win: &WebviewWindow) -> Vec<WorkArea> {
    let mut out: Vec<WorkArea> = win.available_monitors().unwrap_or_default().iter()
        .map(monitor_work_area)
        .filter(|a| a.w > 0 && a.h > 0)
        .collect();
    if out.is_empty() {
        if let Ok(Some(m)) = win.primary_monitor() {
            let a = monitor_work_area(&m);
            if a.w > 0 && a.h > 0 { out.push(a); }
        }
    }
    out
}

fn overlap_area(a: (i32, i32, u32, u32), b: (i32, i32, u32, u32)) -> u64 {
    let ax2 = a.0 as i64 + a.2 as i64;
    let ay2 = a.1 as i64 + a.3 as i64;
    let bx2 = b.0 as i64 + b.2 as i64;
    let by2 = b.1 as i64 + b.3 as i64;
    let ox = (ax2.min(bx2) - (a.0 as i64).max(b.0 as i64)).max(0) as u64;
    let oy = (ay2.min(by2) - (a.1 as i64).max(b.1 as i64)).max(0) as u64;
    ox * oy
}

/// 恢复上次窗口位置尺寸；首次启动或记录失效时按当前显示器工作区自动适配并居中
fn restore_or_fit_window(win: &WebviewWindow, saved: &Value) {
    let areas = available_work_areas(win);
    if areas.is_empty() { return; }
    let sw = saved.get("w").and_then(|v| v.as_u64()).unwrap_or(0);
    let sh = saved.get("h").and_then(|v| v.as_u64()).unwrap_or(0);
    if sw >= 480 && sh >= 360 {
        let sx = saved.get("x").and_then(|v| v.as_i64()).unwrap_or(0);
        let sy = saved.get("y").and_then(|v| v.as_i64()).unwrap_or(0);
        let saved_rect = (sx.clamp(i32::MIN as i64, i32::MAX as i64) as i32, sy.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
                           sw.min(u32::MAX as u64) as u32, sh.min(u32::MAX as u64) as u32);
        let best = *areas.iter().max_by_key(|a| overlap_area(saved_rect, (a.x, a.y, a.w, a.h))).unwrap();
        if overlap_area(saved_rect, (best.x, best.y, best.w, best.h)) >= 80_000 {
            let w = (sw.min(best.w as u64) as u32).max(320);
            let h = (sh.min(best.h as u64) as u32).max(240);
            let min_x = best.x as i64;
            let max_x = (best.x as i64 + best.w as i64 - w as i64).max(min_x);
            let min_y = best.y as i64;
            let max_y = (best.y as i64 + best.h as i64 - h as i64).max(min_y);
            let x = sx.clamp(min_x, max_x) as i32;
            let y = sy.clamp(min_y, max_y) as i32;
            let _ = win.set_size(PhysicalSize::new(w, h));
            let _ = win.set_position(PhysicalPosition::new(x, y));
            if saved.get("maximized").and_then(|v| v.as_bool()).unwrap_or(false) {
                let _ = win.maximize();
            }
            return;
        }
    }
    let area = win.primary_monitor().ok().flatten().map(|m| monitor_work_area(&m)).unwrap_or(areas[0]);
    let scale = area.scale.max(1.0);
    let lw = area.w as f64 / scale;
    let lh = area.h as f64 / scale;
    let target_w = 1400.0_f64.min((lw * 0.94).max(1180.0_f64.min(lw)));
    let target_h = 900.0_f64.min((lh * 0.88).max(720.0_f64.min(lh)));
    let _ = win.set_size(LogicalSize::new(target_w, target_h));
    let _ = win.center();
}

static LAST_WINDOW_SAVE: Mutex<Option<std::time::Instant>> = Mutex::new(None);

fn save_window_state(app: &AppHandle, force: bool) {
    if !force {
        if let Ok(mut g) = LAST_WINDOW_SAVE.lock() {
            if let Some(t) = *g {
                if t.elapsed() < Duration::from_millis(500) { return; }
            }
            *g = Some(std::time::Instant::now());
        }
    }
    let Some(win) = app.get_webview_window("main") else { return; };
    if win.is_minimized().unwrap_or(false) { return; }
    let maximized = win.is_maximized().unwrap_or(false);
    let state = app.state::<AppState>();
    let Ok(mut st) = state.store.lock() else { return; };
    if maximized {
        let mut cur = st.window_state();
        if !cur.is_object() { cur = json!({}); }
        cur["maximized"] = json!(true);
        let have_bounds = cur.get("w").and_then(|v| v.as_u64()).unwrap_or(0) >= 200
            && cur.get("h").and_then(|v| v.as_u64()).unwrap_or(0) >= 150;
        if !have_bounds {
            if let (Ok(p), Ok(s)) = (win.outer_position(), win.outer_size()) {
                cur["x"] = json!(p.x); cur["y"] = json!(p.y);
                cur["w"] = json!(s.width); cur["h"] = json!(s.height);
            }
        }
        st.set_window_state(cur);
    } else if let (Ok(p), Ok(s)) = (win.outer_position(), win.outer_size()) {
        if s.width >= 200 && s.height >= 150 {
            st.set_window_state(json!({"x": p.x, "y": p.y, "w": s.width, "h": s.height, "maximized": false}));
        }
    }
}

fn attach_drop_handler(win: &WebviewWindow, app: AppHandle) {
    // Tauri 默认接管系统拖放（HTML5 File.path 不可用），把落下的真实路径转成事件交给前端
    win.on_window_event(move |event| {
        match event {
            tauri::WindowEvent::DragDrop(tauri::DragDropEvent::Drop { paths, .. }) => {
                let list: Vec<String> = paths.iter().map(|p| p.to_string_lossy().to_string()).collect();
                let _ = app.emit("yk:drop", list);
            }
            tauri::WindowEvent::Moved(_) | tauri::WindowEvent::Resized(_) => save_window_state(&app, false),
            tauri::WindowEvent::CloseRequested { .. } => save_window_state(&app, true),
            tauri::WindowEvent::Focused(true) => {
                if let Some(w) = app.get_webview_window("main") {
                    let _ = w.request_user_attention(None);
                }
            }
            _ => {}
        }
    });
}

#[cfg(target_os = "macos")]
fn reopen_main_window(app: &AppHandle) {
    let cfg = match app.config().app.windows.first().cloned() { Some(c) => c, None => return };
    match WebviewWindowBuilder::from_config(app, &cfg).and_then(|b| b.build()) {
        Ok(win) => {
            let saved = app.state::<AppState>().store.lock().map(|s| s.window_state()).unwrap_or(Value::Null);
            restore_or_fit_window(&win, &saved);
            attach_drop_handler(&win, app.clone());
        }
        Err(e) => eprintln!("reopen main window failed: {e}"),
    }
}

fn main() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _argv, _cwd| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_notification::init())
        .setup(|app| {
            let handle = app.handle().clone();
            let store = Store::init(&handle);
            app.manage(AppState { store: Mutex::new(store), jobs: Jobs::default(), downloads: download::Downloads::default(), rules: rules::RulesState::default() });
            download::start_runner(handle.clone());
            let _ = setup_chinese_menu(&handle);
            app.on_menu_event(|app, event| {
                let id = event.id().as_ref();
                if id == "view.fullscreen" {
                    if let Some(w) = app.get_webview_window("main") {
                        let cur = w.is_fullscreen().unwrap_or(false);
                        let _ = w.set_fullscreen(!cur);
                    }
                } else if id.starts_with("page.") || id.starts_with("file.") || id.starts_with("help.") || id == "app.settings" {
                    let _ = app.emit("yk:menu", id);
                }
            });
            let saved_window = app.state::<AppState>().store.lock().map(|s| s.window_state()).unwrap_or(Value::Null);
            if let Some(win) = app.get_webview_window("main") {
                restore_or_fit_window(&win, &saved_window);
                attach_drop_handler(&win, handle.clone());
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![api_invoke])
        .build(tauri::generate_context!())
        .expect("error while building tauri application");
    app.run(|app_handle, event| {
        if let tauri::RunEvent::ExitRequested { .. } = &event {
            save_window_state(app_handle, true);
        }
        match event {
        // macOS 惯例：关闭窗口后留在 Dock，点击图标（Reopen）再重建主窗口
        tauri::RunEvent::ExitRequested { api, code, .. } => {
            #[cfg(target_os = "macos")]
            if code.is_none() {
                api.prevent_exit();
            }
            #[cfg(not(target_os = "macos"))]
            let _ = (api, code);
        }
        #[cfg(target_os = "macos")]
        tauri::RunEvent::Reopen { has_visible_windows, .. } => {
            if !has_visible_windows && app_handle.get_webview_window("main").is_none() {
                reopen_main_window(app_handle);
            }
        }
        _ => {}
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_comparison_handles_prefix_and_missing_parts() {
        assert_eq!(ver_parts("v1.2.3-beta"), vec![1, 2, 3]);
        assert_eq!(ver_cmp("v1.0.28", "1.0.28"), 0);
        assert_eq!(ver_cmp("1.0.28", "1.0.29"), -1);
        assert_eq!(ver_cmp("1.0.28", "1.0.27"), 1);
        assert_eq!(ver_cmp("1.2", "1.10"), -1);
        assert_eq!(ver_cmp("1.0.28", "1.0.28.5"), 0);
    }

    #[test]
    fn cookie_domain_match_requires_domain_boundary() {
        assert!(cookie_domain_match(".bilibili.com", "bilibili.com"));
        assert!(cookie_domain_match("passport.bilibili.com", "bilibili.com"));
        assert!(cookie_domain_match("BILIBILI.COM", "bilibili.com"));
        assert!(!cookie_domain_match("evilbilibili.com", "bilibili.com"));
        assert!(!cookie_domain_match("bilibili.com.cn", "bilibili.com"));
        assert!(!cookie_domain_match("", "bilibili.com"));
    }

    #[test]
    fn arg_helpers_are_bounds_safe() {
        let args = vec![json!("abc"), json!(5)];
        assert_eq!(arg_str(&args, 0), "abc");
        assert_eq!(arg_str(&args, 1), "");
        assert_eq!(arg_str(&args, 9), "");
        assert_eq!(arg_value(&args, 1), json!(5));
        assert_eq!(arg_value(&args, 9), Value::Null);
    }

    #[test]
    fn overlap_area_handles_partial_and_disjoint_rects() {
        assert_eq!(overlap_area((0, 0, 100, 100), (50, 50, 100, 100)), 2500);
        assert_eq!(overlap_area((0, 0, 100, 100), (100, 0, 100, 100)), 0);
        assert_eq!(overlap_area((0, 0, 100, 100), (10, 10, 20, 20)), 400);
        assert_eq!(overlap_area((0, 0, 100, 100), (200, 200, 50, 50)), 0);
    }

    #[test]
    fn login_configs_and_platform_name_are_defined() {
        for k in ["bilibili", "douyin", "xhs", "kuaishou", "weibo", "xigua", "youtube", "wenku"] {
            let cfg = login_cfg(k).expect("supported login platform");
            assert!(cfg.0.starts_with("https://"));
            assert!(!cfg.1.is_empty());
            assert!(cfg.2.starts_with("cookie"));
        }
        assert!(login_cfg("generic").is_none());
        assert!(!platform_name().is_empty());
    }
}
