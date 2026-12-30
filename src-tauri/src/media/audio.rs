use super::*;

/* ---------------- 5. 音频增强 ---------------- */
async fn measure_loudnorm(input: &str, db: f64) -> Option<Value> {
    let af = format!("loudnorm=I={}:TP=-1.5:LRA=11:print_format=json", db);
    let args: Vec<String> = vec!["-hide_banner".into(), "-nostats".into(), "-i".into(), input.into(), "-vn".into(),
        "-af".into(), af, "-f".into(), "null".into(), "-".into()];
    let (_, _, err) = run_measure(args, 60000).await;
    let re = Regex::new(r#"\{[^{}]*"input_i"[^{}]*\}"#).unwrap();
    let m = re.find(&err)?;
    let j: Value = serde_json::from_str(m.as_str()).ok()?;
    for k in ["input_i", "input_tp", "input_lra", "input_thresh", "target_offset"] {
        let s = j.get(k).and_then(|v| v.as_str()).unwrap_or("");
        if s.parse::<f64>().is_err() { return None; }
    }
    let input_i = j.get("input_i").and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok()).unwrap_or(-99.0);
    if !(input_i > -70.0) { return None; }
    Some(j)
}

async fn measure_noise_floor_db(input: &str) -> f64 {
    let af = "aresample=16000,asetnsamples=n=1600:p=0,astats=metadata=1:reset=1:measure_perchannel=none:measure_overall=RMS_level,ametadata=print:key=lavfi.astats.Overall.RMS_level:file=-";
    let args: Vec<String> = vec!["-hide_banner".into(), "-nostats".into(), "-i".into(), input.into(), "-vn".into(),
        "-t".into(), "180".into(), "-af".into(), af.into(), "-f".into(), "null".into(), "-".into()];
    let (_, out, _) = run_measure(args, 45000).await;
    let re = Regex::new(r"lavfi\.astats\.Overall\.RMS_level=(-?[0-9.]+|-inf)").unwrap();
    let mut vals: Vec<f64> = Vec::new();
    for c in re.captures_iter(&out) {
        if let Ok(v) = c[1].parse::<f64>() {
            if v.is_finite() && v < 0.0 && v > -90.0 { vals.push(v); }
        }
    }
    if vals.len() < 3 { return -30.0; }
    vals.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
    let q = vals[((vals.len() - 1) as f64 * 0.1).floor() as usize];
    clampf(q, -50.0, -20.0)
}

pub(super) async fn do_audio_enhance(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    if !info_has_audio(&info) { return json!({ "ok": false, "error": "该文件没有音频轨" }); }
    let mode = if sget(opts, "mode") == "denoise" { "denoise" } else { "loudnorm" };
    let suffix = if mode == "denoise" { "降噪" } else { "响度标准化" };
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_{}", file_stem(&input), suffix) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    let db = clampf(if has_f(opts, "targetDb") { fget(opts, "targetDb") } else { -16.0 }, -30.0, -8.0);
    let lv = if has_f(opts, "strength") { clampf(fget(opts, "strength").round(), 0.0, 2.0) } else { 1.0 };
    let nr = if lv == 0.0 { 8 } else if lv == 2.0 { 18 } else { 12 };
    let af = if mode == "denoise" {
        let floor = measure_noise_floor_db(&input).await;
        format!("afftdn=nf={:.1}:nr={}:tn=1,highpass=f=80", floor, nr)
    } else {
        match measure_loudnorm(&input, db).await {
            Some(m) => {
                let g = |k: &str| m.get(k).and_then(|v| v.as_str()).and_then(|s| s.parse::<f64>().ok()).unwrap_or(0.0);
                format!("loudnorm=I={}:TP=-1.5:LRA=11:measured_I={:.2}:measured_TP={:.2}:measured_LRA={:.2}:measured_thresh={:.2}:offset={:.2}:linear=true:print_format=summary",
                    db, g("input_i"), g("input_tp"), g("input_lra"), g("input_thresh"), g("target_offset"))
            }
            None => format!("loudnorm=I={}:TP=-1.5:LRA=11", db),
        }
    };
    let args: Vec<String> = vec!["-i".into(), input, "-c:v".into(), "copy".into(), "-af".into(), af,
        "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into(), "-movflags".into(), "+faststart".into(), out.clone()];
    let r = ctx.run(args, info_f64(&info, "duration"), Some(&out)).await;
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

