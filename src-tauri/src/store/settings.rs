use serde_json::{json, Value};

use super::{defaults, Store};

/// 初始化时统一整理 store.json：合并默认设置、一次性迁移旧主题、
/// 补齐数组字段、裁剪历史并把上次残留的下载任务重新排队。
pub(super) fn normalize_loaded_root(root: &mut Value) {
    if !root.is_object() { *root = json!({}); }

    // settings 合并默认值 + 旧版默认深蓝夜一次性迁移到晨雾浅色
    let loaded_settings = root.get("settings").cloned().unwrap_or_else(|| json!({}));
    let loaded_obj = loaded_settings.as_object().cloned().unwrap_or_default();
    let mig = loaded_obj.get("migStyleB").and_then(|v| v.as_bool()).unwrap_or(false);
    let mut settings = defaults();
    if let Some(obj) = settings.as_object_mut() {
        for (k, v) in &loaded_obj { obj.insert(k.clone(), v.clone()); }
        if !mig {
            let sk = loaded_obj.get("styleKey").and_then(|v| v.as_str()).unwrap_or("");
            if sk.is_empty() || sk == "night" {
                obj.insert("styleKey".into(), json!("mist"));
            }
            obj.insert("migStyleB".into(), json!(true));
        }
    }
    root["settings"] = settings;
    for key in ["tasks", "history", "exports", "parseStats", "parseDiag"] {
        if !root.get(key).map(|v| v.is_array()).unwrap_or(false) {
            root[key] = json!([]);
        }
    }
    if let Some(arr) = root.get_mut("history").and_then(|v| v.as_array_mut()) {
        if arr.len() > 5 { arr.truncate(5); }
    }
    // 上次退出时仍在下载的任务重新排队（下载器迁移完成后可接续）
    if let Some(arr) = root.get_mut("tasks").and_then(|v| v.as_array_mut()) {
        for t in arr.iter_mut() {
            let st = t.get("status").and_then(|v| v.as_str()).unwrap_or("");
            if st == "downloading" || st == "muxing" {
                if let Some(o) = t.as_object_mut() {
                    o.insert("status".into(), json!("waiting"));
                    o.insert("stage".into(), json!("重新排队"));
                    o.insert("error".into(), json!(""));
                }
            }
        }
    }
}

impl Store {
    pub fn settings(&self) -> Value {
        self.root.get("settings").cloned().unwrap_or_else(defaults)
    }

    pub fn window_state(&self) -> Value {
        self.root.get("windowState").cloned().unwrap_or(Value::Null)
    }

    pub fn set_window_state(&mut self, v: Value) {
        if let Some(obj) = self.root.as_object_mut() {
            obj.insert("windowState".into(), v);
            self.save_touch();
        }
    }

    pub fn set_settings(&mut self, patch: &Value) -> Value {
        let defs = defaults();
        let mut cur = self.settings();
        if let (Some(cobj), Some(pobj), Some(dobj)) = (cur.as_object_mut(), patch.as_object(), defs.as_object()) {
            for k in dobj.keys() {
                if let Some(v) = pobj.get(k) {
                    cobj.insert(k.clone(), v.clone());
                }
            }
            if let Some(v) = cobj.get("concurrency").and_then(|v| v.as_f64()) {
                let c = if v.is_nan() { 2.0 } else { v.round().clamp(1.0, 6.0) };
                cobj.insert("concurrency".into(), json!(c as i64));
            }
            if let Some(v) = cobj.get("subFont").and_then(|v| v.as_f64()) {
                let f = v.round();
                let f = if (12.0..=48.0).contains(&f) { f } else { 24.0 };
                cobj.insert("subFont".into(), json!(f as i64));
            }
            if let Some(v) = cobj.get("subRatio").and_then(|v| v.as_f64()) {
                let r = if v > 0.03 && v < 0.99 { v } else { 0.90 };
                cobj.insert("subRatio".into(), json!(r));
            }
        }
        self.root["settings"] = cur.clone();
        self.save_touch();
        if patch.get("autoClean").and_then(|v| v.as_bool()) == Some(true) {
            crate::autoclean::clean_old_outputs(self, crate::autoclean::KEEP_DAYS);
        }
        cur
    }

    pub fn reset_settings(&mut self) -> Value {
        let defs = defaults();
        self.root["settings"] = defs.clone();
        self.save_touch();
        defs
    }
}
