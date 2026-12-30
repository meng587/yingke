// IPC 命令层：按领域拆分的类型化 Tauri 命令。
// 前端 window.api.invoke(channel, ...args) 由 renderer/js/tauri-bridge.js 映射到这里的命令名。
pub mod app;
pub mod media;
pub mod parse;
pub mod store;
pub mod tasks;
pub mod validate;

pub use app::*;
pub use media::*;
pub use parse::*;
pub use store::*;
pub use tasks::*;

use serde::Serialize;

/// 保存/导出文件类操作的统一返回结构（保持与原 IPC JSON 字段兼容）。
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SaveFileResult {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub canceled: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

impl SaveFileResult {
    pub fn canceled() -> Self {
        Self { ok: false, path: None, canceled: Some(true), error: None }
    }

    pub fn error(message: impl Into<String>) -> Self {
        Self { ok: false, path: None, canceled: None, error: Some(message.into()) }
    }

    pub fn saved(path: String) -> Self {
        Self { ok: true, path: Some(path), canceled: None, error: None }
    }
}

#[derive(Debug, Serialize)]
pub struct OpenPathResult {
    pub ok: bool,
    pub error: String,
}

#[derive(Debug, Serialize)]
pub struct AddImagesResult {
    pub ok: bool,
    pub count: usize,
}

#[derive(Debug, Serialize)]
pub struct NotifyResult {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}
#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn typed_ipc_payloads_deserialize_with_defaults() {
        let pick: DialogPickOpts =
            serde_json::from_value(json!({ "kind": "audio", "title": "选择", "multi": true })).unwrap();
        assert_eq!(pick.kind, "audio");
        assert!(pick.multi);

        let probe: ProbeUrlOpts = serde_json::from_value(json!({ "url": "https://example.com" })).unwrap();
        assert_eq!(probe.url, "https://example.com");
        assert_eq!(probe.referer, "");

        let run: MediaRunOpts = serde_json::from_value(json!({
            "tool": "trim", "jobId": "j1", "params": { "start": 1 }
        }))
        .unwrap();
        assert_eq!(run.tool, "trim");
        assert_eq!(run.job_id.as_deref(), Some("j1"));
        assert_eq!(run.params["start"], 1);

        let default_run: MediaRunOpts = serde_json::from_value(json!({ "tool": "probe" })).unwrap();
        assert_eq!(default_run.params, json!({}));

        let save: SubtitleSaveOpts = serde_json::from_value(json!({
            "format": "ass",
            "cues": [{ "t0Ms": 0, "t1Ms": 1000, "text": " 你好 " }],
            "fontSize": 30,
            "posRatio": 0.25
        }))
        .unwrap();
        assert_eq!(save.format, "ass");
        assert_eq!(save.cues.len(), 1);
        assert_eq!(save.font_size, Some(30.0));

        let preview: PreviewFrameOpts =
            serde_json::from_value(json!({ "filePath": "a.mp4", "timeSec": 1.5 })).unwrap();
        assert_eq!(preview.file_path, "a.mp4");
        assert_eq!(preview.time_sec, Some(1.5));
        assert!(preview.key.is_none());

        let install: UpdateInstallOpts =
            serde_json::from_value(json!({ "zipPath": "z.zip", "sha256": "abc", "size": 123 })).unwrap();
        assert_eq!(install.zip_path, "z.zip");
        assert_eq!(install.size, Some(123));

        let result = SaveFileResult::error("失败");
        assert_eq!(serde_json::to_value(result).unwrap(), json!({ "ok": false, "error": "失败" }));
    }
}
