// 任务列表、下载入队/变量选择/图集/文案/合集与另存为。
use std::fs;
use std::path::Path;

use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, State};
use tauri_plugin_dialog::DialogExt;

use crate::ipc::validate;
use crate::ipc::{AddImagesResult, SaveFileResult};
use crate::{download, file_path_to_string, parse, AppState};

#[tauri::command]
pub async fn ipc_tasks_list(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.tasks())
}

#[tauri::command]
pub async fn ipc_tasks_pause(app: AppHandle, id: String) -> Result<bool, String> {
    Ok(download::pause(&app, &id))
}

#[tauri::command]
pub async fn ipc_tasks_resume(app: AppHandle, id: String) -> Result<bool, String> {
    Ok(download::resume(&app, &id))
}

#[tauri::command]
pub async fn ipc_tasks_remove(app: AppHandle, id: String) -> Result<bool, String> {
    Ok(download::remove(&app, &id))
}

#[tauri::command]
pub async fn ipc_tasks_pause_all(app: AppHandle) -> Result<bool, String> {
    Ok(download::pause_all(&app))
}

#[tauri::command]
pub async fn ipc_tasks_resume_all(app: AppHandle) -> Result<bool, String> {
    Ok(download::resume_all(&app))
}

#[tauri::command]
pub async fn ipc_tasks_clear_finished(app: AppHandle) -> Result<usize, String> {
    Ok(download::clear_finished(&app))
}

#[tauri::command]
pub async fn ipc_tasks_save_as(
    app: AppHandle,
    state: State<'_, AppState>,
    id: String,
) -> Result<SaveFileResult, String> {
    let file_path = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        let tasks = st.tasks();
        tasks
            .as_array()
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .find(|t| t.get("id").and_then(|v| v.as_str()) == Some(id.as_str()))
            .and_then(|t| t.get("filePath").and_then(|v| v.as_str()).map(|s| s.to_string()))
    };
    let src = match validate::existing_file(&file_path.unwrap_or_default(), "文件不存在") {
        Ok(p) => p,
        Err(e) => return Ok(SaveFileResult::error(e)),
    };
    let name = src.file_name().and_then(|s| s.to_str()).unwrap_or("output.mp4").to_string();
    let ext = src.extension().and_then(|s| s.to_str()).unwrap_or("mp4").to_string();
    let dst = app
        .dialog()
        .file()
        .set_title("导出到…")
        .set_file_name(&name)
        .add_filter("媒体文件", &[ext.as_str()])
        .blocking_save_file()
        .and_then(file_path_to_string);
    match dst {
        None => Ok(SaveFileResult::canceled()),
        Some(d) => {
            let dst_path = Path::new(&d);
            if let Some(parent) = dst_path.parent() {
                let _ = fs::create_dir_all(parent);
            }
            match fs::copy(&src, dst_path) {
                Ok(_) => Ok(SaveFileResult::saved(d)),
                Err(e) => Ok(SaveFileResult::error(e.to_string())),
            }
        }
    }
}

#[tauri::command]
pub async fn ipc_dl_item(
    app: AppHandle,
    item: Value,
    vi: Option<usize>,
) -> Result<Value, String> {
    match download::add_from_item(&app, &item, vi.unwrap_or(0)) {
        Ok(t) => Ok(json!({ "ok": true, "task": t })),
        Err(e) => Ok(json!({ "ok": false, "error": e })),
    }
}

#[tauri::command]
pub async fn ipc_dl_variant(
    app: AppHandle,
    item: Value,
    vi: Option<usize>,
) -> Result<Value, String> {
    match download::add_variant(&app, &item, vi.unwrap_or(0)) {
        Ok(t) => Ok(json!({ "ok": true, "task": t })),
        Err(e) => Ok(json!({ "ok": false, "error": e })),
    }
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct ImagesOpts {
    pub item: Value,
    pub only: Option<Vec<usize>>,
}

#[tauri::command]
pub async fn ipc_dl_images(
    app: AppHandle,
    opts: ImagesOpts,
) -> Result<AddImagesResult, String> {
    let count = download::add_images(&app, &opts.item, opts.only);
    Ok(AddImagesResult { ok: count > 0, count })
}

#[tauri::command]
pub async fn ipc_dl_text(
    app: AppHandle,
    item: Value,
    kind: Option<String>,
) -> Result<Value, String> {
    Ok(download::save_text(&app, &item, kind.as_deref().unwrap_or("txt")))
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct CollectionOpts {
    pub part: Value,
    pub platform: String,
    pub parent: Value,
}

#[tauri::command]
pub async fn ipc_dl_collection(
    app: AppHandle,
    state: State<'_, AppState>,
    opts: CollectionOpts,
) -> Result<Value, String> {
    let settings = state.store.lock().unwrap_or_else(|e| e.into_inner()).settings();
    match parse::parse_collection_part(&opts.part, &opts.platform, &settings).await {
        Ok(mut it) => {
            let pt = opts.parent.get("title").and_then(|v| v.as_str()).unwrap_or("");
            let st = opts.part.get("title").and_then(|v| v.as_str()).unwrap_or("");
            if !pt.is_empty() && !st.is_empty() {
                it["title"] = json!(format!("{} - {}", pt, st));
            }
            if it
                .get("sourceUrl")
                .and_then(|v| v.as_str())
                .map(|s| s.is_empty())
                .unwrap_or(true)
            {
                it["sourceUrl"] = opts.parent.get("sourceUrl").cloned().unwrap_or(Value::Null);
            }
            it["platformName"] = opts
                .parent
                .get("platformName")
                .cloned()
                .unwrap_or_else(|| json!("B 站"));
            match download::add_from_item(&app, &it, 0) {
                Ok(t) => Ok(json!({ "ok": true, "task": t })),
                Err(e) => Ok(json!({ "ok": false, "error": e })),
            }
        }
        Err(e) => Ok(json!({ "ok": false, "error": e.msg })),
    }
}