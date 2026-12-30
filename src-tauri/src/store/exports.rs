use std::fs;
use std::path::Path;

use serde_json::{json, Value};

use super::{now_ms, Store};

impl Store {
    pub fn exports(&self) -> Value {
        self.root.get("exports").cloned().unwrap_or_else(|| json!([]))
    }

    pub fn prune_exports(&mut self) -> Value {
        let keep: Vec<Value> = self.exports().as_array().cloned().unwrap_or_default()
            .into_iter().filter(|x| x.get("path").and_then(|v| v.as_str()).map(|p| Path::new(p).exists()).unwrap_or(false))
            .collect();
        let out = json!(keep);
        self.root["exports"] = out.clone();
        self.save_touch();
        out
    }

    pub fn add_export(&mut self, path: &str, tool: &str) {
        if path.is_empty() { return; }
        let name = Path::new(path).file_name().and_then(|s| s.to_str()).unwrap_or(path);
        let size = fs::metadata(path).map(|m| m.len()).unwrap_or(0);
        let mut arr: Vec<Value> = self.exports().as_array().cloned().unwrap_or_default();
        arr.retain(|x| x.get("path").and_then(|v| v.as_str()) != Some(path));
        let rec = json!({
            "path": path, "name": name, "tool": tool, "size": size, "duration": 0, "at": now_ms()
        });
        arr.insert(0, rec);
        if arr.len() > 80 { arr.truncate(80); }
        self.root["exports"] = json!(arr);
        self.save_touch();
    }

    pub fn remove_export(&mut self, path: &str) -> Value {
        let arr: Vec<Value> = self.exports().as_array().cloned().unwrap_or_default()
            .into_iter().filter(|x| x.get("path").and_then(|v| v.as_str()) != Some(path)).collect();
        self.root["exports"] = json!(arr);
        self.save_touch();
        self.exports()
    }

    pub fn clear_exports(&mut self) -> bool {
        self.root["exports"] = json!([]);
        self.save_touch();
        true
    }
}
