// 剪辑导出真实样片回归：使用本机 ffmpeg 生成样片并走完整 do_editor 流程。
// 覆盖：多段剪切 + 留缝 + 变速、画幅裁剪 + 旋转 + 镜像、滤镜 + 调色、
// 普通文字 + 旋转文字 + 时间段、画中画、BGM 淡入淡出 + 自动闪避、编码与音画完整性。
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command as StdCommand;

use serde_json::{json, Value};

use crate::ffmpeg::{self, Jobs};
use crate::media::run_tool_opt;

fn gen_video(path: &Path, w: u32, h: u32, fps: u32, dur: &str, freq: &str) {
    let bin = ffmpeg::resolve_bin("ffmpeg");
    let vf = format!("testsrc2=size={}x{}:rate={}:duration={}", w, h, fps, dur);
    let af = format!("sine=frequency={}:duration={}", freq, dur);
    let p = path.to_string_lossy().to_string();
    let out = StdCommand::new(bin).args([
        "-y", "-loglevel", "error",
        "-f", "lavfi", "-i", &vf,
        "-f", "lavfi", "-i", &af,
        "-ac", "2", "-ar", "48000",
        "-c:v", "libx264", "-preset", "ultrafast", "-crf", "28", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-b:a", "128k", "-shortest", &p,
    ]).output().expect("启动 ffmpeg 生成样片失败");
    assert!(out.status.success(), "生成样片失败: {}", String::from_utf8_lossy(&out.stderr));
}

fn gen_bgm(path: &Path) {
    let bin = ffmpeg::resolve_bin("ffmpeg");
    let p = path.to_string_lossy().to_string();
    let out = StdCommand::new(bin).args([
        "-y", "-loglevel", "error",
        "-f", "lavfi", "-i", "sine=frequency=880:duration=2",
        "-ac", "2", "-c:a", "pcm_s16le", &p,
    ]).output().expect("启动 ffmpeg 生成 BGM 失败");
    assert!(out.status.success(), "生成 BGM 失败: {}", String::from_utf8_lossy(&out.stderr));
}

fn mean_volume_db(bin: &Path, file: &str) -> f64 {
    let o = StdCommand::new(bin).args([
        "-hide_banner", "-i", file, "-vn", "-af", "volumedetect", "-f", "null", "-",
    ]).output().expect("volumedetect 失败");
    let err = String::from_utf8_lossy(&o.stderr);
    let line = err.lines().find(|l| l.contains("mean_volume:")).unwrap_or("");
    let val = line.split("mean_volume:").nth(1).unwrap_or("").trim().split_whitespace().next().unwrap_or("");
    val.parse::<f64>().unwrap_or(f64::NEG_INFINITY)
}

fn frame_avg_gray(bin: &Path, file: &str, ss: f64) -> f64 {
    let o = StdCommand::new(bin).args([
        "-v", "error", "-ss", &format!("{:.3}", ss), "-i", file,
        "-frames:v", "1", "-vf", "scale=16:16,format=gray", "-f", "rawvideo", "-",
    ]).output().expect("抽帧失败");
    assert!(o.status.success(), "抽帧失败: {}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(o.stdout.len(), 16 * 16, "抽帧输出尺寸异常");
    let sum: u32 = o.stdout.iter().map(|b| *b as u32).sum();
    sum as f64 / 256.0
}

#[tokio::test]
async fn editor_full_export_real_sample() {
    let root: PathBuf = std::env::temp_dir().join(format!("yk-editor-e2e-{}-{}", std::process::id(), crate::store::now_ms()));
    let out_dir = root.join("out");
    let tmp_dir = root.join("tmp");
    fs::create_dir_all(&out_dir).unwrap();
    fs::create_dir_all(&tmp_dir).unwrap();

    let sample = root.join("sample.mp4");
    let pip = root.join("pip.mp4");
    let bgm = root.join("bgm.wav");
    gen_video(&sample, 1280, 720, 30, "8", "440");
    gen_video(&pip, 640, 360, 25, "3", "660");
    gen_bgm(&bgm);

    let sample_s = sample.to_string_lossy().to_string();
    let pip_s = pip.to_string_lossy().to_string();
    let bgm_s = bgm.to_string_lossy().to_string();
    let jobs = Jobs::default();

    let payload = json!({
        "tool": "editor",
        "params": {
            "input": sample_s.clone(),
            "name": "全链路回归",
            "segments": [
                { "s": 0, "e": 2.5, "gapBeforeMs": 0 },
                { "s": 4.0, "e": 7.0, "gapBeforeMs": 500 }
            ],
            "speed": 1.5,
            "resolution": "480",
            "allowUpscale": false,
            "fps": 25,
            "bitrate": "high",
            "cropRatio": "3:4",
            "rotate": 90,
            "mirror": true,
            "filterKey": "vivid",
            "filterStrength": 80,
            "adjust": { "brightness": 0.05, "contrast": 10, "saturation": 8 },
            "texts": [
                { "text": "映刻 E2E 测试", "x": 0.5, "y": 0.5, "size": 0.07, "color": "#FFD84D",
                  "outline": true, "bgOn": true, "startMs": 0, "endMs": 1500, "rot": 0 },
                { "text": "旋转字幕", "x": 0.5, "y": 0.8, "size": 0.05, "color": "#FFFFFF",
                  "outline": false, "bgOn": false, "startMs": 300, "endMs": 1400, "rot": 15 }
            ],
            "pips": [
                { "path": pip_s, "x": 0.7, "y": 0.06, "scale": 0.25, "startMs": 500, "endMs": 1500 }
            ],
            "bgm": { "path": bgm_s, "volume": 0.25, "fadeIn": 0.5, "fadeOut": 0.5, "duck": true },
            "muted": false,
            "volume": 1,
            "origDirect": false
        }
    });
    let r: Value = run_tool_opt(None, &jobs, &out_dir, &tmp_dir, &payload).await;
    assert_eq!(r.get("ok").and_then(|v| v.as_bool()), Some(true), "剪辑导出失败: {}", r);
    let out = r.get("path").and_then(|v| v.as_str()).unwrap_or("").to_string();
    assert!(!out.is_empty() && Path::new(&out).exists(), "输出文件不存在: {}", out);
    let size = fs::metadata(&out).map(|m| m.len()).unwrap_or(0);
    assert!(size > 30_000, "输出文件过小: {} bytes", size);

    // 1) 容器与编码参数
    let info = ffmpeg::probe(&out).await;
    assert_eq!(info.get("ok").and_then(|v| v.as_bool()), Some(true), "探测输出失败: {}", info);
    assert_eq!(info["width"], 480, "宽度应为旋转后的 480: {}", info);
    assert_eq!(info["height"], 640, "高度应为旋转后的 640: {}", info);
    assert_eq!(info["displayWidth"], 480, "显示宽度异常: {}", info);
    assert_eq!(info["displayHeight"], 640, "显示高度异常: {}", info);
    assert_eq!(info["videoCodec"], "h264", "视频编码异常: {}", info);
    assert_eq!(info["audioCodec"], "aac", "音频编码异常: {}", info);
    assert_eq!(info["hasAudio"], true, "缺少音频流: {}", info);
    assert_eq!(info["hasVideo"], true, "缺少视频流: {}", info);
    let fps = info["fps"].as_f64().unwrap_or(0.0);
    assert!((fps - 25.0).abs() < 0.1, "帧率应约 25fps，实际 {}: {}", fps, info);
    // 2.5s + 3.0s 按 1.5x = 3.667s，再加 0.5s 留缝，总时长约 4.167s
    let dur = info["duration"].as_f64().unwrap_or(0.0);
    assert!((dur - 4.167).abs() < 0.25, "时长应约 4.167s，实际 {}: {}", dur, info);
    assert_eq!(info["sampleRate"], 44100, "音频采样率异常: {}", info);
    assert_eq!(info["channels"], 2, "音频声道数异常: {}", info);

    // 2) 完整解码无错误
    let bin = ffmpeg::resolve_bin("ffmpeg");
    let dec = StdCommand::new(&bin).args(["-v", "error", "-i", &out, "-f", "null", "-"]).output().expect("解码校验失败");
    assert!(dec.status.success(), "输出解码失败: {}", String::from_utf8_lossy(&dec.stderr));
    assert!(String::from_utf8_lossy(&dec.stderr).trim().is_empty(), "解码存在错误输出: {}", String::from_utf8_lossy(&dec.stderr));

    // 3) 音频非静音（原声 + BGM 混音链路有效）
    let mv = mean_volume_db(&bin, &out);
    assert!(mv.is_finite() && mv > -50.0, "输出音频音量异常（疑似静音）: {} dB", mv);

    // 4) 时间轴校验：0.7s 有画面；第 1.667~2.167s 为留缝黑场
    let bright = frame_avg_gray(&bin, &out, 0.7);
    let gap = frame_avg_gray(&bin, &out, 1.9);
    assert!(bright > 45.0, "正常片段的画面亮度过低: {:.1}", bright);
    assert!(gap < 35.0 && gap < bright * 0.5, "留缝段应为黑场: 留缝亮度 {:.1} / 正常亮度 {:.1}", gap, bright);
    let bright2 = frame_avg_gray(&bin, &out, 2.8);
    assert!(bright2 > 45.0, "留缝后的第二段画面亮度过低: {:.1}", bright2);

    println!("[editor-e2e] OK {} ({} bytes, {:.2}s, {}x{} @ {}fps, audio {:.1}dB, gap {:.1}/normal {:.1})",
        out, size, dur, info["width"], info["height"], fps, mv, gap, bright);

    // 5) 配乐分支：静音原声仅留 BGM、以及关闭自动闪避的原声+BGM 混音
    let r_bgm_only: Value = run_tool_opt(None, &jobs, &out_dir, &tmp_dir, &json!({
        "tool": "editor",
        "params": {
            "input": sample_s.clone(), "name": "配乐静音", "segments": [{ "s": 0, "e": 3 }],
            "speed": 1, "resolution": "480", "fps": 25, "bitrate": "mid",
            "muted": true, "volume": 1, "origDirect": false,
            "bgm": { "path": bgm_s.clone(), "volume": 0.4, "fadeIn": 0.3, "fadeOut": 0.3, "duck": true }
        }
    })).await;
    assert_eq!(r_bgm_only.get("ok").and_then(|v| v.as_bool()), Some(true), "静音+配乐导出失败: {}", r_bgm_only);
    let out_bgm = r_bgm_only.get("path").and_then(|v| v.as_str()).unwrap_or("");
    let info_bgm = ffmpeg::probe(out_bgm).await;
    assert_eq!(info_bgm["hasAudio"], true, "静音+配乐应仍有音频流: {}", info_bgm);
    assert!((info_bgm["duration"].as_f64().unwrap_or(0.0) - 3.0).abs() < 0.2, "静音+配乐时长异常: {}", info_bgm);
    assert!(mean_volume_db(&bin, out_bgm) > -50.0, "静音+配乐输出疑似静音");

    let r_no_duck: Value = run_tool_opt(None, &jobs, &out_dir, &tmp_dir, &json!({
        "tool": "editor",
        "params": {
            "input": sample_s, "name": "不闪避混音", "segments": [{ "s": 0, "e": 3 }],
            "speed": 1, "resolution": "480", "fps": 25, "bitrate": "mid",
            "muted": false, "volume": 0.8, "origDirect": false,
            "bgm": { "path": bgm_s, "volume": 0.4, "fadeIn": 0.3, "fadeOut": 0.3, "duck": false }
        }
    })).await;
    assert_eq!(r_no_duck.get("ok").and_then(|v| v.as_bool()), Some(true), "关闭闪避的混音导出失败: {}", r_no_duck);
    let out_nd = r_no_duck.get("path").and_then(|v| v.as_str()).unwrap_or("");
    assert!(mean_volume_db(&bin, out_nd) > -50.0, "不闪避混音输出疑似静音");

    let _ = fs::remove_dir_all(&root);
}