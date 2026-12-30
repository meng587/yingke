use std::fs;
use std::path::{Path, PathBuf};

use serde_json::{json, Value};

use super::naming::sanitize_filename;
use super::{now_ms, Store};

fn dir_size(dir: &Path) -> u64 {
    let mut total = 0u64;
    if let Ok(rd) = fs::read_dir(dir) {
        for ent in rd.flatten() {
            let p = ent.path();
            if let Ok(st) = fs::metadata(&p) {
                if st.is_dir() { total += dir_size(&p); }
                else { total += st.len(); }
            }
        }
    }
    total
}

fn wipe_dir(dir: &Path) -> u64 {
    let mut freed = 0u64;
    if let Ok(rd) = fs::read_dir(dir) {
        for ent in rd.flatten() {
            let p = ent.path();
            if let Ok(st) = fs::metadata(&p) {
                if st.is_dir() {
                    freed += wipe_dir(&p);
                    let _ = fs::remove_dir(&p);
                } else {
                    let n = st.len();
                    if fs::remove_file(&p).is_ok() { freed += n; }
                }
            }
        }
    }
    freed
}

impl Store {
    pub fn storage_stats(&self) -> Value {
        let tasks = self.tasks();
        let mut done = 0i64;
        let mut run = 0i64;
        for t in tasks.as_array().cloned().unwrap_or_default() {
            match t.get("status").and_then(|v| v.as_str()).unwrap_or("") {
                "done" => done += 1,
                "waiting" | "downloading" | "muxing" => run += 1,
                _ => {}
            }
        }
        let dl = dir_size(&self.download_dir);
        let out = dir_size(&self.output_dir);
        // 缓存：downloads 中未被任务引用的残留文件（简化统计）
        let referenced: Vec<String> = tasks.as_array().cloned().unwrap_or_default()
            .into_iter().filter_map(|t| t.get("filePath").and_then(|v| v.as_str()).map(|s| s.to_string()))
            .collect();
        let mut cache_bytes = 0u64;
        let mut cache_files = 0i64;
        if let Ok(rd) = fs::read_dir(&self.download_dir) {
            for ent in rd.flatten() {
                let p = ent.path();
                let ps = p.to_string_lossy().to_string();
                if referenced.iter().any(|r| r == &ps) { continue; }
                if let Ok(st) = fs::metadata(&p) {
                    if st.is_file() {
                        // 只统计明显的分片/临时文件，避免把已完成但未入队的文件算作缓存
                        let n = p.file_name().and_then(|s| s.to_str()).unwrap_or("");
                        if n.ends_with(".part") || n.ends_with(".tmp") || n.ends_with(".ts") || n.ends_with(".m4s") {
                            cache_bytes += st.len();
                            cache_files += 1;
                        }
                    }
                }
            }
        }
        json!({
            "doneCount": done, "runCount": run,
            "usedBytes": dl + out, "outputBytes": out,
            "cacheBytes": cache_bytes, "cacheFiles": cache_files
        })
    }

    pub fn clear_cache(&self) -> (u64, i64) {
        let freed = wipe_dir(&self.tmp_dir);
        (freed, 0)
    }

    pub fn clear_outputs(&mut self) -> u64 {
        let freed = wipe_dir(&self.output_dir);
        if let Some(arr) = self.root.get_mut("tasks").and_then(|v| v.as_array_mut()) {
            for t in arr.iter_mut() {
                if let Some(o) = t.as_object_mut() { o.insert("outPaths".into(), json!([])); }
            }
        }
        self.root["exports"] = json!([]);
        self.save_touch();
        freed
    }

    pub fn out_path(&self, name: &str) -> PathBuf {
        let cleaned = sanitize_filename(name);
        let base = if cleaned.is_empty() { format!("output_{}", now_ms()) } else { cleaned };
        let (stem, ext) = match base.rfind('.') {
            Some(i) if i > 0 => (&base[..i], &base[i..]),
            _ => (base.as_str(), ""),
        };
        let mut p = self.output_dir.join(&base);
        let mut i = 1;
        while p.exists() {
            p = self.output_dir.join(format!("{}_{}{}", stem, i, ext));
            i += 1;
        }
        p
    }
}
