use std::fs;
use std::path::Path;

use regex::Regex;
use serde::{Deserialize, Serialize};

/* ---------------- 字幕解析 / 生成 ---------------- */
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Cue {
    #[serde(rename = "t0Ms")]
    pub t0_ms: i64,
    #[serde(rename = "t1Ms")]
    pub t1_ms: i64,
    pub text: String,
}

fn parse_sub_time(s: &str) -> i64 {
    let re = Regex::new(r"(\d+):(\d{1,2}):(\d{1,2})[.,](\d{1,3})").unwrap();
    let caps = match re.captures(s) { Some(c) => c, None => return -1 };
    let h: i64 = caps[1].parse().unwrap_or(0);
    let m: i64 = caps[2].parse().unwrap_or(0);
    let sec: i64 = caps[3].parse().unwrap_or(0);
    let frac = &caps[4];
    let mut ms: i64 = frac.parse().unwrap_or(0);
    match frac.len() {
        2 => ms *= 10,
        1 => ms *= 100,
        _ => {}
    }
    ((h * 3600 + m * 60 + sec) * 1000) + ms
}

fn clean_sub_text(t: &str) -> String {
    let re_brace = Regex::new(r"\{[^}]*\}").unwrap();
    let re_tag = Regex::new(r"<[^>]+>").unwrap();
    let s = re_brace.replace_all(t, "");
    let s = re_tag.replace_all(&s, "");
    let s = s.replace("\\N", "\n").replace("\\n", "\n").replace("\\h", " ");
    s.trim().to_string()
}

pub fn parse_subtitle_file(file: &str) -> Vec<Cue> {
    let mut raw = match fs::read_to_string(file) { Ok(s) => s, Err(_) => return Vec::new() };
    if raw.starts_with('\u{feff}') { raw = raw.trim_start_matches('\u{feff}').to_string(); }
    raw = raw.replace("\r\n", "\n").replace('\r', "\n");
    let ext = Path::new(file).extension().and_then(|s| s.to_str()).unwrap_or("").to_lowercase();
    let mut cues: Vec<Cue> = Vec::new();
    if ext == "ass" || ext == "ssa" || raw.contains("[Events]") {
        let mut section = String::new();
        let mut fmt: Option<Vec<String>> = None;
        let re_sec = Regex::new(r"^\[(.+)\]$").unwrap();
        for line in raw.split('\n') {
            if let Some(c) = re_sec.captures(line.trim()) {
                section = c[1].to_lowercase();
                continue;
            }
            if section != "events" { continue; }
            if line.to_lowercase().starts_with("format") && line.contains(':') {
                let rest = &line[line.find(':').unwrap() + 1..];
                fmt = Some(rest.split(',').map(|x| x.trim().to_lowercase()).collect());
                continue;
            }
            if !line.to_lowercase().starts_with("dialogue") || !line.contains(':') { continue; }
            let rest = &line[line.find(':').unwrap() + 1..];
            let parts: Vec<&str> = rest.split(',').collect();
            let (mut si, mut ei, mut ti) = (1usize, 2usize, 9usize);
            if let Some(f) = &fmt {
                let a = f.iter().position(|x| x == "start");
                let b = f.iter().position(|x| x == "end");
                let c = f.iter().position(|x| x == "text");
                if let (Some(a), Some(b), Some(c)) = (a, b, c) { si = a; ei = b; ti = c; }
            }
            if parts.len() <= ti.max(ei).max(si) { continue; }
            let t0 = parse_sub_time(parts[si]);
            let t1 = parse_sub_time(parts[ei]);
            let text = clean_sub_text(&parts[ti..].join(","));
            if t0 >= 0 && t1 > t0 && !text.is_empty() {
                cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
            }
        }
        cues.sort_by_key(|c| c.t0_ms);
        return cues;
    }
    // SRT / VTT：按空行分块，找含 --> 的时间行
    let re_blank = Regex::new(r"\n{2,}").unwrap();
    for blk in re_blank.split(&raw) {
        let lines: Vec<&str> = blk.split('\n').map(|x| x.trim()).collect();
        let ti = lines.iter().position(|l| l.contains("-->"));
        let ti = match ti { Some(i) => i, None => continue };
        let tp: Vec<&str> = lines[ti].split("-->").collect();
        if tp.len() < 2 { continue; }
        let t0 = parse_sub_time(tp[0]);
        let t1 = parse_sub_time(tp[1]);
        let text = clean_sub_text(&lines[ti + 1..].join("\n"));
        if t0 >= 0 && t1 > t0 && !text.is_empty() {
            cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
        }
    }
    cues.sort_by_key(|c| c.t0_ms);
    cues
}

fn pad2(n: i64) -> String { format!("{:02}", n) }
fn pad3(n: i64) -> String { format!("{:03}", n) }

fn srt_time(ms: i64) -> String {
    let v = ms.max(0);
    let hr = v / 3_600_000;
    let min = (v / 60_000) % 60;
    let sec = (v / 1000) % 60;
    let frac = v % 1000;
    format!("{}:{}:{},{}", pad2(hr), pad2(min), pad2(sec), pad3(frac))
}

pub fn serialize_srt(cues: &[Cue]) -> String {
    let mut out = String::new();
    let mut idx = 1;
    for c in cues {
        if c.t0_ms < 0 || c.t1_ms <= c.t0_ms || c.text.trim().is_empty() { continue; }
        let text = c.text.replace('\r', "").trim().to_string();
        out.push_str(&format!("{}\n{} --> {}\n{}\n\n", idx, srt_time(c.t0_ms), srt_time(c.t1_ms), text));
        idx += 1;
    }
    out
}

fn ass_time(ms: i64) -> String {
    let v = ms.max(0);
    let cs = (v / 10) % 100;
    let sec = (v / 1000) % 60;
    let min = (v / 60_000) % 60;
    let hr = v / 3_600_000;
    format!("{}:{}:{}.{}", hr, pad2(min), pad2(sec), pad2(cs))
}

pub fn build_ass(cues: &[Cue], disp_w: i64, disp_h: i64, font_size: i64, pos_ratio: Option<f64>, pos: Option<i64>) -> String {
    let w = (if disp_w <= 0 { 1280 } else { disp_w }) & !1;
    let h = (if disp_h <= 0 { 720 } else { disp_h }) & !1;
    let fs = font_size.clamp(12, 48);
    let font_px = ((fs as f64 * h as f64 / 1080.0).round() as i64).max(8);
    let ratio = match pos_ratio {
        Some(r) if r > 0.03 && r < 0.99 => r,
        _ => match pos.unwrap_or(2).clamp(0, 2) {
            0 => 0.10,
            1 => 0.50,
            _ => 0.90,
        },
    };
    let font_name = if cfg!(windows) { "Microsoft YaHei" } else { "PingFang SC" };
    let outline = ((font_px as f64 * 0.10).round() as i64).max(1);
    let margin_lr = (w as f64 * 0.05).round() as i64;
    let cx = (w as f64 / 2.0).round() as i64;
    let cy = (h as f64 * ratio).round() as i64;
    let mut out = format!(
        "[Script Info]\nScriptType: v4.00+\nPlayResX: {}\nPlayResY: {}\nWrapStyle: 0\nScaledBorderAndShadow: yes\nYCbCr Matrix: TV.709\n\n[V4+ Styles]\nFormat: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\nStyle: Default,{},{},&H00FFFFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,{},0,5,{},{},0,1\n\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n",
        w, h, font_name, font_px, outline, margin_lr, margin_lr
    );
    let mut n = 0;
    for c in cues {
        if n >= 900 { break; }
        let text = c.text.trim();
        if text.is_empty() || c.t1_ms <= c.t0_ms { continue; }
        let body = text.replace('\r', "").replace('\n', "\\N");
        out.push_str(&format!("Dialogue: 0,{},{},Default,,0,0,0,,{{\\an5\\pos({},{})}}{}\n", ass_time(c.t0_ms), ass_time(c.t1_ms), cx, cy, body));
        n += 1;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::path::PathBuf;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_file(tag: &str, ext: &str) -> PathBuf {
        let n = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let d = std::env::temp_dir().join(format!("yk-ffmpeg-{}-{}-{}", tag, std::process::id(), n));
        fs::create_dir_all(&d).unwrap();
        d.join(format!("sub.{}", ext))
    }

    #[test]
    fn parse_super_title_and_ass_cues() {
        let srt = temp_file("srt", "srt");
        fs::write(&srt, "\u{feff}1\r\n00:00:01,500 --> 00:00:03,250\r\n<b>第一句</b>\r\n\r\n2\r\n00:00:04.000 --> 00:00:05.000\r\n{\\an8}第二句\\N换行\r\n").unwrap();
        let cues = parse_subtitle_file(srt.to_str().unwrap());
        assert_eq!(cues.len(), 2);
        assert_eq!((cues[0].t0_ms, cues[0].t1_ms, cues[0].text.as_str()), (1500, 3250, "第一句"));
        assert_eq!((cues[1].t0_ms, cues[1].t1_ms), (4000, 5000));
        assert_eq!(cues[1].text, "第二句\n换行");
        let _ = fs::remove_dir_all(srt.parent().unwrap());

        let ass = temp_file("ass", "ass");
        fs::write(&ass, "[Script Info]\nTitle: t\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,你好,世界\nDialogue: 0,0:00:04.00,0:00:03.00,Default,,0,0,0,,倒序忽略\n").unwrap();
        let cues = parse_subtitle_file(ass.to_str().unwrap());
        assert_eq!(cues.len(), 1);
        assert_eq!((cues[0].t0_ms, cues[0].t1_ms, cues[0].text.as_str()), (1000, 2500, "你好,世界"));
        let _ = fs::remove_dir_all(ass.parent().unwrap());
    }

    #[test]
    fn serialize_srt_skips_invalid_and_formats_time() {
        let cues = vec![
            Cue { t0_ms: 500, t1_ms: 1250, text: "Hello".into() },
            Cue { t0_ms: 2000, t1_ms: 2000, text: "bad".into() },
            Cue { t0_ms: 3000, t1_ms: 4000, text: "   ".into() },
            Cue { t0_ms: 3_600_001, t1_ms: 3_600_999, text: "tail\nline".into() },
        ];
        let out = serialize_srt(&cues);
        assert!(out.contains("1\n00:00:00,500 --> 00:00:01,250\nHello\n\n"));
        assert!(out.contains("2\n01:00:00,001 --> 01:00:00,999\ntail\nline\n\n"));
        assert!(!out.contains("bad"));
    }

    #[test]
    fn build_ass_contains_expected_geometry_and_escaped_text() {
        let cues = vec![Cue { t0_ms: 1000, t1_ms: 2500, text: "第一行\nSecond".into() }];
        let ass = build_ass(&cues, 1920, 1080, 24, Some(0.9), None);
        assert!(ass.contains("PlayResX: 1920\nPlayResY: 1080"));
        assert!(ass.contains("\\an5\\pos(960,972)"));
        assert!(ass.contains("Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,{\\an5\\pos(960,972)}第一行\\NSecond"));
        assert!(ass.contains("TV.709"));

        let fallback = build_ass(&[], 0, 0, 999, Some(2.0), Some(1));
        assert!(fallback.contains("PlayResX: 1280\nPlayResY: 720"));
        let line = build_ass(&cues, 1280, 720, 48, None, Some(1)).lines().find(|l| l.starts_with("Dialogue:")).unwrap().to_string();
        assert!(line.contains("\\pos(640,360)"));

        let bad_pos = build_ass(&cues, 1280, 720, 24, Some(1.5), Some(0));
        assert!(bad_pos.contains("\\pos(640,72)"));
    }

    #[test]
    fn clean_sub_text_strips_ass_tags_and_preserves_missing_delimiter() {
        let c = Cue { t0_ms: 0, t1_ms: 1000, text: clean_sub_text("{\\b1}<i>Hi</i>\\Nworld\\h!") };
        assert_eq!(c.text, "Hi\nworld !");
    }
}
