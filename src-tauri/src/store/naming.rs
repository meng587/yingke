/// 清理文件名中的非法路径字符并合并空白。
pub(super) fn sanitize_filename(name: &str) -> String {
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
pub(super) fn local_hhmm(ms: i64) -> (String, String) {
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
