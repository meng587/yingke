// 媒体探测、预览帧/缩略图/存帧、字幕解析与保存、媒体工具任务与取消。
use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tauri::{AppHandle, State};
use tauri_plugin_dialog::DialogExt;

use crate::ffmpeg::{self, Cue};
use crate::ipc::validate;
use crate::store::{clean_name_for_api, now_ms};
use crate::{file_path_to_string, media, AppState};

#[tauri::command]
pub async fn ipc_media_probe(file: String) -> Result<Value, String> {
    let path = match validate::existing_file(&file, "文件不存在") {
        Ok(p) => p,
        Err(e) => return Ok(validate::fail_json(e)),
    };
    Ok(ffmpeg::probe(&path.to_string_lossy()).await)
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct PreviewFrameOpts {
    pub file_path: String,
    pub time_sec: Option<f64>,
    pub key: Option<String>,
    pub transfer: Option<String>,
}

#[tauri::command]
pub async fn ipc_media_preview_frame(
    state: State<'_, AppState>,
    opts: PreviewFrameOpts,
) -> Result<Value, String> {
    let file = match validate::existing_file(&opts.file_path, "缺少视频文件") {
        Ok(p) => p.to_string_lossy().to_string(),
        Err(e) => {
            let msg = if opts.file_path.trim().is_empty() { e } else { "视频文件不存在".into() };
            return Ok(validate::fail_json(msg));
        }
    };
    let time_sec = opts.time_sec.unwrap_or(0.2);
    let key = validate::cache_key(opts.key.as_deref(), "x");
    let transfer = opts.transfer.unwrap_or_default();
    let thumbs_dir = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        st.tmp_dir.join("thumbs")
    };
    let _ = fs::create_dir_all(&thumbs_dir);
    let out = thumbs_dir.join(format!("sp_{}.jpg", key));
    let out_s = out.to_string_lossy().to_string();
    let ok = ffmpeg::preview_frame(&file, time_sec, &out_s, &transfer).await;
    if ok {
        Ok(json!({ "ok": true, "path": out_s }))
    } else {
        Ok(json!({ "ok": false }))
    }
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct ThumbOpts {
    pub file: String,
    pub time_sec: Option<f64>,
    pub key: Option<String>,
}

#[tauri::command]
pub async fn ipc_media_thumb(
    state: State<'_, AppState>,
    opts: ThumbOpts,
) -> Result<Value, String> {
    let file = match validate::existing_file(&opts.file, "缺少视频文件") {
        Ok(p) => p.to_string_lossy().to_string(),
        Err(e) => {
            let msg = if opts.file.trim().is_empty() { e } else { "视频文件不存在".into() };
            return Ok(validate::fail_json(msg));
        }
    };
    let time_sec = opts.time_sec.unwrap_or(0.1);
    let key = validate::cache_key(opts.key.as_deref(), "x");
    let thumbs_dir = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        st.tmp_dir.join("thumbs")
    };
    let _ = fs::create_dir_all(&thumbs_dir);
    let out = thumbs_dir.join(format!("th_{}.jpg", key));
    let out_s = out.to_string_lossy().to_string();
    let ok = ffmpeg::frame(&file, time_sec, &out_s).await;
    if ok {
        Ok(json!({ "ok": true, "path": out_s }))
    } else {
        Ok(json!({ "ok": false }))
    }
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct SaveFrameOpts {
    pub file_path: String,
    pub time_sec: Option<f64>,
    pub name: Option<String>,
}

#[tauri::command]
pub async fn ipc_media_save_frame(
    state: State<'_, AppState>,
    opts: SaveFrameOpts,
) -> Result<Value, String> {
    let file = match validate::existing_file(&opts.file_path, "缺少视频文件") {
        Ok(p) => p,
        Err(e) => {
            let msg = if opts.file_path.trim().is_empty() { e } else { "视频文件不存在".into() };
            return Ok(validate::fail_json(msg));
        }
    };
    let file_path = file.to_string_lossy().to_string();
    let time_sec = opts.time_sec.unwrap_or(0.0);
    let raw_name = opts
        .name
        .unwrap_or_else(|| format!("{}_帧", Path::new(&file_path).file_stem().and_then(|s| s.to_str()).unwrap_or("video")));
    let safe = clean_name_for_api(&raw_name);
    let out = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        st.tmp_dir.join(format!("frame_{}.png", now_ms()))
    };
    let out_s = out.to_string_lossy().to_string();
    let r = ffmpeg::frame_full(&file_path, time_sec, &out_s).await;
    if !r.ok {
        return Ok(json!({ "ok": false, "error": if r.error.is_empty() { "导出失败".into() } else { r.error } }));
    }
    Ok(json!({ "ok": true, "path": out_s, "name": format!("{}.png", safe) }))
}

#[tauri::command]
pub async fn ipc_media_parse_sub(file: String) -> Result<Value, String> {
    if let Err(e) = validate::existing_file(&file, "缺少字幕文件") {
        return Ok(json!({ "ok": false, "cues": [], "error": e }));
    }
    let cues = ffmpeg::parse_subtitle_file(&file);
    let ok = !cues.is_empty();
    Ok(json!({
        "ok": ok,
        "cues": cues,
        "error": if ok { "" } else { "字幕文件没有解析到条目，请确认是 SRT / ASS / VTT" }
    }))
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct SubtitleCueInput {
    #[serde(rename = "t0Ms")]
    t0_ms: Option<f64>,
    #[serde(rename = "t1Ms")]
    t1_ms: Option<f64>,
    text: Option<String>,
}

#[derive(Debug, Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub struct SubtitleSaveOpts {
    pub format: String,
    pub cues: Vec<SubtitleCueInput>,
    pub name: Option<String>,
    pub font_size: Option<f64>,
    pub pos_ratio: Option<f64>,
}

#[tauri::command]
pub async fn ipc_subtitle_save(
    app: AppHandle,
    opts: SubtitleSaveOpts,
) -> Result<Value, String> {
    let format = if opts.format.to_lowercase() == "ass" { "ass" } else { "srt" };
    let mut cues: Vec<Cue> = Vec::new();
    for c in &opts.cues {
        let t0 = c.t0_ms.map(|x| x.round() as i64).unwrap_or(-1);
        let t1 = c.t1_ms.map(|x| x.round() as i64).unwrap_or(-1);
        let text: String = c
            .text
            .as_deref()
            .unwrap_or("")
            .replace('\r', "")
            .trim()
            .chars()
            .take(4000)
            .collect();
        if t0 < 0 || t1 <= t0 || text.is_empty() {
            continue;
        }
        cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
        if cues.len() >= 2000 {
            break;
        }
    }
    if cues.is_empty() {
        return Ok(json!({ "ok": false, "error": "没有可导出的字幕条目" }));
    }
    let raw_name = opts.name.as_deref().unwrap_or("字幕");
    let base = clean_name_for_api(raw_name);
    let default_name = format!("{}.{}", base, format);
    let dlg = app
        .dialog()
        .file()
        .set_title("导出字幕")
        .set_file_name(&default_name)
        .add_filter(if format == "ass" { "ASS 字幕" } else { "SRT 字幕" }, &[format]);
    let dst = match dlg.blocking_save_file().and_then(file_path_to_string) {
        Some(p) => p,
        None => return Ok(json!({ "ok": false, "canceled": true })),
    };
    let content = if format == "ass" {
        let fs_size = opts.font_size.map(|v| v.round() as i64).unwrap_or(24);
        ffmpeg::build_ass(&cues, 1920, 1080, fs_size, opts.pos_ratio, None)
    } else {
        ffmpeg::serialize_srt(&cues)
    };
    if let Some(parent) = Path::new(&dst).parent() {
        let _ = fs::create_dir_all(parent);
    }
    match fs::write(&dst, content) {
        Ok(_) => Ok(json!({ "ok": true, "path": dst })),
        Err(e) => Ok(json!({ "ok": false, "error": e.to_string() })),
    }
}

#[derive(Debug, Deserialize, Serialize)]
#[serde(default, rename_all = "camelCase")]
pub struct MediaRunOpts {
    pub tool: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub job_id: Option<String>,
    #[serde(default = "default_params")]
    pub params: Value,
}

fn default_params() -> Value {
    json!({})
}

impl Default for MediaRunOpts {
    fn default() -> Self {
        Self { tool: String::new(), job_id: None, params: default_params() }
    }
}

#[tauri::command]
pub async fn ipc_media_run(
    app: AppHandle,
    state: State<'_, AppState>,
    payload: MediaRunOpts,
) -> Result<Value, String> {
    let tool = payload.tool.clone();
    let payload = serde_json::to_value(&payload).map_err(|e| e.to_string())?;
    let (out_dir, tmp_dir) = {
        let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
        (st.output_dir.clone(), st.tmp_dir.clone())
    };
    let r = media::run_tool(&app, &state.jobs, &out_dir, &tmp_dir, &payload).await;
    if r.get("ok").and_then(|v| v.as_bool()).unwrap_or(false) {
        if let Some(p) = r.get("path").and_then(|v| v.as_str()) {
            let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
            st.add_export(p, &tool);
        }
    }
    Ok(r)
}

#[tauri::command]
pub async fn ipc_job_cancel(state: State<'_, AppState>, id: String) -> Result<bool, String> {
    state.jobs.cancel(&id);
    Ok(true)
}