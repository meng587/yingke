// 启动自动清理：未被任务引用的下载分片 + 超过保留天数的历史导出（对齐 Electron src/main/autoclean.js）
use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use serde_json::{json, Value};

use crate::store::Store;

pub const KEEP_DAYS: u64 = 7;

fn size_of(p: &Path) -> u64 {
    match fs::metadata(p) {
        Ok(st) => {
            if st.is_dir() {
                fs::read_dir(p).map(|rd| rd.flatten().map(|e| size_of(&e.path())).sum()).unwrap_or(0)
            } else {
                st.len()
            }
        }
        Err(_) => 0,
    }
}

/// 下载目录里没有被任何任务引用的临时缓存（.seg / .ts / .tmp / *.hls 分片目录）
pub fn orphan_cache(store: &Store) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let keep: Vec<String> = store.tasks().as_array().map(|arr| {
        arr.iter().filter_map(|t| t.get("filePath").and_then(|v| v.as_str()).map(|s| s.to_string())).collect()
    }).unwrap_or_default();
    let rd = match fs::read_dir(&store.download_dir) { Ok(rd) => rd, Err(_) => return out };
    for ent in rd.flatten() {
        let full = ent.path();
        let full_s = full.to_string_lossy().to_string();
        let owned = keep.iter().any(|k| full_s == *k || full_s.starts_with(&format!("{}.", k)));
        if owned { continue; }
        let name = ent.file_name().to_string_lossy().to_lowercase();
        let is_dir = ent.file_type().map(|t| t.is_dir()).unwrap_or(false);
        if is_dir {
            if name.ends_with(".hls") { out.push(full); }
        } else if name.ends_with(".seg") || name.ends_with(".ts") || name.ends_with(".tmp") {
            out.push(full);
        }
    }
    out
}

pub fn clean_orphans(store: &Store) -> (u64, usize) {
    let mut freed = 0u64;
    let mut removed = 0usize;
    for p in orphan_cache(store) {
        let sz = size_of(&p);
        let ok = if p.is_dir() { fs::remove_dir_all(&p).is_ok() } else { fs::remove_file(&p).is_ok() };
        if ok { freed += sz; removed += 1; }
    }
    (freed, removed)
}

/// 删除 outputs 下修改时间早于 keep_days 天的文件，并回收任务中失效的成片路径
pub fn clean_old_outputs(store: &mut Store, keep_days: u64) -> (u64, usize) {
    let mut freed = 0u64;
    let mut removed = 0usize;
    let now = SystemTime::now();
    let rd = match fs::read_dir(&store.output_dir) { Ok(rd) => rd, Err(_) => return (0, 0) };
    for ent in rd.flatten() {
        let p = ent.path();
        let meta = match fs::metadata(&p) { Ok(m) => m, Err(_) => continue };
        if meta.is_dir() { continue; }
        let modified = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
        let age = now.duration_since(modified).unwrap_or_default().as_secs();
        if age > keep_days * 86400 {
            let sz = meta.len();
            if fs::remove_file(&p).is_ok() { removed += 1; freed += sz; }
        }
    }
    if removed > 0 {
        let mut tasks = store.tasks();
        let mut changed = false;
        if let Some(arr) = tasks.as_array_mut() {
            for t in arr.iter_mut() {
                let keep = match t.get("outPaths").and_then(|v| v.as_array()) {
                    Some(a) if !a.is_empty() => {
                        let alive: Vec<Value> = a.iter().filter(|p| {
                            p.as_str().map(|s| Path::new(s).exists()).unwrap_or(true)
                        }).cloned().collect();
                        if alive.len() != a.len() { changed = true; }
                        alive
                    }
                    _ => Vec::new(),
                };
                if t.get("outPaths").map(|v| v.is_array()).unwrap_or(false) {
                    if let Some(o) = t.as_object_mut() { o.insert("outPaths".into(), json!(keep)); }
                }
            }
        }
        if changed { store.set_tasks(tasks); }
    }
    (freed, removed)
}

/// 启动时执行：孤立缓存必清；开启自动清理开关时再清过期导出
pub fn run_on_start(store: &mut Store) -> (u64, usize) {
    let (mut freed, mut removed) = clean_orphans(store);
    let auto = store.settings().get("autoClean").and_then(|v| v.as_bool()).unwrap_or(true);
    if auto {
        let (f2, r2) = clean_old_outputs(store, KEEP_DAYS);
        freed += f2; removed += r2;
    }
    (freed, removed)
}
