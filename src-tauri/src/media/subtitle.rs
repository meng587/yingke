use super::*;

/* ---------------- 6. 字幕烧录 ---------------- */
fn collect_cues(raw: &[Value]) -> Vec<Cue> {
    let mut cues: Vec<Cue> = Vec::new();
    for c in raw {
        if !c.is_object() { continue; }
        let t0 = fget(c, "t0Ms").round() as i64;
        let t1 = fget(c, "t1Ms").round() as i64;
        if t0 < 0 || t1 <= t0 { continue; }
        let text: String = sget(c, "text").replace('\r', "").trim().to_string();
        if text.is_empty() { continue; }
        let text: String = text.chars().take(4000).collect();
        cues.push(Cue { t0_ms: t0, t1_ms: t1, text });
        if cues.len() >= 2000 { break; }
    }
    cues
}

fn hdr_kind(info: &Value) -> &'static str {
    ffmpeg::hdr_kind_of_transfer(sget(info, "colorTransfer"))
}

pub(super) async fn do_burn_subtitle(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let cues: Vec<Cue> = if opts.get("cues").map(|v| v.is_array()).unwrap_or(false) {
        let c = collect_cues(arr(opts, "cues"));
        if c.is_empty() { return json!({ "ok": false, "error": "当前字幕没有可烧录的条目（可能文本为空或偏移后时间无效）" }); }
        c
    } else {
        let srt = sget(opts, "subtitle").to_string();
        if srt.is_empty() || !Path::new(&srt).exists() { return json!({ "ok": false, "error": "字幕文件不存在" }); }
        let c = ffmpeg::parse_subtitle_file(&srt);
        if c.is_empty() { return json!({ "ok": false, "error": "字幕文件没有解析到条目，请确认是 SRT / ASS / VTT" }); }
        c
    };
    let disp_w = { let v = info_f64(&info, "displayWidth"); if v > 0.0 { v } else { info_f64(&info, "width").max(1280.0) } };
    let disp_h = { let v = info_f64(&info, "displayHeight"); if v > 0.0 { v } else { info_f64(&info, "height").max(720.0) } };
    let fs = clampf(if has_f(opts, "fontSize") { fget(opts, "fontSize").round() } else { 24.0 }, 12.0, 48.0) as i64;
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_字幕", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let _ = fs::create_dir_all(ctx.tmp_dir);
    let ass_path = ctx.tmp_dir.join(format!("sub_{}_{}.ass", now_ms(), (now_ms() % 99991) + 1));
    let ass_s = ass_path.to_string_lossy().to_string();
    let pos_ratio = if has_f(opts, "posRatio") { Some(fget(opts, "posRatio")) } else { None };
    let pos = if has_f(opts, "pos") { Some(fget(opts, "pos") as i64) } else { None };
    let content = ffmpeg::build_ass(&cues, disp_w as i64, disp_h as i64, fs, pos_ratio, pos);
    if let Err(e) = fs::write(&ass_path, content) {
        return json!({ "ok": false, "error": format!("写入字幕样式失败: {}", e) });
    }
    let p = ass_s.replace('\\', "/").replace(':', "\\:").replace('\'', "\\'");
    let mut vf_parts: Vec<String> = Vec::new();
    let hdr = hdr_kind(&info);
    if !hdr.is_empty() { vf_parts.push(ffmpeg::build_hdr_filters(hdr)); }
    vf_parts.push(format!("subtitles='{}'", p));
    let mut args: Vec<String> = vec!["-i".into(), input, "-vf".into(), vf_parts.join(","),
        "-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "20".into(),
        "-pix_fmt".into(), "yuv420p".into(),
        "-color_primaries".into(), "bt709".into(), "-color_trc".into(), "bt709".into(),
        "-colorspace".into(), "bt709".into(), "-color_range".into(), "tv".into()];
    if info_has_audio(&info) { args.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "160k".into()]); }
    args.extend(["-movflags".into(), "+faststart".into(), out.clone()]);
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    let _ = fs::remove_file(&ass_path);
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

