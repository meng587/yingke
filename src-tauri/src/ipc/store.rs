// 设置、历史记录、缓存/输出清理与导出记录。
use serde::Deserialize;
use serde_json::Value;
use tauri::State;

use crate::ipc::validate;
use crate::ipc::OpenPathResult;
use crate::{open_path, reveal_in_folder, AppState};

#[tauri::command]
pub async fn ipc_settings_get(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.settings())
}

#[tauri::command]
pub async fn ipc_settings_set(
    state: State<'_, AppState>,
    patch: Value,
) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.set_settings(&patch))
}

#[tauri::command]
pub async fn ipc_settings_reset(state: State<'_, AppState>) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.reset_settings())
}

#[tauri::command]
pub async fn ipc_history_list(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.history())
}

#[tauri::command]
pub async fn ipc_history_remove(state: State<'_, AppState>, id: String) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.remove_history(&id))
}

#[tauri::command]
pub async fn ipc_history_clear(state: State<'_, AppState>) -> Result<bool, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.clear_history())
}

#[tauri::command]
pub async fn ipc_storage_stats(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.storage_stats())
}

#[derive(Debug, serde::Serialize)]
pub struct ClearCacheResult {
    pub ok: bool,
    pub freed: u64,
    pub removed: i64,
}

#[derive(Debug, serde::Serialize)]
pub struct ClearOutputsResult {
    pub ok: bool,
    pub freed: u64,
}

#[tauri::command]
pub async fn ipc_storage_clear_cache(
    state: State<'_, AppState>,
) -> Result<ClearCacheResult, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    let (freed, removed) = st.clear_cache();
    Ok(ClearCacheResult { ok: true, freed, removed })
}

#[tauri::command]
pub async fn ipc_storage_clear_outputs(
    state: State<'_, AppState>,
) -> Result<ClearOutputsResult, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    let freed = st.clear_outputs();
    Ok(ClearOutputsResult { ok: true, freed })
}

#[tauri::command]
pub async fn ipc_exports_list(state: State<'_, AppState>) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.prune_exports())
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct ExportAddOpts {
    pub path: String,
    pub tool: String,
}

#[tauri::command]
pub async fn ipc_exports_add(
    state: State<'_, AppState>,
    opts: ExportAddOpts,
) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    st.add_export(&opts.path, &opts.tool);
    Ok(st.exports())
}

#[tauri::command]
pub async fn ipc_exports_remove(state: State<'_, AppState>, path: String) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.remove_export(&path))
}

#[tauri::command]
pub async fn ipc_exports_clear(state: State<'_, AppState>) -> Result<bool, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.clear_exports())
}

#[tauri::command]
pub async fn ipc_exports_reveal(path: String) -> Result<bool, String> {
    if !validate::is_existing_path(&path) {
        return Ok(false);
    }
    Ok(reveal_in_folder(path.trim()))
}

#[tauri::command]
pub async fn ipc_exports_open(path: String) -> Result<OpenPathResult, String> {
    if !validate::is_existing_path(&path) {
        return Ok(OpenPathResult { ok: false, error: "文件不存在".into() });
    }
    let error = open_path(path.trim());
    Ok(OpenPathResult { ok: error.is_empty(), error })
}

#[tauri::command]
pub async fn ipc_exports_resume(state: State<'_, AppState>) -> Result<Value, String> {
    let tmp = state.store.lock().unwrap_or_else(|e| e.into_inner()).tmp_dir.clone();
    Ok(crate::media::resume_list(&tmp))
}

#[tauri::command]
pub async fn ipc_exports_drop_resume(
    state: State<'_, AppState>,
    key: String,
) -> Result<bool, String> {
    let tmp = state.store.lock().unwrap_or_else(|e| e.into_inner()).tmp_dir.clone();
    Ok(crate::media::drop_resume(&tmp, &key))
}