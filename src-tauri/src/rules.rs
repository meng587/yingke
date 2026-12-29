// 映刻 · 解析规则热更新（对应 Electron 版 src/main/rules.js）
use std::fs;
use std::path::Path;
use std::sync::Mutex;

use regex::Regex;
use serde_json::{json, Value};
use tauri::Manager;

use crate::http;
use crate::store::now_ms;

const BUNDLED: &str = include_str!("../../parser-rules.json");
const SOURCES: [(&str, &str); 2] = [
    ("AtomGit", "https://api.atomgit.com/api/v5/repos/ZhangMC666/yingke/raw/parser-rules.json?ref=main"),
    ("GitHub", "https://raw.githubusercontent.com/meng587/yingke/main/parser-rules.json"),
];

#[derive(Default)]
pub struct RulesState {
    pub meta: Mutex<Value>,
}

fn cache_path(data_dir: &Path) -> std::path::PathBuf {
    data_dir.join("parser-rules.json")
}

fn validate_pack(raw: &str) -> Result<Value, String> {
    let obj: Value = serde_json::from_str(raw).map_err(|e| format!("规则包不是合法 JSON: {}", e))?;
    if !obj.is_object() { return Err("规则包不是 JSON 对象".into()); }
    if obj.get("schema").and_then(|v| v.as_i64()) != Some(1) {
        return Err(format!("不支持的规则包 schema: {}", obj.get("schema").map(|v| v.to_string()).unwrap_or_default()));
    }
    if !obj.get("platforms").map(|v| v.is_object()).unwrap_or(false) {
        return Err("规则包缺少 platforms".into());
    }
    Ok(obj)
}

/// 读取规则包：优先用户数据目录缓存，回退内置规则
pub fn load_pack(data_dir: &Path) -> (Value, String) {
    let cp = cache_path(data_dir);
    if let Ok(raw) = fs::read_to_string(&cp) {
        if let Ok(pack) = validate_pack(&raw) {
            return (pack, "在线规则".into());
        }
    }
    match validate_pack(BUNDLED) {
        Ok(p) => (p, "内置".into()),
        Err(_) => (json!({"schema": 1, "version": "", "platforms": {}}), "内置".into()),
    }
}

fn count_stats(pack: &Value) -> (usize, usize, usize) {
    let mut platforms = 0usize;
    let mut hosts = 0usize;
    let mut patterns = 0usize;
    if let Some(plats) = pack.get("platforms").and_then(|v| v.as_object()) {
        for (_, p) in plats {
            if !p.is_object() { continue; }
            platforms += 1;
            hosts += p.get("hosts").and_then(|v| v.as_array()).map(|a| a.len()).unwrap_or(0);
            for f in ["title", "author", "cover", "video", "images", "excludeVideo", "excludeImage"] {
                patterns += p.get(f).and_then(|v| v.as_array()).map(|a| a.len()).unwrap_or(0);
            }
        }
    }
    (platforms, hosts, patterns)
}

pub fn status(app: &tauri::AppHandle) -> Value {
    let data_dir = {
        let st = app.state::<crate::AppState>();
        let g = st.inner().store.lock().unwrap();
        g.data_dir.clone()
    };
    let (pack, source) = load_pack(&data_dir);
    let (pc, hc, ptc) = count_stats(&pack);
    let meta = app.state::<crate::AppState>().inner().rules.meta.lock().unwrap().clone();
    json!({
        "version": pack.get("version").and_then(|v| v.as_str()).unwrap_or("0"),
        "updatedAt": pack.get("updatedAt").and_then(|v| v.as_str()).unwrap_or(""),
        "source": source,
        "lastCheckAt": meta.get("lastCheckAt").and_then(|v| v.as_i64()).unwrap_or(0),
        "error": meta.get("error").and_then(|v| v.as_str()).unwrap_or(""),
        "notes": pack.get("notes").and_then(|v| v.as_str()).unwrap_or(""),
        "errors": [],
        "platformCount": pc, "hostCount": hc, "patternCount": ptc
    })
}

pub async fn check(app: &tauri::AppHandle) -> Value {
    let data_dir = {
        let st = app.state::<crate::AppState>();
        let g = st.inner().store.lock().unwrap();
        g.data_dir.clone()
    };
    let (old_pack, _) = load_pack(&data_dir);
    let before = old_pack.get("version").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let mut errors: Vec<String> = Vec::new();
    for (name, url) in SOURCES {
        let r = http::get_text(url, "yingke-rules/1.0", "", "", 15000).await;
        if !r.ok || !r.body.trim_start().starts_with('{') {
            errors.push(format!("{}: HTTP {}", name, if r.code == 0 { "err".to_string() } else { r.code.to_string() }));
            continue;
        }
        match validate_pack(&r.body) {
            Ok(pack) => {
                let _ = fs::create_dir_all(&data_dir);
                let cp = cache_path(&data_dir);
                let tmp = data_dir.join("parser-rules.json.tmp");
                let ver = pack.get("version").and_then(|v| v.as_str()).unwrap_or("0").to_string();
                let write_ok = fs::write(&tmp, r.body.as_bytes()).is_ok() && fs::rename(&tmp, &cp).is_ok();
                {
                    let mut meta = app.state::<crate::AppState>().inner().rules.meta.lock().unwrap();
                    *meta = json!({ "lastCheckAt": now_ms(), "error": "" });
                }
                let mut st = status(app);
                if !write_ok { st["error"] = json!("规则缓存写入失败"); }
                return json!({
                    "ok": write_ok,
                    "updated": ver != before,
                    "version": ver,
                    "source": name,
                    "status": st
                });
            }
            Err(e) => errors.push(format!("{}: {}", name, e)),
        }
    }
    {
        let mut meta = app.state::<crate::AppState>().inner().rules.meta.lock().unwrap();
        *meta = json!({ "lastCheckAt": now_ms(), "error": errors.join("；") });
    }
    json!({ "ok": false, "error": errors.join("；"), "status": status(app) })
}

/// 按域名查找规则（hosts 子串/后缀匹配）
pub fn rule_for_host(pack: &Value, host: &str) -> Option<(String, Value)> {
    let host = host.to_lowercase();
    if host.is_empty() { return None; }
    if let Some(plats) = pack.get("platforms").and_then(|v| v.as_object()) {
        for (key, p) in plats {
            if let Some(hosts) = p.get("hosts").and_then(|v| v.as_array()) {
                for h in hosts {
                    if let Some(h) = h.as_str() {
                        let h = h.trim().trim_start_matches("http://").trim_start_matches("https://").split('/').next().unwrap_or("").to_lowercase();
                        if !h.is_empty() && (host == h || host.ends_with(&format!(".{}", h))) {
                            return Some((key.clone(), p.clone()));
                        }
                    }
                }
            }
        }
    }
    None
}

/// 对网页正文运行某条规则的正则，返回所有捕获（第一组）
pub fn rule_captures(body: &str, rule: &Value, field: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    if let Some(pats) = rule.get(field).and_then(|v| v.as_array()) {
        for p in pats {
            if let Some(pat) = p.as_str() {
                if pat.len() > 500 { continue; }
                if let Ok(re) = Regex::new(pat) {
                    let mut hit_any = false;
                    for c in re.captures_iter(body) {
                        if let Some(m) = c.get(1) {
                            let s = m.as_str().trim().to_string();
                            if !s.is_empty() && s.chars().count() <= 2048 {
                                hit_any = true;
                                if !out.contains(&s) { out.push(s); }
                                if out.len() >= 24 { return out; }
                            }
                        }
                    }
                    if hit_any && field != "images" { break; }
                }
            }
        }
    }
    out
}

pub fn is_excluded(url: &str, rule: &Value, field: &str) -> bool {
    if let Some(pats) = rule.get(field).and_then(|v| v.as_array()) {
        for p in pats {
            if let Some(pat) = p.as_str() {
                if let Ok(re) = Regex::new(pat) {
                    if re.is_match(url) { return true; }
                }
            }
        }
    }
    false
}

/// 下载策略（UA / Referer）
pub fn download_policy(data_dir: &Path, host: &str) -> Option<(String, String)> {
    let (pack, _) = load_pack(data_dir);
    let (_, rule) = rule_for_host(&pack, host)?;
    let dl = rule.get("download")?;
    let ua = dl.get("ua").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let referer = dl.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if ua.is_empty() && referer.is_empty() { None } else { Some((ua, referer)) }
}
#[cfg(test)]
mod tests {
    use super::*;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let n = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let d = std::env::temp_dir().join(format!("yk-rules-{}-{}-{}", tag, std::process::id(), n));
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn sample_pack() -> Value {
        json!({
            "schema": 1,
            "version": "v-test",
            "platforms": {
                "bilibili": {
                    "hosts": ["bilibili.com", "https://b23.tv/"],
                    "title": [r#"<title>([^<]+)</title>"#],
                    "excludeVideo": ["preview\\.mp4"]
                }
            }
        })
    }

    #[test]
    fn validate_pack_checks_schema_and_platforms() {
        assert!(validate_pack(&sample_pack().to_string()).is_ok());
        assert!(validate_pack("not-json").is_err());
        assert!(validate_pack(r#"{"schema":2,"platforms":{}}"#).is_err());
        assert!(validate_pack(r#"{"schema":1}"#).is_err());
        assert!(validate_pack("[]").is_err());
    }

    #[test]
    fn bundled_rules_are_valid_and_countable() {
        let pack = validate_pack(BUNDLED).expect("bundled parser-rules.json should be valid");
        let (platforms, hosts, patterns) = count_stats(&pack);
        assert!(platforms > 0);
        assert!(hosts > 0);
        assert!(patterns > 0);
    }

    #[test]
    fn load_pack_prefers_valid_cache_and_falls_back_on_bad_cache() {
        let dir = temp_dir("load");
        let (bundled, source) = load_pack(&dir);
        assert_eq!(source, "内置");
        assert!(validate_pack(&bundled.to_string()).is_ok());

        fs::write(dir.join("parser-rules.json"), "{bad").unwrap();
        let (_, source) = load_pack(&dir);
        assert_eq!(source, "内置");

        fs::write(dir.join("parser-rules.json"), sample_pack().to_string()).unwrap();
        let (pack, source) = load_pack(&dir);
        assert_eq!(source, "在线规则");
        assert_eq!(pack["version"], "v-test");
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn rule_for_host_matches_exact_and_subdomain_only() {
        let pack = sample_pack();
        let hit = rule_for_host(&pack, "WWW.BILIBILI.COM").expect("subdomain should match");
        assert_eq!(hit.0, "bilibili");
        assert!(rule_for_host(&pack, "bilibili.com").is_some());
        assert!(rule_for_host(&pack, "b23.tv").is_some());
        assert!(rule_for_host(&pack, "evilbilibili.com").is_none());
        assert!(rule_for_host(&pack, "").is_none());
    }

    #[test]
    fn rule_captures_dedupes_and_excludes() {
        let pack = sample_pack();
        let rule = &pack["platforms"]["bilibili"];
        let body = "<title>Hello</title><title>Hello</title><title>World</title>";
        let caps = rule_captures(body, rule, "title");
        assert_eq!(caps, vec!["Hello".to_string(), "World".to_string()]);
        assert!(is_excluded("https://a.com/preview.mp4", rule, "excludeVideo"));
        assert!(!is_excluded("https://a.com/main.mp4", rule, "excludeVideo"));
        assert!(rule_captures("nothing", rule, "missing").is_empty());
    }
}
