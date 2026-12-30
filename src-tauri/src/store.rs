use std::fs;
use std::path::{Path, PathBuf};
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

pub fn wipe_dir(dir: &Path) -> u64 {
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
        if !root.is_object() { root = json!({}); }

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

    pub fn parse_stats(&self) -> Value {
        self.root.get("parseStats").cloned().unwrap_or_else(|| json!([]))
    }
    pub fn parse_diag(&self) -> Value {
        self.root.get("parseDiag").cloned().unwrap_or_else(|| json!([]))
    }
    /// 记录一次解析通道尝试：写入策略评分（成功 +2 上限 8，失败 -1 下限 -4）并追加诊断记录（最近 30 条）
    pub fn record_parse(&mut self, platform: &str, strategy: &str, ok: bool, ms: i64, err: &str, link: &str) {
        let platform = if platform.trim().is_empty() { "generic" } else { platform.trim() };
        let strategy = if strategy.trim().is_empty() { "native" } else { strategy.trim() };
        let mut list: Vec<Value> = self.parse_stats().as_array().cloned().unwrap_or_default();
        let pos = list.iter().position(|x| {
            x.get("platform").and_then(|v| v.as_str()) == Some(platform)
                && x.get("strategy").and_then(|v| v.as_str()) == Some(strategy)
        });
        let mut item = match pos {
            Some(i) => list[i].clone(),
            None => json!({ "platform": platform, "strategy": strategy, "ok": 0, "fail": 0, "score": 0, "msSum": 0, "msCount": 0 }),
        };
        let ok_n = item.get("ok").and_then(|v| v.as_i64()).unwrap_or(0);
        let fail_n = item.get("fail").and_then(|v| v.as_i64()).unwrap_or(0);
        let score = item.get("score").and_then(|v| v.as_i64()).unwrap_or(0);
        let ms_sum = item.get("msSum").and_then(|v| v.as_i64()).unwrap_or(0);
        let ms_cnt = item.get("msCount").and_then(|v| v.as_i64()).unwrap_or(0);
        if ok {
            item["ok"] = json!(ok_n + 1);
            item["score"] = json!((score + 2).min(8));
            if ms > 0 {
                item["msSum"] = json!(ms_sum + ms);
                item["msCount"] = json!(ms_cnt + 1);
            }
        } else {
            item["fail"] = json!(fail_n + 1);
            item["score"] = json!((score - 1).max(-4));
        }
        match pos {
            Some(i) => list[i] = item,
            None => list.push(item),
        }
        self.root["parseStats"] = json!(list);

        // 诊断记录
        let host = {
            let s = link.trim();
            let rest = match s.find("://") { Some(i) => &s[i + 3..], None => s };
            let h = rest.split('/').next().unwrap_or("").split('?').next().unwrap_or("");
            h.chars().take(40).collect::<String>()
        };
        let msg: String = err.chars().take(120).collect();
        let entry = json!({
            "at": now_ms(), "platform": platform, "strategy": strategy, "ok": ok,
            "ms": ms.max(0), "err": if ok { "" } else { msg.as_str() }, "host": host
        });
        let mut diag: Vec<Value> = self.parse_diag().as_array().cloned().unwrap_or_default();
        diag.push(entry);
        if diag.len() > 30 { let cut = diag.len() - 30; diag.drain(0..cut); }
        self.root["parseDiag"] = json!(diag);
        self.save_touch();
    }

    pub fn parse_diag_lines(&self, max: usize) -> Vec<String> {
        let arr = self.parse_diag();
        let list = arr.as_array().cloned().unwrap_or_default();
        let n = list.len();
        let start = if n > max { n - max } else { 0 };
        let mut out = Vec::new();
        for e in list[start..].iter().rev() {
            let at = e.get("at").and_then(|v| v.as_i64()).unwrap_or(0);
            let (hh, mm) = local_hhmm(at);
            let platform = e.get("platform").and_then(|v| v.as_str()).unwrap_or("");
            let strategy = e.get("strategy").and_then(|v| v.as_str()).unwrap_or("");
            let ok = e.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
            let ms = e.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
            let host = e.get("host").and_then(|v| v.as_str()).unwrap_or("");
            let err = e.get("err").and_then(|v| v.as_str()).unwrap_or("");
            let mut ln = format!("{}:{} {}/{} {} {}ms", hh, mm, platform, strategy, if ok { "成功" } else { "失败" }, ms);
            if !host.is_empty() { ln.push(' '); ln.push_str(host); }
            if !ok && !err.is_empty() { ln.push_str(" · "); ln.push_str(err); }
            out.push(ln);
        }
        out
    }

    /// 解析自动优化面板：总尝试次数、摘要与各平台明细
    pub fn parse_stats_panel(&self) -> Value {
        let list = self.parse_stats().as_array().cloned().unwrap_or_default();
        let mut total = 0i64;
        for x in &list {
            total += x.get("ok").and_then(|v| v.as_i64()).unwrap_or(0) + x.get("fail").and_then(|v| v.as_i64()).unwrap_or(0);
        }
        let keys = ["douyin", "xhs", "kuaishou", "weibo", "xigua", "bilibili", "youtube", "toutiao", "twitter", "tumblr", "csdn", "acfun", "hongguo", "wenku", "doc88", "direct", "generic"];
        let names = ["抖音", "小红书", "快手", "微博", "西瓜", "B站", "YouTube", "头条", "推特", "Tumblr", "CSDN", "AcFun", "红果短剧", "百度文库", "道客巴巴", "视频直链", "通用网页"];
        let label = |st: &str| -> String {
            match st {
                "custom" => "自建接口", "native" => "内置接口", "detail" => "详情接口", "page" => "页面取数", "web" => "浏览器兜底", _ => st,
            }.to_string()
        };
        let fmt_one = |st: &Value| -> String {
            let s = st.get("strategy").and_then(|v| v.as_str()).unwrap_or("");
            let mut one = format!("{} 成{}/败{}", label(s),
                st.get("ok").and_then(|v| v.as_i64()).unwrap_or(0),
                st.get("fail").and_then(|v| v.as_i64()).unwrap_or(0));
            let cnt = st.get("msCount").and_then(|v| v.as_i64()).unwrap_or(0);
            let sum = st.get("msSum").and_then(|v| v.as_i64()).unwrap_or(0);
            if cnt > 0 {
                let sec = (sum as f64 / cnt as f64 / 100.0).round() / 10.0;
                one.push_str(&format!(" {}s", sec));
            }
            one
        };
        let mut lines: Vec<String> = Vec::new();
        for (i, k) in keys.iter().enumerate() {
            let parts: Vec<String> = list.iter().filter(|x| x.get("platform").and_then(|v| v.as_str()) == Some(*k)).map(&fmt_one).collect();
            if !parts.is_empty() { lines.push(format!("{}：{}", names[i], parts.join(" · "))); }
        }
        let mut seen: Vec<String> = keys.iter().map(|s| s.to_string()).collect();
        for x in &list {
            let pf = x.get("platform").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if pf.is_empty() || seen.contains(&pf) { continue; }
            seen.push(pf.clone());
            let parts: Vec<String> = list.iter().filter(|y| y.get("platform").and_then(|v| v.as_str()) == Some(pf.as_str())).map(&fmt_one).collect();
            if !parts.is_empty() { lines.push(format!("{}：{}", crate::parse::platform_label(&pf), parts.join(" · "))); }
        }
        json!({
            "total": total,
            "detail": lines.join("\n"),
            "diag": self.parse_diag_lines(30),
            "summary": if total > 0 { format!("已记录 {} 次解析，自动按成功率调整尝试顺序", total) } else { "暂无记录，解析时自动学习".to_string() }
        })
    }

    pub fn reset_parse_stats(&mut self) {
        self.root["parseStats"] = json!([]);
        self.root["parseDiag"] = json!([]);
        self.save_touch();
    }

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

pub fn sanitize_filename(name: &str) -> String {
    let mut s = String::new();
    for ch in name.chars() {
        if matches!(ch, '\\' | '/' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\r' | '\n' | '\t') {
            s.push(' ');
        } else { s.push(ch); }
    }
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// 清理文件名，行为与 src/main/ffmpeg.js cleanName 对齐（保留前 60 个字符）
pub fn clean_name_for_api(s: &str) -> String {
    let cleaned = sanitize_filename(s);
    let cut: String = cleaned.chars().take(60).collect();
    if cut.is_empty() { "output".to_string() } else { cut }
}

/// 把毫秒时间戳格式化为本地时区 HH:MM（macOS/Linux 用 date，Windows 用 PowerShell 太慢，退回 UTC+8 近似由前端无需精确）
fn local_hhmm(ms: i64) -> (String, String) {
    let secs = ms / 1000;
    // 以本机时区偏移计算：通过 chrono 不可用，这里按当地时间简单用系统 timezone 处理
    #[cfg(unix)]
    {
        use std::process::Command;
        if let Ok(o) = Command::new("date").args(["-r", &secs.to_string(), "+%H %M"]).output() {
            if o.status.success() {
                let s = String::from_utf8_lossy(&o.stdout);
                let mut it = s.split_whitespace();
                if let (Some(h), Some(m)) = (it.next(), it.next()) {
                    return (h.to_string(), m.to_string());
                }
            }
        }
    }
    // 兜底：按 UTC+8
    let local = secs + 8 * 3600;
    let h = (local / 3600) % 24;
    let m = (local % 3600) / 60;
    (format!("{:02}", h), format!("{:02}", m))
}

#[cfg(test)]
mod tests {
    use super::*;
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
}
