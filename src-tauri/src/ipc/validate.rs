// IPC 参数与路径校验：集中处理空路径、不存在文件、URL 协议、缓存键与建议文件名。
use std::path::{Path, PathBuf};

use serde_json::json;

use crate::store::{clean_name_for_api, now_ms};

/// 文件必须存在且为普通文件（不是目录）。
pub fn existing_file(path: &str, missing_msg: &str) -> Result<PathBuf, String> {
    let raw = path.trim();
    if raw.is_empty() {
        return Err(missing_msg.to_string());
    }
    let p = PathBuf::from(raw);
    if !p.is_file() {
        return Err(missing_msg.to_string());
    }
    Ok(p)
}

/// 路径存在（文件或目录均可）。
#[cfg(test)]
pub fn existing_path(path: &str, missing_msg: &str) -> Result<PathBuf, String> {
    let raw = path.trim();
    if raw.is_empty() {
        return Err(missing_msg.to_string());
    }
    let p = PathBuf::from(raw);
    if !p.exists() {
        return Err(missing_msg.to_string());
    }
    Ok(p)
}

pub fn is_existing_path(path: &str) -> bool {
    let raw = path.trim();
    !raw.is_empty() && Path::new(raw).exists()
}

/// 只允许 http/https 链接，其余协议（file://、javascript: 等）一律拒绝。
pub fn http_url(raw: &str) -> Result<String, String> {
    let s = raw.trim();
    if s.is_empty() {
        return Err("链接不能为空".into());
    }
    let parsed = url::Url::parse(s).map_err(|_| "链接格式无效".to_string())?;
    match parsed.scheme() {
        "http" | "https" => Ok(s.to_string()),
        _ => Err("仅支持 http/https 链接".into()),
    }
}

/// 缓存文件名键：仅允许字母、数字、下划线、短横线，最长 64 字符；不合规则使用时间戳兜底。
pub fn cache_key(raw: Option<&str>, fallback_prefix: &str) -> String {
    if let Some(v) = raw {
        let t = v.trim();
        if !t.is_empty()
            && t.len() <= 64
            && t.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-')
        {
            return t.to_string();
        }
    }
    format!("{}{}", fallback_prefix, now_ms())
}

/// 建议保存文件名：去掉路径分隔符与非法字符，空值回退到 fallback。
pub fn suggested_name(raw: &str, fallback: &str) -> String {
    let t = raw.trim();
    if t.is_empty() {
        return clean_name_for_api(fallback);
    }
    clean_name_for_api(t)
}

/// 命令层通用的失败 JSON 结果。
pub fn fail_json(error: impl Into<String>) -> serde_json::Value {
    json!({ "ok": false, "error": error.into() })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn existing_file_rejects_empty_missing_and_directory() {
        assert_eq!(existing_file("", "源文件不存在").unwrap_err(), "源文件不存在");
        assert_eq!(existing_file("   ", "源文件不存在").unwrap_err(), "源文件不存在");
        let missing = std::env::temp_dir().join("yingke-validate-not-exists-xyz");
        let _ = std::fs::remove_file(&missing);
        assert!(existing_file(&missing.to_string_lossy(), "源文件不存在").is_err());

        let dir = std::env::temp_dir();
        assert!(existing_file(&dir.to_string_lossy(), "源文件不存在").is_err());
        assert!(existing_path(&dir.to_string_lossy(), "目录不存在").is_ok());

        let f = std::env::temp_dir().join("yingke-validate-file.tmp");
        std::fs::write(&f, b"ok").unwrap();
        assert_eq!(existing_file(&f.to_string_lossy(), "源文件不存在").unwrap(), f);
        let _ = std::fs::remove_file(&f);
    }

    #[test]
    fn http_url_only_accepts_http_and_https() {
        assert_eq!(http_url(" https://example.com/a ").unwrap(), "https://example.com/a");
        assert!(http_url("http://127.0.0.1:8080/x").is_ok());
        assert!(http_url("file:///etc/passwd").is_err());
        assert!(http_url("javascript:alert(1)").is_err());
        assert!(http_url("").is_err());
        assert!(http_url("not a url").is_err());
    }

    #[test]
    fn cache_key_blocks_path_traversal_and_bad_chars() {
        assert_eq!(cache_key(Some("abc_123-X"), "x"), "abc_123-X");
        let bad = cache_key(Some("../../etc/passwd"), "x");
        assert!(!bad.contains('/') && !bad.contains('.'));
        let slash = cache_key(Some("a/b"), "th");
        assert!(slash.starts_with("th"));
        assert!(cache_key(Some("a b"), "th_").starts_with("th_"));
        assert!(cache_key(Some(&"a".repeat(65)), "th_").starts_with("th_"));
        assert!(cache_key(None, "th_").starts_with("th_"));
    }

    #[test]
    fn suggested_name_strips_paths_and_keeps_extension() {
        assert_eq!(suggested_name("clip.mp4", "fallback.mp4"), "clip.mp4");
        assert_eq!(suggested_name("  ", "fallback.mp4"), "fallback.mp4");
        assert_eq!(suggested_name("../evil/name.txt", "fallback.txt"), ".. evil name.txt");
        assert_eq!(suggested_name("a\nb\tc", "fallback"), "a b c");
    }
}