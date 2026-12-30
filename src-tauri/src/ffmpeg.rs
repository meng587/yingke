mod filter;
mod process;
mod subtitle;

pub use filter::{build_hdr_filters, hdr_kind_of_transfer};
pub use process::{resolve_bin, run_ff, Jobs, RunOpts, RunResult};
pub use subtitle::{build_ass, parse_subtitle_file, serialize_srt, Cue};

use std::path::{Path, PathBuf};
use std::process::Stdio;

use serde_json::{json, Value};
use tokio::process::Command;

fn to_f64(v: Option<&Value>) -> f64 {
    match v {
        Some(Value::Number(n)) => n.as_f64().unwrap_or(0.0),
        Some(Value::String(s)) => s.parse::<f64>().unwrap_or(0.0),
        _ => 0.0,
    }
}

fn str_of<'a>(v: &'a Value, key: &str) -> &'a str {
    v.get(key).and_then(|x| x.as_str()).unwrap_or("")
}

pub async fn probe(file: &str) -> Value {
    if !Path::new(file).exists() {
        return json!({ "ok": false, "error": "文件不存在" });
    }
    let bin = resolve_bin("ffprobe");
    let out = Command::new(&bin)
        .args(["-v", "error", "-print_format", "json", "-show_format", "-show_streams", file])
        .stdin(Stdio::null())
        .output()
        .await;
    let out = match out {
        Ok(o) => o,
        Err(e) => return json!({ "ok": false, "error": format!("ffprobe 启动失败: {}", e) }),
    };
    let text = String::from_utf8_lossy(&out.stdout).to_string();
    let err = String::from_utf8_lossy(&out.stderr).to_string();
    let j: Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(e) => {
            let msg: String = err.chars().rev().take(200).collect::<String>().chars().rev().collect();
            return json!({ "ok": false, "error": format!("ffprobe 解析失败 {}", if msg.is_empty() { e.to_string() } else { msg }) });
        }
    };
    let fmt = j.get("format").cloned().unwrap_or_else(|| json!({}));
    let streams = j.get("streams").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let v = streams.iter().find(|s| str_of(s, "codec_type") == "video").cloned();
    let a = streams.iter().find(|s| str_of(s, "codec_type") == "audio").cloned();

    let mut width = v.as_ref().map(|s| to_f64(s.get("width")) as i64).unwrap_or(0);
    let mut height = v.as_ref().map(|s| to_f64(s.get("height")) as i64).unwrap_or(0);
    let mut rotation = 0.0f64;
    if let Some(vv) = &v {
        if let Some(tags) = vv.get("tags") {
            if let Some(r) = tags.get("rotate") {
                rotation = to_f64(Some(r));
            }
        }
        if let Some(sd) = vv.get("side_data_list").and_then(|x| x.as_array()) {
            for item in sd {
                if let Some(r) = item.get("rotation") {
                    rotation = to_f64(Some(r));
                }
            }
        }
        if width == 0 || height == 0 {
            if let Some(st) = vv.get("width") { width = to_f64(Some(st)) as i64; }
            if let Some(st) = vv.get("height") { height = to_f64(Some(st)) as i64; }
        }
    }
    let mut fps = 0.0f64;
    if let Some(vv) = &v {
        if let Some(rfr) = vv.get("r_frame_rate").and_then(|x| x.as_str()) {
            let parts: Vec<&str> = rfr.split('/').collect();
            let n = parts.get(0).and_then(|x| x.parse::<f64>().ok()).unwrap_or(0.0);
            let d = parts.get(1).and_then(|x| x.parse::<f64>().ok()).unwrap_or(1.0);
            if d > 0.0 && n > 0.0 { fps = ((n / d) * 100.0).round() / 100.0; }
        }
    }
    let audio_bitrate = a.as_ref().map(|s| to_f64(s.get("bit_rate")) as i64).unwrap_or(0);
    let rot_abs = rotation.abs() as i64;
    let display_width = if rot_abs == 90 || rot_abs == 270 { height } else { width };
    let display_height = if rot_abs == 90 || rot_abs == 270 { width } else { height };

    let duration = {
        let fd = to_f64(fmt.get("duration"));
        if fd > 0.0 { fd } else { v.as_ref().map(|x| to_f64(x.get("duration"))).unwrap_or(0.0) }
    };

    json!({
        "ok": true,
        "duration": duration,
        "size": to_f64(fmt.get("size")) as i64,
        "bitrate": to_f64(fmt.get("bit_rate")) as i64,
        "width": width, "height": height,
        "rotation": rotation as i64,
        "displayWidth": display_width, "displayHeight": display_height,
        "fps": fps,
        "videoCodec": v.as_ref().map(|x| str_of(x, "codec_name")).unwrap_or(""),
        "audioCodec": a.as_ref().map(|x| str_of(x, "codec_name")).unwrap_or(""),
        "pixFmt": v.as_ref().map(|x| str_of(x, "pix_fmt")).unwrap_or(""),
        "colorTransfer": v.as_ref().map(|x| str_of(x, "color_transfer")).unwrap_or(""),
        "colorPrimaries": v.as_ref().map(|x| str_of(x, "color_primaries")).unwrap_or(""),
        "colorSpace": v.as_ref().map(|x| str_of(x, "color_space")).unwrap_or(""),
        "colorRange": v.as_ref().map(|x| str_of(x, "color_range")).unwrap_or(""),
        "hasVideo": v.is_some(), "hasAudio": a.is_some(),
        "sampleRate": a.as_ref().map(|x| to_f64(x.get("sample_rate")) as i64).unwrap_or(0),
        "channels": a.as_ref().map(|x| to_f64(x.get("channels")) as i64).unwrap_or(0),
        "audioBitrate": audio_bitrate,
        "videoBitrate": v.as_ref().map(|x| to_f64(x.get("bit_rate")) as i64).unwrap_or(0)
    })
}


fn preview_frame_args(file: &str, time_sec: f64, out_path: &str, transfer: &str) -> Vec<String> {
    let kind = hdr_kind_of_transfer(transfer);
    let mut parts: Vec<String> = Vec::new();
    if !kind.is_empty() { parts.push(build_hdr_filters(kind)); }
    parts.push("scale=960:-2".into());
    if out_path.to_lowercase().ends_with(".jpg") || out_path.to_lowercase().ends_with(".jpeg") {
        parts.push("format=yuvj420p".into());
    }
    vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-vf".into(), parts.join(","),
        "-q:v".into(), "3".into(),
        out_path.to_string(),
    ]
}

pub async fn preview_frame(file: &str, time_sec: f64, out_path: &str, transfer: &str) -> bool {
    let args = preview_frame_args(file, time_sec, out_path, transfer);
    let r = run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await;
    r.ok
}

fn frame_args(file: &str, time_sec: f64, out_path: &str) -> Vec<String> {
    vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-vf".into(), "scale=640:-2".into(),
        "-q:v".into(), "4".into(),
        out_path.to_string(),
    ]
}

pub async fn frame(file: &str, time_sec: f64, out_path: &str) -> bool {
    let args = frame_args(file, time_sec, out_path);
    run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await.ok
}

fn frame_full_args(file: &str, time_sec: f64, out_path: &str) -> Vec<String> {
    let mut args = vec![
        "-ss".into(), format!("{:.3}", time_sec.max(0.0)),
        "-i".into(), file.to_string(),
        "-frames:v".into(), "1".into(),
        "-an".into(),
    ];
    if out_path.to_lowercase().ends_with(".png") {
        args.push("-compression_level".into());
        args.push("3".into());
    } else {
        args.push("-q:v".into());
        args.push("2".into());
    }
    args.push(out_path.to_string());
    args
}

pub async fn frame_full(file: &str, time_sec: f64, out_path: &str) -> RunResult {
    let args = frame_full_args(file, time_sec, out_path);
    run_ff(args, RunOpts { out_file: Some(PathBuf::from(out_path)), ..Default::default() }).await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn preview_frame_args_apply_hdr_and_jpeg_format() {
        let jpg = preview_frame_args("in.mp4", 12.3456, "/tmp/cover.JPG", "SMPTE2084");
        assert_eq!(&jpg[0..4], &["-ss", "12.346", "-i", "in.mp4"]);
        assert!(jpg.iter().any(|a| a.contains("colorchannelmixer")), "HDR 片段应注入色调映射");
        let vf = jpg.iter().position(|a| a == "-vf").unwrap();
        assert!(jpg[vf + 1].contains("scale=960:-2"));
        assert!(jpg[vf + 1].ends_with("format=yuvj420p"));
        assert_eq!(jpg.last().unwrap(), "/tmp/cover.JPG");

        let png = preview_frame_args("in.mp4", 0.0, "/tmp/cover.png", "bt709");
        let vf = png.iter().position(|a| a == "-vf").unwrap();
        assert_eq!(png[vf + 1], "scale=960:-2");
    }

    #[test]
    fn frame_args_use_preview_scale_and_timestamp() {
        let args = frame_args("in.mp4", 3.5, "/tmp/f.jpg");
        assert_eq!(&args[0..4], &["-ss", "3.500", "-i", "in.mp4"]);
        let vf = args.iter().position(|a| a == "-vf").unwrap();
        assert_eq!(args[vf + 1], "scale=640:-2");
        assert_eq!(args[args.len() - 1], "/tmp/f.jpg");
    }

    #[test]
    fn frame_full_args_pick_png_or_jpeg_encoder_options() {
        let png = frame_full_args("in.mp4", 1.0, "/tmp/frame.png");
        assert!(png.windows(2).any(|w| w == ["-compression_level", "3"]));
        assert!(!png.contains(&"-q:v".to_string()));
        let jpg = frame_full_args("in.mp4", 1.0, "/tmp/frame.jpg");
        assert!(jpg.windows(2).any(|w| w == ["-q:v", "2"]));
        assert!(!jpg.contains(&"-compression_level".to_string()));
        assert_eq!(png.last().unwrap(), "/tmp/frame.png");
    }
}
