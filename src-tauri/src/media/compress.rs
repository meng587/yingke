use super::*;

/* ---------------- 1. 无损剪切 ---------------- */
pub(super) async fn do_clip(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪切", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let start = fget(opts, "start").max(0.0);
    let end = fget(opts, "end").max(start + 0.1);
    let dur = (end - start).max(0.1);
    let args: Vec<String> = vec!["-ss".into(), format!("{:.3}", start), "-i".into(), input.clone(), "-t".into(), format!("{:.3}", dur),
        "-c".into(), "copy".into(), "-avoid_negative_ts".into(), "make_zero".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let r = ctx.run(args, 0.0, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 2. 压缩估算 ---------------- */
pub(super) fn estimate_compress(info: &Value, level: &str, target_mb: f64) -> Value {
    if !probe_ok(info) { return json!({ "bytes": 0, "sec": 0 }); }
    let dur = info_f64(info, "duration");
    let bits = if level == "small" { 900000.0 + 96000.0 } else if level == "balanced" { 2200000.0 + 128000.0 } else { 0.0 };
    let bytes = if level == "target" {
        (clampf(if target_mb == 0.0 { 30.0 } else { target_mb }, 1.0, 2048.0) * 1048576.0).round()
    } else if level == "original" {
        (info_f64(info, "bitrate") * dur / 8.0 * 0.92).round()
    } else {
        (bits * dur / 8.0).round()
    };
    let speed = match level { "small" => 5.5, "balanced" => 4.2, "target" => 4.2, _ => 1.8 };
    let sec = if dur > 0.0 { ((dur / speed).round() as i64).max(3) } else { 0 };
    json!({ "bytes": bytes as i64, "sec": sec })
}

/* ---------------- 3. 压缩 ---------------- */
pub(super) async fn do_compress(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let kind = if sget(opts, "level").is_empty() { "balanced" } else { sget(opts, "level") };
    let keep_audio = opts.get("keepAudio").and_then(|v| v.as_bool()) != Some(false);
    let mut plan: Option<Plan> = None;
    if kind == "target" {
        match plan_target_compress(&info, fget(opts, "targetMb"), keep_audio) {
            Ok(p) => plan = Some(p),
            Err(e) => return json!({ "ok": false, "error": e }),
        }
    }
    let suffix = match kind {
        "original" => "原画压缩".to_string(),
        "balanced" => "720P压缩".to_string(),
        "small" => "480P压缩".to_string(),
        _ => format!("目标{}MB", plan.as_ref().map(|p| p.mb.round() as i64).unwrap_or(30)),
    };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let disp_h = info_f64(&info, "displayHeight");
    let mut vf = String::new();
    if kind == "balanced" && disp_h > 720.0 { vf = "scale=-2:720".into(); }
    else if kind == "small" && disp_h > 480.0 { vf = "scale=-2:480".into(); }
    else if kind == "target" {
        if let Some(p) = &plan {
            if p.max_height > 0 && disp_h > p.max_height as f64 { vf = format!("scale=-2:{}", p.max_height); }
        }
    }
    let mut attempts: Vec<(String, Vec<String>)> = Vec::new();
    if bget(opts, "hevc") {
        for enc in hevc_candidates().await {
            attempts.push((enc.clone(), hevc_args_for(&enc, kind, plan.as_ref().map(|p| p.video_kbps).unwrap_or(0.0), &info)));
        }
    }
    attempts.push(("libx264".into(), x264_args_for(kind, plan.as_ref().map(|p| p.video_kbps).unwrap_or(0.0))));
    let mut last_err = String::new();
    for (enc, vargs) in attempts {
        let mut args: Vec<String> = vec!["-i".into(), input.clone()];
        if !vf.is_empty() { args.push("-vf".into()); args.push(vf.clone()); }
        args.extend(vargs);
        args.extend(audio_args_for(kind, &info, keep_audio, plan.as_ref().map(|p| p.audio_kbps).unwrap_or(128.0)));
        args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
        let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
        if r.ok { return json!({ "ok": true, "path": out, "encoder": enc }); }
        if r.cancelled { return json!({ "ok": false, "error": r.error, "cancelled": true }); }
        last_err = r.error;
    }
    json!({ "ok": false, "error": if last_err.is_empty() { "压缩失败".into() } else { last_err } })
}

/* ---------------- 4. 分片压缩（可续跑） ---------------- */
fn compress_args(level: &str, info: &Value, keep_audio: bool) -> Vec<String> {
    let mut args: Vec<String> = Vec::new();
    let disp_h = info_f64(info, "displayHeight");
    if level == "balanced" && disp_h > 720.0 { args.extend(["-vf".into(), "scale=-2:720".into()]); }
    if level == "small" && disp_h > 480.0 { args.extend(["-vf".into(), "scale=-2:480".into()]); }
    args.extend(x264_args_for(level, 0.0));
    args.extend(audio_args_for(level, info, keep_audio, 128.0));
    args
}

pub(super) async fn do_compress_resumable(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let level = if sget(opts, "level").is_empty() { "balanced" } else { sget(opts, "level") };
    let keep_audio = opts.get("keepAudio").and_then(|v| v.as_bool()) != Some(false);
    let mtime = fs::metadata(&input).ok().and_then(|m| m.modified().ok())
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok()).map(|d| d.as_millis()).unwrap_or(0);
    let size = info_f64(&info, "size") as u64;
    let key_src = format!("{}|{}|{}|{}|{}", input, level, if keep_audio { "1" } else { "0" }, mtime, size);
    let mut hasher = Sha1::new();
    hasher.update(key_src.as_bytes());
    let key: String = format!("{:x}", hasher.finalize()).chars().take(12).collect();
    let work_dir = ctx.tmp_dir.join("resume").join(&key);
    let _ = fs::create_dir_all(&work_dir);
    let total = info_f64(&info, "duration");
    let chunk = 60.0f64;
    let count = ((total / chunk).ceil() as i64).max(1);
    let enc = compress_args(level, &info, keep_audio);
    let mut done_count = 0i64;
    for i in 0..count {
        let part = work_dir.join(format!("p{}.mp4", i));
        let part_s = part.to_string_lossy().to_string();
        let ok_chunk = fs::metadata(&part).map(|m| m.len() > 1024).unwrap_or(false);
        if ok_chunk {
            done_count += 1;
            ctx.emit((((i + 1) as f64 / count as f64) * 95.0).round().min(95.0) as i64);
            continue;
        }
        let start = i as f64 * chunk;
        let len = chunk.min((total - start).max(0.1));
        let mut args: Vec<String> = vec!["-ss".into(), format!("{}", start), "-t".into(), format!("{}", len), "-i".into(), input.clone()];
        args.extend(enc.clone());
        args.extend(["-movflags".into(), "+faststart".into(), part_s.clone()]);
        let base = (i as f64 / count as f64) * 95.0;
        let span = 95.0 / count as f64;
        let r = ctx.run_mapped(args, len, None, base, span).await;
        if r.cancelled {
            let _ = fs::remove_file(&part);
            return json!({ "ok": false, "error": format!("已取消，已完成 {}/{} 段，可继续", done_count, count),
                "cancelled": true, "resumable": true, "key": key, "done": done_count, "total": count });
        }
        if !r.ok {
            let _ = fs::remove_file(&part);
            return json!({ "ok": false, "error": r.error, "resumable": true, "key": key, "done": done_count, "total": count });
        }
        done_count += 1;
    }
    let suffix = match level { "original" => "原画压缩", "balanced" => "720P压缩", _ => "480P压缩" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let list_file = work_dir.join("list.txt");
    let mut lines: Vec<String> = Vec::new();
    for i in 0..count {
        let p = work_dir.join(format!("p{}.mp4", i)).to_string_lossy().replace('\\', "/").replace('\'', "'\\''");
        lines.push(format!("file '{}'", p));
    }
    let _ = fs::write(&list_file, format!("{}\n", lines.join("\n")));
    ctx.emit(97);
    let args: Vec<String> = vec!["-f".into(), "concat".into(), "-safe".into(), "0".into(), "-i".into(),
        list_file.to_string_lossy().to_string(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let rc = ctx.run(args, total, Some(&out)).await;
    if !rc.ok {
        return json!({ "ok": false, "error": rc.error, "cancelled": rc.cancelled, "resumable": true, "key": key, "done": count, "total": count });
    }
    let _ = fs::remove_dir_all(&work_dir);
    json!({ "ok": true, "path": out })
}

pub fn resume_list(tmp_dir: &Path) -> Value {
    let dir = tmp_dir.join("resume");
    let mut out: Vec<Value> = Vec::new();
    let rd = match fs::read_dir(&dir) { Ok(r) => r, Err(_) => return json!([]) };
    let re = Regex::new(r"^p\d+\.mp4$").unwrap();
    for ent in rd.flatten() {
        let key = ent.file_name().to_string_lossy().to_string();
        let d = ent.path();
        let mut parts = 0i64;
        let mut bytes = 0u64;
        if let Ok(rd2) = fs::read_dir(&d) {
            for e2 in rd2.flatten() {
                if re.is_match(&e2.file_name().to_string_lossy()) {
                    parts += 1;
                    bytes += e2.metadata().map(|m| m.len()).unwrap_or(0);
                }
            }
        }
        if parts > 0 {
            out.push(json!({ "key": key, "parts": parts, "bytes": bytes, "at": now_ms() }));
        }
    }
    json!(out)
}

pub fn drop_resume(tmp_dir: &Path, key: &str) -> bool {
    if key.is_empty() || key.contains('/') || key.contains('\\') || key.contains("..") { return true; }
    let _ = fs::remove_dir_all(tmp_dir.join("resume").join(key));
    true
}

