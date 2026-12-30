use super::*;

/* ---------------- 7. 转封装 ---------------- */
pub(super) async fn do_convert(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let fmt = if sget(opts, "format").is_empty() { "mp4" } else { sget(opts, "format") };
    let raw_stem = if sget(opts, "name").is_empty() { file_stem(&input) } else { sget(opts, "name").to_string() };
    let stem = clean_name(&raw_stem);
    let suffix = match fmt { "m4a" => ".m4a", "wav" => ".wav", "flv" => ".flv", _ => "_转MP4.mp4" };
    let out = ctx.out_path(&format!("{}{}", stem, suffix));
    let args: Vec<String> = if fmt == "m4a" {
        if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
        vec!["-i".into(), input.clone(), "-vn".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into(), out.clone()]
    } else if fmt == "wav" {
        if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
        vec!["-i".into(), input.clone(), "-vn".into(), "-c:a".into(), "pcm_s16le".into(), out.clone()]
    } else if fmt == "flv" {
        vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-f".into(), "flv".into(), out.clone()]
    } else {
        vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()]
    };
    let mut r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if !r.ok && fmt == "flv" && !r.cancelled {
        let _ = fs::remove_file(&out);
        let mut args2: Vec<String> = vec!["-i".into(), input, "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(),
            "-crf".into(), "21".into(), "-pix_fmt".into(), "yuv420p".into()];
        if info_has_audio(&info) { args2.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "128k".into()]); }
        args2.extend(["-f".into(), "flv".into(), out.clone()]);
        r = ctx.run(args2, info_f64(&info, "duration"), Some(&out)).await;
    }
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 8. 裁剪画幅 ---------------- */
pub(super) async fn do_crop(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let rot = ((fget(opts, "rotate") % 360.0) + 360.0) % 360.0;
    let swap = rot == 90.0 || rot == 270.0;
    let dw = info_f64(&info, "displayWidth");
    let dh = info_f64(&info, "displayHeight");
    let w_max = if swap { dh } else { dw };
    let h_max = if swap { dw } else { dh };
    let w_in = fget(opts, "w"); let h_in = fget(opts, "h");
    let w = even(clampf(if w_in > 0.0 { w_in } else { w_max }, 2.0, w_max)) as f64;
    let h = even(clampf(if h_in > 0.0 { h_in } else { h_max }, 2.0, h_max)) as f64;
    let x = even(clampf(fget(opts, "x"), 0.0, (w_max - w).max(0.0))) as f64;
    let y = even(clampf(fget(opts, "y"), 0.0, (h_max - h).max(0.0))) as f64;
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}x{}", file_stem(&input), w as i64, h as i64) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let rot_vf = if rot == 90.0 { "transpose=1" } else if rot == 270.0 { "transpose=2" } else if rot == 180.0 { "transpose=1,transpose=1" } else { "" };
    let vf = format!("{}{}crop={}:{}:{}:{}", if rot_vf.is_empty() { String::new() } else { format!("{},", rot_vf) }, "", w as i64, h as i64, x as i64, y as i64);
    let mut args: Vec<String> = vec!["-i".into(), input, "-vf".into(), vf, "-c:v".into(), "libx264".into(),
        "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(), "-pix_fmt".into(), "yuv420p".into()];
    if info_has_audio(&info) { args.extend(["-c:a".into(), "copy".into()]); }
    args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 9. 封面 ---------------- */
pub(super) async fn do_cover(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let dur = info_f64(&info, "duration");
    let t = clampf(fget(opts, "time"), 0.0, (dur - 0.05).max(0.0));
    let fmt = sget(opts, "format").to_lowercase();
    let ext = if fmt == "jpg" || fmt == "jpeg" { "jpg" } else { "png" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_封面", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.{}", clean_name(&raw_name), ext));
    let mut args: Vec<String> = vec!["-ss".into(), format!("{:.3}", t), "-i".into(), input, "-frames:v".into(), "1".into()];
    if ext == "jpg" {
        let q = clampf(if has_f(opts, "quality") { fget(opts, "quality").round() } else { 92.0 }, 60.0, 100.0);
        args.push("-q:v".into());
        args.push(format!("{}", (((100.0 - q) / 3.0).round() + 1.0).max(2.0) as i64));
    }
    args.push(out.clone());
    let r = ctx.run(args, 0.0, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 10. 拼接 ---------------- */
pub(super) async fn do_concat(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let raw_clips: Vec<Value> = arr(opts, "clips").iter().filter(|c| !sget(c, "path").is_empty()).cloned().collect();
    if raw_clips.is_empty() { return json!({ "ok": false, "error": "没有片段" }); }
    let spec = if sget(opts, "spec").is_empty() { "source" } else { sget(opts, "spec") };
    if raw_clips.len() == 1 && spec == "source" {
        let c = &raw_clips[0];
        let mut p = json!({
            "input": sget(c, "path"),
            "start": if has_f(c, "start") { fget(c, "start") } else { 0.0 },
            "end": if has_f(c, "end") && fget(c, "end") > 0.0 { fget(c, "end") } else { 999999.0 },
        });
        if !sget(opts, "name").is_empty() { p["name"] = json!(sget(opts, "name")); }
        return do_clip(ctx, &p).await;
    }
    let mut infos: Vec<Value> = Vec::new();
    for c in &raw_clips {
        let info = ffmpeg::probe(sget(c, "path")).await;
        if !probe_ok(&info) {
            let base = Path::new(sget(c, "path")).file_name().and_then(|s| s.to_str()).unwrap_or("");
            return json!({ "ok": false, "error": format!("无法读取片段: {}", base) });
        }
        infos.push(info);
    }
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_拼接", file_stem(sget(&raw_clips[0], "path"))) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let full = raw_clips.iter().enumerate().all(|(i, c)| {
        let start = fget(c, "start");
        let end = fget(c, "end");
        !(start > 0.05) && !(end > 0.0 && end < info_f64(&infos[i], "duration") - 0.05) && !bget(c, "mute")
    });
    let first = &infos[0];
    let same = infos.iter().all(|x| {
        info_f64(x, "width") == info_f64(first, "width") && info_f64(x, "height") == info_f64(first, "height")
            && sget(x, "videoCodec") == sget(first, "videoCodec") && sget(x, "audioCodec") == sget(first, "audioCodec")
            && info_has_audio(x) == info_has_audio(first)
    });
    let total_dur: f64 = raw_clips.iter().enumerate().map(|(i, c)| {
        let s = fget(c, "start");
        let e = if fget(c, "end") > 0.0 { fget(c, "end").min(info_f64(&infos[i], "duration")) } else { info_f64(&infos[i], "duration") };
        (e - s).max(0.0)
    }).sum();
    if full && same && spec == "source" {
        let list_file = ctx.tmp_dir.join(format!("concat_{}.txt", ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()))));
        let _ = fs::create_dir_all(ctx.tmp_dir);
        let mut lines = vec!["ffconcat version 1.0".to_string()];
        for c in &raw_clips {
            let p = sget(c, "path").replace('\\', "/").replace('\'', "'\\''");
            lines.push(format!("file '{}'", p));
        }
        let _ = fs::write(&list_file, lines.join("\n"));
        let args: Vec<String> = vec!["-f".into(), "concat".into(), "-safe".into(), "0".into(), "-i".into(),
            list_file.to_string_lossy().to_string(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out.clone()];
        let r = ctx.run(args, total_dur, Some(&out)).await;
        let _ = fs::remove_file(&list_file);
        return if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) };
    }
    // 重编码路线
    let mut w = even(info_f64(first, "displayWidth").max(1.0));
    let mut h = even(info_f64(first, "displayHeight").max(1.0));
    if w <= 0 { w = 1280; }
    if h <= 0 { h = 720; }
    if spec == "1080" || spec == "720" {
        let (long_edge, short_edge) = if spec == "1080" { (1920i64, 1080i64) } else { (1280, 720) };
        if h > w { w = short_edge; h = long_edge; } else { w = long_edge; h = short_edge; }
    } else if w > 1920 {
        h = even(h as f64 * 1920.0 / w as f64);
        w = 1920;
    }
    let fps = 30i64;
    let mut args: Vec<String> = Vec::new();
    for (i, c) in raw_clips.iter().enumerate() {
        let s = fget(c, "start").max(0.0);
        let info = &infos[i];
        let e = if fget(c, "end") > 0.0 { fget(c, "end").min(info_f64(info, "duration")) } else { info_f64(info, "duration") };
        let d = (e - s).max(0.05);
        args.extend(["-ss".into(), format!("{:.3}", s), "-t".into(), format!("{:.3}", d), "-i".into(), sget(c, "path").to_string()]);
    }
    let n = raw_clips.len();
    let mut parts: Vec<String> = Vec::new();
    let mut concat_labels: Vec<String> = Vec::new();
    let mut silent_idx = 0usize;
    for (i, c) in raw_clips.iter().enumerate() {
        parts.push(format!("[{}:v]scale={}:{}:force_original_aspect_ratio=decrease,pad={}:{}:(ow-iw)/2:(oh-ih)/2:black,setsar=1,fps={},format=yuv420p[v{}]",
            i, w, h, w, h, fps, i));
        if info_has_audio(&infos[i]) {
            let vol = if bget(c, "mute") { "volume=0" } else { "volume=1" };
            parts.push(format!("[{}:a]aresample=44100,aformat=channel_layouts=stereo,{}[a{}]", i, vol, i));
        } else {
            let sidx = silent_idx;
            silent_idx += 1;
            args.extend(["-f".into(), "lavfi".into(), "-t".into(), "3600".into(), "-i".into(),
                "anullsrc=channel_layout=stereo:sample_rate=44100".into()]);
            parts.push(format!("[{}:a]aformat=channel_layouts=stereo[a{}]", n + sidx, i));
        }
        concat_labels.push(format!("[v{}][a{}]", i, i));
    }
    parts.push(format!("{}concat=n={}:v=1:a=1[vc][ac]", concat_labels.join(""), n));
    args.extend(["-filter_complex".into(), parts.join(";"), "-map".into(), "[vc]".into(), "-map".into(), "[ac]".into(),
        "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "160k".into(),
        "-movflags".into(), "+faststart".into(), "-shortest".into(), out.clone()]);
    let r = ctx.run(args, total_dur, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 11. 去水印 ---------------- */
pub(super) async fn do_watermark(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let w_max = info_f64(&info, "displayWidth");
    let h_max = info_f64(&info, "displayHeight");
    let boxes: Vec<&Value> = arr(opts, "boxes").iter().filter(|b| fget(b, "w") > 2.0 && fget(b, "h") > 2.0).collect();
    if boxes.is_empty() { return json!({ "ok": false, "error": "请先在画面上框选水印区域" }); }
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_去水印", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let dur = info_f64(&info, "duration");
    let mut parts: Vec<String> = Vec::new();
    let mut cur = "[0:v]".to_string();
    for (i, b) in boxes.iter().enumerate() {
        let x = even(clampf(fget(b, "x"), 0.0, (w_max - 2.0).max(0.0))) as f64;
        let y = even(clampf(fget(b, "y"), 0.0, (h_max - 2.0).max(0.0))) as f64;
        let mut w = even(clampf(fget(b, "w"), 4.0, (w_max - x).max(4.0))) as f64;
        let mut h = even(clampf(fget(b, "h"), 4.0, (h_max - y).max(4.0))) as f64;
        if w > w_max - x { w = even(w_max - x) as f64; }
        if h > h_max - y { h = even(h_max - y) as f64; }
        let mode = if sget(b, "mode").is_empty() { "mosaic" } else { sget(b, "mode") };
        let strength = clampf(if fget(b, "strength") == 0.0 { 8.0 } else { fget(b, "strength") }, 1.0, 10.0);
        let t0 = fget(b, "t0");
        let t1 = fget(b, "t1");
        let mut enable = String::new();
        if !(t0 <= 0.001 && (t1 <= 0.0 || t1 >= dur - 0.05)) {
            let e = if t1 > 0.0 { t1 } else { dur };
            enable = format!(":enable='between(t,{:.3},{:.3})'", t0, e);
        }
        if mode == "erase" && enable.is_empty() {
            let dx = x.max(1.0);
            let dy = y.max(1.0);
            let dw = w.max(4.0).min(w_max - dx - 1.0).max(4.0);
            let dh = h.max(4.0).min(h_max - dy - 1.0).max(4.0);
            let next = format!("[e{}]", i);
            parts.push(format!("{}delogo=x={}:y={}:w={}:h={}{}", cur, dx as i64, dy as i64, dw as i64, dh as i64, next));
            cur = next;
            continue;
        }
        let next = format!("[v{}]", i);
        parts.push(format!("{}split=2[b{}a][b{}b]", cur, i, i));
        if mode == "mosaic" {
            let block = (4.0 + strength * 2.0).round();
            let bw = (w / block).round().max(1.0);
            let bh = (h / block).round().max(1.0);
            parts.push(format!("[b{}b]crop={}:{}:{}:{},scale={}:{}:flags=neighbor,scale={}:{}:flags=neighbor[reg{}]",
                i, w as i64, h as i64, x as i64, y as i64, bw as i64, bh as i64, w as i64, h as i64, i));
        } else {
            let radius = (2.0 + strength * 2.0).round();
            parts.push(format!("[b{}b]crop={}:{}:{}:{},boxblur={}:2[reg{}]",
                i, w as i64, h as i64, x as i64, y as i64, radius as i64, i));
        }
        parts.push(format!("[b{}a][reg{}]overlay={}:{}{}{}", i, i, x as i64, y as i64, enable, next));
        cur = next;
    }
    let fc = parts.join(";");
    let mut args: Vec<String> = vec!["-i".into(), input, "-filter_complex".into(), fc, "-map".into(), cur];
    if info_has_audio(&info) { args.extend(["-map".into(), "0:a:0?".into(), "-c:a".into(), "copy".into()]); }
    args.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(), "-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, dur, Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

/* ---------------- 12. 剪辑导出 ---------------- */
