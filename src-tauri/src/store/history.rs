use serde_json::{json, Value};

use super::Store;

impl Store {
    pub fn add_history(&mut self, link: &str) {
        let link = link.trim();
        if link.is_empty() { return; }
        let mut arr: Vec<Value> = self.history().as_array().cloned().unwrap_or_default();
        arr.retain(|x| x.as_str() != Some(link));
        arr.insert(0, json!(link));
        if arr.len() > 5 { arr.truncate(5); }
        self.root["history"] = json!(arr);
        self.save_touch();
    }

    pub fn history(&self) -> Value {
        self.root.get("history").cloned().unwrap_or_else(|| json!([]))
    }

    pub fn remove_history(&mut self, link: &str) -> Value {
        let out: Vec<Value> = self.history().as_array().cloned().unwrap_or_default()
            .into_iter().filter(|x| x.as_str() != Some(link)).collect();
        self.root["history"] = json!(out);
        self.save_touch();
        self.history()
    }

    pub fn clear_history(&mut self) -> bool {
        self.root["history"] = json!([]);
        self.save_touch();
        true
    }

    pub fn tasks(&self) -> Value {
        self.root.get("tasks").cloned().unwrap_or_else(|| json!([]))
    }

    pub fn set_tasks(&mut self, tasks: Value) {
        self.root["tasks"] = tasks;
        self.save_touch();
    }
}
