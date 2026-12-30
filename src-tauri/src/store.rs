mod exports;
mod history;
mod naming;
mod settings;
mod stats;
mod storage;

pub use naming::clean_name_for_api;

use std::fs;
use std::path::PathBuf;
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};

use serde_json::{json, Value};
use tauri::{AppHandle, Manager};

pub struct Store {
    pub data_dir: PathBuf,
    pub download_dir: PathBuf,
    pub output_dir: PathBuf,
    pub tmp_dir: PathBuf,
    root: Value,
    inner: Mutex<()>,
}

pub fn now_ms() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

pub fn defaults() -> Value {
    json!({
        "customApi": "",
        "cookieDouyin": "",
        "cookieXhs": "",
        "cookieKuaishou": "",
        "cookieBilibili": "",
        "cookieCsdn": "",
        "cookieWeibo": "",
        "cookieXigua": "",
        "cookieYoutube": "",
        "cookieBaidu": "",
        "concurrency": 2,
        "preferNoWatermark": true,
        "autoSaveAlbum": false,
        "wifiOnly": false,
        "autoClean": true,
        "notifyOnDone": true,
        "wmMode": 2,
        "wmStrength": 8,
        "themeKey": "gold",
        "styleKey": "mist",
        "migStyleB": false,
        "subFont": 24,
        "subRatio": 0.90
    })
}

impl Store {
    pub fn init(app: &AppHandle) -> Self {
        let app_data = app.path().app_data_dir().unwrap_or_else(|_| PathBuf::from("."));
        // 与 Electron 版共用同一用户数据目录（~/Library/Application Support/映刻 或 %APPDATA%/映刻）
        let legacy = app_data.parent().map(|p| p.join("映刻")).unwrap_or_else(|| app_data.clone());
        let data_dir = if legacy.exists() { legacy } else { app_data.clone() };
        let _ = fs::create_dir_all(&data_dir);
        let download_dir = data_dir.join("downloads");
        let output_dir = data_dir.join("outputs");
        let tmp_dir = data_dir.join("tmp");
        for d in [&download_dir, &output_dir, &tmp_dir] {
            let _ = fs::create_dir_all(d);
        }
        let file = data_dir.join("store.json");
        let mut root: Value = fs::read_to_string(&file).ok()
            .and_then(|s| serde_json::from_str::<Value>(&s).ok())
            .unwrap_or_else(|| json!({}));
        settings::normalize_loaded_root(&mut root);

        let mut st = Store {
            data_dir, download_dir, output_dir, tmp_dir, root, inner: Mutex::new(()),
        };
        crate::autoclean::run_on_start(&mut st);
        st.save_now();
        st
    }

    pub fn save_now(&self) {
        let _g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        self.save_locked();
    }

    fn save_locked(&self) {
        let file = self.data_dir.join("store.json");
        let tmp = self.data_dir.join("store.json.tmp");
        if let Ok(s) = serde_json::to_string(&self.root) {
            if fs::write(&tmp, s).is_ok() {
                let _ = fs::rename(&tmp, &file);
            }
        }
    }
    fn save_touch(&self) {
        let _g = self.inner.lock().unwrap_or_else(|e| e.into_inner());
        self.save_locked();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::naming::sanitize_filename;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_store(tag: &str) -> Store {
        let n = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("yk-store-{}-{}-{}", tag, std::process::id(), n));
        let download_dir = dir.join("downloads");
        let output_dir = dir.join("outputs");
        let tmp_dir = dir.join("tmp");
        for d in [&download_dir, &output_dir, &tmp_dir] { fs::create_dir_all(d).unwrap(); }
        let root = json!({
            "settings": defaults(),
            "tasks": [],
            "history": [],
            "exports": [],
            "parseStats": [],
            "parseDiag": []
        });
        Store { data_dir: dir, download_dir, output_dir, tmp_dir, root, inner: Mutex::new(()) }
    }

    #[test]
    fn sanitize_and_truncate_filenames() {
        assert_eq!(sanitize_filename("  a/b:c*d?e\"f<g>h|i\nj  "), "a b c d e f g h i j");
        assert_eq!(clean_name_for_api(""), "output");
        assert_eq!(clean_name_for_api("   "), "output");
        assert_eq!(clean_name_for_api(&"字".repeat(70)).chars().count(), 60);
    }

    #[test]
    fn set_settings_clamps_values_and_persists() {
        let mut st = temp_store("settings");
        let out = st.set_settings(&json!({
            "concurrency": 99,
            "subFont": 5,
            "subRatio": 0.5,
            "themeKey": "night",
            "unknownKey": "should-be-ignored"
        }));
        assert_eq!(out["concurrency"], 6);
        assert_eq!(out["subFont"], 24);
        assert_eq!(out["subRatio"], 0.5);
        assert_eq!(out["themeKey"], "night");
        assert!(out.get("unknownKey").is_none());
        let saved: Value = serde_json::from_str(&fs::read_to_string(st.data_dir.join("store.json")).unwrap()).unwrap();
        assert_eq!(saved["settings"]["concurrency"], 6);
        let reset = st.reset_settings();
        assert_eq!(reset["concurrency"], 2);
        assert_eq!(reset["themeKey"], "gold");
        let _ = fs::remove_dir_all(&st.data_dir);
    }

    #[test]
    fn history_is_deduped_newest_first_and_capped_at_five() {
        let mut st = temp_store("history");
        for i in 1..=7 { st.add_history(&format!("https://example.com/{}", i)); }
        st.add_history("https://example.com/3");
        let h = st.history();
        let arr = h.as_array().unwrap();
        assert_eq!(arr.len(), 5);
        assert_eq!(arr[0], "https://example.com/3");
        assert_eq!(arr[1], "https://example.com/7");
        st.add_history("   ");
        assert_eq!(st.history().as_array().unwrap().len(), 5);
        let left = st.remove_history("https://example.com/3");
        assert_eq!(left.as_array().unwrap().len(), 4);
        assert!(st.clear_history());
        assert_eq!(st.history().as_array().unwrap().len(), 0);
        let _ = fs::remove_dir_all(&st.data_dir);
    }

    #[test]
    fn exports_add_dedupe_prune_and_remove() {
        let mut st = temp_store("exports");
        let a = st.output_dir.join("a.mp4");
        let b = st.output_dir.join("b.mp4");
        fs::write(&a, b"aaaa").unwrap();
        fs::write(&b, b"bbbbbb").unwrap();
        let a_s = a.to_string_lossy().to_string();
        let b_s = b.to_string_lossy().to_string();
        st.add_export(&a_s, "editor");
        st.add_export(&b_s, "compress");
        assert_eq!(st.exports().as_array().unwrap().len(), 2);
        assert_eq!(st.exports()[0]["name"], "b.mp4");
        // 重复添加移到最前且不重复
        st.add_export(&a_s, "cover");
        assert_eq!(st.exports().as_array().unwrap().len(), 2);
        assert_eq!(st.exports()[0]["path"], a_s.as_str());
        assert_eq!(st.exports()[0]["size"], 4);
        // 删除文件后 prune 清掉记录
        fs::remove_file(&a).unwrap();
        let pruned = st.prune_exports();
        assert_eq!(pruned.as_array().unwrap().len(), 1);
        assert_eq!(pruned[0]["path"], b_s.as_str());
        assert_eq!(st.remove_export(&b_s).as_array().unwrap().len(), 0);
        assert!(st.clear_exports());
        let _ = fs::remove_dir_all(&st.data_dir);
    }

    #[test]
    fn tasks_roundtrip() {
        let mut st = temp_store("tasks");
        st.set_tasks(json!([{"id":"1","status":"waiting"}]));
        assert_eq!(st.tasks()[0]["id"], "1");
        let _ = fs::remove_dir_all(&st.data_dir);
    }

    #[test]
    fn normalize_loaded_root_migrates_style_and_requeues_tasks() {
        let mut root = json!({
            "settings": { "styleKey": "night" },
            "history": [1, 2, 3, 4, 5, 6, 7],
            "tasks": [
                { "status": "downloading", "stage": "下载中", "error": "旧错误" },
                { "status": "done" }
            ]
        });
        settings::normalize_loaded_root(&mut root);
        assert_eq!(root["settings"]["styleKey"], "mist");
        assert_eq!(root["settings"]["migStyleB"], true);
        assert_eq!(root["history"].as_array().unwrap().len(), 5);
        assert_eq!(root["tasks"][0]["status"], "waiting");
        assert_eq!(root["tasks"][0]["error"], "");
        assert_eq!(root["tasks"][1]["status"], "done");
        assert!(root["parseStats"].as_array().unwrap().is_empty());

        // 已完成一次性迁移的旧主题选择不再被改写
        let mut configured = json!({ "settings": { "styleKey": "night", "migStyleB": true } });
        settings::normalize_loaded_root(&mut configured);
        assert_eq!(configured["settings"]["styleKey"], "night");
    }
}
