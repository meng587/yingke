// 应用、剪贴板、文件对话框、系统打开、窗口集成、通知与在线更新。
use std::fs;
use std::path::PathBuf;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::window::{ProgressBarState, ProgressBarStatus};
use tauri::{AppHandle, Manager, State, UserAttentionType};
use tauri_plugin_clipboard_manager::ClipboardExt;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_notification::NotificationExt;

use crate::ipc::validate;
use crate::ipc::{NotifyResult, SaveFileResult};
use crate::{file_path_to_string, open_path, platform_name, reveal_in_folder, AppState};

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AppInfo {
    pub version: String,
    pub name: &'static str,
    pub platform: &'static str,
    pub is_packaged: bool,
    pub just_updated: bool,
    pub download_dir: String,
    pub output_dir: String,
}

#[tauri::command]
pub async fn ipc_app_info(app: AppHandle, state: State<'_, AppState>) -> Result<AppInfo, String> {
    let (download_dir, output_dir) = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        (
            st.download_dir.to_string_lossy().to_string(),
            st.output_dir.to_string_lossy().to_string(),
        )
    };
    Ok(AppInfo {
        version: app.package_info().version.to_string(),
        name: "映刻",
        platform: platform_name(),
        is_packaged: !cfg!(debug_assertions),
        just_updated: std::env::args().any(|a| a == "--updated"),
        download_dir,
        output_dir,
    })
}

#[tauri::command]
pub async fn ipc_clip_read(app: AppHandle) -> Result<String, String> {
    Ok(app.clipboard().read_text().unwrap_or_default())
}

#[tauri::command]
pub async fn ipc_clip_write(app: AppHandle, text: String) -> Result<bool, String> {
    app.clipboard().write_text(text).map_err(|e| e.to_string())?;
    Ok(true)
}

#[derive(Debug, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct DialogPickOpts {
    pub kind: String,
    pub title: String,
    pub multi: bool,
}

impl Default for DialogPickOpts {
    fn default() -> Self {
        Self { kind: "video".into(), title: "选择文件".into(), multi: false }
    }
}

#[tauri::command]
pub async fn ipc_dialog_pick(
    app: AppHandle,
    opts: DialogPickOpts,
) -> Result<Vec<String>, String> {
    let (fname, exts): (&str, &[&str]) = match opts.kind.as_str() {
        "audio" => ("音频文件", &["mp3", "m4a", "aac", "wav", "flac", "ogg"]),
        "subtitle" => ("字幕文件", &["srt", "ass", "ssa", "vtt"]),
        "image" => ("图片文件", &["jpg", "jpeg", "png", "webp", "bmp"]),
        _ => ("视频文件", &["mp4", "mov", "mkv", "avi", "flv", "ts", "m4v", "webm", "wmv", "3gp"]),
    };
    let dlg = app.dialog().file().set_title(&opts.title).add_filter(fname, exts);
    let picked: Vec<tauri_plugin_dialog::FilePath> = if opts.multi {
        dlg.blocking_pick_files().unwrap_or_default()
    } else {
        dlg.blocking_pick_file().into_iter().collect()
    };
    Ok(picked.into_iter().filter_map(file_path_to_string).collect())
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct SaveFileOpts {
    pub src_path: String,
    pub default_name: String,
    pub as_folder: bool,
}

#[tauri::command]
pub async fn ipc_dialog_save_file(
    app: AppHandle,
    opts: SaveFileOpts,
) -> Result<SaveFileResult, String> {
    let src = match validate::existing_file(&opts.src_path, "源文件不存在") {
        Ok(p) => p,
        Err(e) => return Ok(SaveFileResult::error(e)),
    };
    let fallback = src
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("output")
        .to_string();
    let name = validate::suggested_name(&opts.default_name, &fallback);
    let dst: Option<PathBuf> = if opts.as_folder {
        app.dialog()
            .file()
            .set_title("选择保存目录")
            .blocking_pick_folder()
            .and_then(file_path_to_string)
            .map(|d| PathBuf::from(d).join(&name))
    } else {
        app.dialog()
            .file()
            .set_title("保存到…")
            .set_file_name(&name)
            .blocking_save_file()
            .and_then(file_path_to_string)
            .map(PathBuf::from)
    };
    let Some(dst) = dst else {
        return Ok(SaveFileResult::canceled());
    };
    if let Some(parent) = dst.parent() {
        let _ = fs::create_dir_all(parent);
    }
    match fs::copy(&src, &dst) {
        Ok(_) => Ok(SaveFileResult::saved(dst.to_string_lossy().to_string())),
        Err(e) => Ok(SaveFileResult::error(e.to_string())),
    }
}

#[tauri::command]
pub async fn ipc_shell_show_item(path: String) -> Result<bool, String> {
    if !validate::is_existing_path(&path) {
        return Ok(false);
    }
    Ok(reveal_in_folder(path.trim()))
}

#[tauri::command]
pub async fn ipc_shell_open_path(path: String) -> Result<String, String> {
    if !validate::is_existing_path(&path) {
        return Ok("文件不存在".into());
    }
    Ok(open_path(path.trim()))
}

#[tauri::command]
pub async fn ipc_window_set_theme(app: AppHandle, theme: String) -> Result<bool, String> {
    let theme = match theme.as_str() {
        "dark" => Some(tauri::Theme::Dark),
        "light" => Some(tauri::Theme::Light),
        _ => None,
    };
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_theme(theme);
    }
    Ok(true)
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct WindowProgressOpts {
    pub status: String,
    pub value: Option<f64>,
}

#[tauri::command]
pub async fn ipc_window_set_progress(
    app: AppHandle,
    opts: WindowProgressOpts,
) -> Result<bool, String> {
    let status = match opts.status.as_str() {
        "normal" => ProgressBarStatus::Normal,
        "indeterminate" => ProgressBarStatus::Indeterminate,
        "paused" => ProgressBarStatus::Paused,
        "error" => ProgressBarStatus::Error,
        _ => ProgressBarStatus::None,
    };
    let progress = opts.value.map(|v| v.clamp(0.0, 100.0) as u64);
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_progress_bar(ProgressBarState { status: Some(status), progress });
    }
    Ok(true)
}

#[tauri::command]
pub async fn ipc_window_attention(app: AppHandle, on: bool) -> Result<bool, String> {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.request_user_attention(if on { Some(UserAttentionType::Informational) } else { None });
    }
    Ok(true)
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct NotifyOpts {
    pub title: Option<String>,
    pub body: Option<String>,
}

#[tauri::command]
pub async fn ipc_notify_send(app: AppHandle, opts: NotifyOpts) -> Result<NotifyResult, String> {
    let title = opts.title.unwrap_or_else(|| "映刻".to_string());
    let body = opts.body.unwrap_or_default();
    match app.notification().builder().title(title).body(body).show() {
        Ok(_) => Ok(NotifyResult { ok: true, error: None }),
        Err(e) => Ok(NotifyResult { ok: false, error: Some(e.to_string()) }),
    }
}

#[tauri::command]
pub async fn ipc_update_check(app: AppHandle) -> Result<Value, String> {
    Ok(crate::check_update(&app).await)
}

#[tauri::command]
pub async fn ipc_update_download(app: AppHandle, asset: Value) -> Result<Value, String> {
    Ok(crate::update::download(&app, &asset).await)
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct UpdateInstallOpts {
    pub zip_path: String,
    pub sha256: String,
    pub size: Option<u64>,
}

#[tauri::command]
pub async fn ipc_update_install(
    app: AppHandle,
    opts: UpdateInstallOpts,
) -> Result<Value, String> {
    let payload = json!({
        "zipPath": opts.zip_path,
        "sha256": opts.sha256,
        "size": opts.size.unwrap_or(0),
    });
    let r = crate::update::install(&app, &payload);
    if r.get("ok").and_then(|v| v.as_bool()).unwrap_or(false) {
        let h = app.clone();
        tauri::async_runtime::spawn(async move {
            tokio::time::sleep(Duration::from_millis(1400)).await;
            h.exit(0);
        });
    }
    Ok(r)
}