use super::*;

fn atempo_chain(speed: f64) -> String {
    let mut out: Vec<f64> = Vec::new();
    let mut s = speed;
    while s > 2.0 { out.push(2.0); s /= 2.0; }
    while s < 0.5 { out.push(0.5); s /= 0.5; }
    out.push((s * 1000.0).round() / 1000.0);
    out.iter().map(|x| format!("atempo={}", x)).collect::<Vec<_>>().join(",")
}

fn filter_preset(key: &str, strength: f64) -> String {
    let k = clampf(if strength == 0.0 { 100.0 } else { strength }, 0.0, 100.0) / 100.0;
    match key {
        "warm" => format!("eq=contrast={:.3}:saturation={:.3}:brightness={:.3},colorbalance=rs={:.3}:gs={:.3}:bs={:.3}",
            1.0 + 0.06 * k, 1.0 + 0.18 * k, 0.02 * k, 0.06 * k, 0.02 * k, -0.06 * k),
        "cool" => format!("eq=contrast={:.3}:saturation={:.3},colorbalance=rs={:.3}:bs={:.3}",
            1.0 + 0.05 * k, 1.0 + 0.05 * k, -0.05 * k, 0.08 * k),
        "vivid" => format!("eq=contrast={:.3}:saturation={:.3}:brightness={:.3}",
            1.0 + 0.12 * k, 1.0 + 0.35 * k, 0.01 * k),
        "retro" => format!("curves=r='0/0 0.5/0.58 1/0.95':g='0/0 0.5/0.5 1/0.9':b='0/0.08 0.5/0.42 1/0.75',eq=saturation={:.3}:contrast={:.3}",
            1.0 - 0.2 * k, 1.0 - 0.05 * k),
        "fresh" => format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3}",
            0.04 * k, 1.0 + 0.04 * k, 1.0 + 0.1 * k),
        "sunset" => format!("colorbalance=rs={:.3}:gs={:.3}:bs={:.3},eq=saturation={:.3}",
            0.12 * k, 0.02 * k, -0.12 * k, 1.0 + 0.2 * k),
        "night" => format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3},colorbalance=bs={:.3}:rs={:.3}",
            -0.05 * k, 1.0 + 0.1 * k, 1.0 + 0.1 * k, 0.1 * k, -0.04 * k),
        "matte" => format!("curves=all='0/0.08 0.5/0.52 1/0.95',eq=saturation={:.3}:contrast={:.3}",
            1.0 - 0.15 * k, 1.0 - 0.05 * k),
        "jelly" => format!("eq=saturation={:.3}:contrast={:.3}:brightness={:.3},colorbalance=bs={:.3}",
            1.0 + 0.5 * k, 1.0 + 0.08 * k, 0.02 * k, 0.04 * k),
        _ => String::new(),
    }
}

fn ratio_of(key: &str) -> Option<(f64, f64)> {
    match key {
        "1:1" => Some((1.0, 1.0)),
        "4:3" => Some((4.0, 3.0)),
        "16:9" => Some((16.0, 9.0)),
        "9:16" => Some((9.0, 16.0)),
        "3:4" => Some((3.0, 4.0)),
        "21:9" => Some((21.0, 9.0)),
        _ => None,
    }
}

async fn has_drawtext() -> bool {
    let args: Vec<String> = vec!["-hide_banner".into(), "-filters".into()];
    let (_, out, err) = run_measure(args, 10000).await;
    let re = Regex::new(r"(^|\s)drawtext(\s|$)").unwrap();
    re.is_match(&out) || re.is_match(&err)
}

fn has_adjust(a: &Value) -> bool {
    if !a.is_object() { return false; }
    fget(a, "brightness").abs() > 0.01 || fget(a, "contrast").abs() > 0.01 || fget(a, "saturation").abs() > 0.01
}

fn adjust_filter(a: &Value) -> String {
    if !has_adjust(a) { return String::new(); }
    let b = clampf(fget(a, "brightness"), -1.0, 1.0);
    let c = clampf(1.0 + fget(a, "contrast") / 100.0, 0.2, 3.0);
    let sat = clampf(1.0 + fget(a, "saturation") / 100.0, 0.0, 3.0);
    format!("eq=brightness={:.3}:contrast={:.3}:saturation={:.3}", b, c, sat)
}

fn font_file() -> String {
    let cands: Vec<&str> = if cfg!(windows) {
        vec!["C:/Windows/Fonts/msyh.ttc", "C:/Windows/Fonts/msyhbd.ttc", "C:/Windows/Fonts/simhei.ttf", "C:/Windows/Fonts/simsun.ttc"]
    } else {
        vec!["/System/Library/Fonts/STHeiti Medium.ttc", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf", "/System/Library/Fonts/PingFang.ttc", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"]
    };
    for c in &cands { if Path::new(c).exists() { return c.to_string(); } }
    cands[0].to_string()
}

struct PipRt { idx: i32, w: i64, h: i64, x: f64, y: f64, start_ms: f64, end_ms: f64 }
struct Seg { s: f64, e: f64, gap_before_ms: f64 }

fn bgm_chain(idx: i32, volume: f64, out_dur: f64, fade_in: f64, fade_out: f64, label: &str) -> String {
    let bv = clampf(volume, 0.0, 4.0);
    let mut s = format!("[{}:a]aformat=sample_fmts=fltp:sample_rates=44100:channel_layouts=stereo,volume={:.3}", idx, bv);
    let fi = clampf(fade_in, 0.0, 30.0f64.min(out_dur));
    let fo = clampf(fade_out, 0.0, 30.0f64.min(out_dur));
    if fi > 0.01 { s.push_str(&format!(",afade=t=in:st=0:d={:.3}", fi)); }
    if fo > 0.01 {
        let st = (out_dur - fo).max(0.0);
        s.push_str(&format!(",afade=t=out:st={:.3}:d={:.3}", st, fo));
    }
    s.push_str(&format!(",atrim=0:{:.3},asetpts=PTS-STARTPTS[{}]", out_dur, label));
    s
}

pub(super) async fn do_editor(ctx: &Ctx<'_>, opts: &Value) -> Value {
    let input = sget(opts, "input").to_string();
    let info = ffmpeg::probe(&input).await;
    if !probe_ok(&info) { return json!({ "ok": false, "error": sget(&info, "error") }); }
    let dur = info_f64(&info, "duration");
    let src_w = info_f64(&info, "displayWidth");
    let src_h = info_f64(&info, "displayHeight");
    let seg_vals: Vec<Value> = if opts.get("segments").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
        arr(opts, "segments").to_vec()
    } else { vec![json!({ "s": 0, "e": dur })] };
    let mut segs: Vec<Seg> = Vec::new();
    for sv in &seg_vals {
        let s = fget(sv, "s").max(0.0);
        let e = if has_f(sv, "e") { fget(sv, "e").min(dur) } else { dur };
        let gap = clampf(fget(sv, "gapBeforeMs"), 0.0, 10000.0);
        if e - s > 0.03 { segs.push(Seg { s, e, gap_before_ms: gap }); }
    }
    if segs.is_empty() { return json!({ "ok": false, "error": "没有有效片段" }); }
    if !segs.is_empty() { segs[0].gap_before_ms = 0.0; }
    let speed = clampf(if fget(opts, "speed") == 0.0 { 1.0 } else { fget(opts, "speed") }, 0.25, 4.0);
    let src_dur: f64 = segs.iter().map(|s| s.e - s.s).sum();
    let gap_sec: f64 = segs.iter().map(|s| s.gap_before_ms / 1000.0).sum();
    let out_dur = src_dur / speed + gap_sec;

    let rotated = fget(opts, "rotate");
    let orig_direct = bget(opts, "origDirect")
        && segs.len() == 1 && segs[0].s <= 0.02 && segs[0].e >= dur - 0.05
        && (speed - 1.0).abs() < 1e-9
        && sget(opts, "cropRatio").is_empty() && (rotated == 0.0) && !bget(opts, "mirror")
        && (sget(opts, "filterKey").is_empty() || sget(opts, "filterKey") == "original")
        && !has_adjust(opts.get("adjust").unwrap_or(&Value::Null))
        && arr(opts, "texts").is_empty()
        && opts.get("pip").map(|p| p.is_object() && sget(p, "path").is_empty()).unwrap_or(true)
        && arr(opts, "pips").is_empty()
        && !segs.iter().any(|s| s.gap_before_ms > 0.0)
        && opts.get("bgm").map(|b| sget(b, "path").is_empty()).unwrap_or(true)
        && !bget(opts, "muted")
        && (!has_f(opts, "volume") || (fget(opts, "volume") - 1.0).abs() < 0.01)
        && (sget(opts, "resolution").is_empty() || sget(opts, "resolution") == "source")
        && fget(opts, "fps") == 0.0
        && matches!(ext_lower(&input).as_str(), "mp4" | "m4v" | "mov");
    if orig_direct {
        let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪辑", file_stem(&input)) } else { sget(opts, "name").to_string() };
        let out_direct = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
        let args: Vec<String> = vec!["-i".into(), input.clone(), "-c".into(), "copy".into(), "-movflags".into(), "+faststart".into(), out_direct.clone()];
        let r = ctx.run(args, dur, Some(&out_direct)).await;
        if r.ok { return json!({ "ok": true, "path": out_direct, "direct": true }); }
        if r.cancelled { return json!({ "ok": false, "cancelled": true }); }
    }

    let rotate_raw = fget(opts, "rotate");
    let rotate = ((rotate_raw % 360.0) + 360.0) % 360.0;
    let mut cw = src_w;
    let mut ch = src_h;
    let ratio_key = sget(opts, "cropRatio");
    if let Some((rw, rh)) = ratio_of(ratio_key) {
        let r = if rotate == 90.0 || rotate == 270.0 { rh / rw } else { rw / rh };
        if src_w / src_h > r { cw = (src_h * r).round(); ch = src_h; } else { cw = src_w; ch = (src_w / r).round(); }
    }
    let out_h: f64 = match sget(opts, "resolution") { "2160" => 2160.0, "1440" => 1440.0, "1080" => 1080.0, "720" => 720.0, "480" => 480.0, _ => 0.0 };
    let mut ow = cw;
    let mut oh = ch;
    let allow_upscale = bget(opts, "allowUpscale");
    if out_h > 0.0 && (ch > out_h || (allow_upscale && ch < out_h)) { oh = out_h; ow = (cw * out_h / ch).round(); }
    ow = even(ow) as f64; oh = even(oh) as f64;
    if rotate == 90.0 || rotate == 270.0 { std::mem::swap(&mut ow, &mut oh); }
    ow = ow.max(2.0); oh = oh.max(2.0);

    let mut args: Vec<String> = vec!["-i".into(), input.clone()];
    let mut next_input: i32 = 1;
    let mut bgm_idx: i32 = -1;
    let mut pip_rt: Vec<PipRt> = Vec::new();
    let mut pip_list: Vec<Value> = if opts.get("pips").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
        arr(opts, "pips").to_vec()
    } else if opts.get("pip").map(|p| !sget(p, "path").is_empty()).unwrap_or(false) {
        vec![opts.get("pip").cloned().unwrap_or(Value::Null)]
    } else { Vec::new() };
    pip_list.retain(|x| x.is_object() && !sget(x, "path").is_empty());
    if pip_list.len() > 4 { pip_list.truncate(4); }
    for pp in &pip_list {
        let pi = ffmpeg::probe(sget(pp, "path")).await;
        if !(probe_ok(&pi) && info_has_video(&pi)) { continue; }
        let idx = next_input; next_input += 1;
        args.extend(["-stream_loop".into(), "-1".into(), "-i".into(), sget(pp, "path").to_string()]);
        let sc_raw = fget(pp, "scale");
        let sc = clampf(if sc_raw == 0.0 { 0.32 } else { sc_raw }, 0.08, 1.0);
        let w = even(ow * sc) as f64;
        let pw = { let v = info_f64(&pi, "displayWidth"); if v > 0.0 { v } else { info_f64(&pi, "width").max(16.0) } };
        let ph = { let v = info_f64(&pi, "displayHeight"); if v > 0.0 { v } else { info_f64(&pi, "height").max(9.0) } };
        let h = even(w * ph / pw) as f64;
        let x_raw = fget(pp, "x"); let y_raw = fget(pp, "y");
        pip_rt.push(PipRt { idx, w: w as i64, h: h as i64,
            x: clampf(if x_raw == 0.0 { 0.62 } else { x_raw }, 0.0, 1.0),
            y: clampf(if y_raw == 0.0 { 0.06 } else { y_raw }, 0.0, 1.0),
            start_ms: fget(pp, "startMs"), end_ms: fget(pp, "endMs") });
    }
    let mut bgm_dur = 0.0f64;
    if let Some(bgm) = opts.get("bgm") {
        let bp = sget(bgm, "path");
        if !bp.is_empty() {
            let bi = ffmpeg::probe(bp).await;
            if probe_ok(&bi) && info_has_audio(&bi) {
                bgm_idx = next_input;
                args.extend(["-stream_loop".into(), "-1".into(), "-i".into(), bp.to_string()]);
                bgm_dur = info_f64(&bi, "duration");
            }
        }
    }
    let _ = bgm_dur;

    /* ---- finishEditor ---- */
    let n = segs.len();
    let mut parts: Vec<String> = Vec::new();
    let mut v_labels: Vec<String> = Vec::new();
    let mut a_labels: Vec<String> = Vec::new();
    let has_video = info_has_video(&info);
    if has_video {
        let mut pre = "[0:v]".to_string();
        if ratio_of(ratio_key).is_some() {
            let x0 = even((src_w - even(cw) as f64) / 2.0);
            let y0 = even((src_h - even(ch) as f64) / 2.0);
            parts.push(format!("[0:v]crop={}:{}:{}:{}[vcrop]", even(cw), even(ch), x0, y0));
            pre = "[vcrop]".into();
        }
        if n > 1 {
            let mut outs = String::new();
            for i in 0..n { outs.push_str(&format!("[vsplit{}]", i)); }
            parts.push(format!("{}split={}{}", pre, n, outs));
        } else {
            parts.push(format!("{}null[vsplit0]", pre));
        }
        for (i, sg) in segs.iter().enumerate() {
            let mut vf = format!("[vsplit{}]trim=start={:.3}:end={:.3},setpts=PTS-STARTPTS", i, sg.s, sg.e);
            if (speed - 1.0).abs() > 1e-9 { vf.push_str(&format!(",setpts=PTS/{}", speed)); }
            if i > 0 && sg.gap_before_ms > 0.0 {
                vf.push_str(&format!(",tpad=start_mode=add:start_duration={:.3}:color=black", sg.gap_before_ms / 1000.0));
            }
            parts.push(format!("{}[vseg{}]", vf, i));
            v_labels.push(format!("[vseg{}]", i));
        }
        let mut chain: Vec<String> = Vec::new();
        if rotate == 90.0 { chain.push("transpose=1".into()); }
        else if rotate == 180.0 { chain.push("hflip,vflip".into()); }
        else if rotate == 270.0 { chain.push("transpose=2".into()); }
        if bget(opts, "mirror") { chain.push("hflip".into()); }
        chain.push(format!("scale={}:{}:force_original_aspect_ratio=decrease,pad={}:{}:(ow-iw)/2:(oh-ih)/2:black,setsar=1", ow as i64, oh as i64, ow as i64, oh as i64));
        chain.push("format=yuv420p".into());
        let preset = filter_preset(sget(opts, "filterKey"), fget(opts, "filterStrength"));
        if !preset.is_empty() { chain.push(preset); }
        let adj = adjust_filter(opts.get("adjust").unwrap_or(&Value::Null));
        if !adj.is_empty() { chain.push(adj); }
        // 文本 / 贴纸
        let mut rot_texts: Vec<(usize, f64, f64, String)> = Vec::new();
        let texts: Vec<(usize, &Value)> = arr(opts, "texts").iter().enumerate().filter(|(_, t)| !sget(t, "text").trim().is_empty()).collect();
        if !texts.is_empty() && !has_drawtext().await {
            // 跳过文本层
        } else if !texts.is_empty() {
            let ff = font_file();
            let job_tag = ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()));
            for (ti, t) in texts.iter() {
                let tf = ctx.tmp_dir.join(format!("text_{}_{}.txt", job_tag, ti));
                let _ = fs::create_dir_all(ctx.tmp_dir);
                let _ = fs::write(&tf, sget(t, "text"));
                let tf_s = tf.to_string_lossy().to_string();
                let sz = (ow * clampf(if fget(t, "size") == 0.0 { 0.06 } else { fget(t, "size") }, 0.015, 0.25)).round().max(8.0);
                let raw_color = if sget(t, "color").is_empty() { "#FFFFFF" } else { sget(t, "color") };
                let color: String = raw_color.replace('#', "").chars().take(6).collect();
                let x_raw = fget(t, "x"); let y_raw = fget(t, "y");
                let nx = clampf(if x_raw == 0.0 { 0.5 } else { x_raw }, 0.0, 1.0);
                let ny = clampf(if y_raw == 0.0 { 0.5 } else { y_raw }, 0.0, 1.0);
                let mut en = String::new();
                let t0 = fget(t, "startMs") / 1000.0;
                let t1 = fget(t, "endMs") / 1000.0;
                if t1 > 0.0 && (t0 > 0.01 || t1 < out_dur - 0.05) {
                    en = format!(":enable='between(t,{:.3},{:.3})'", t0.max(0.0), t1.min(out_dur));
                }
                let border = (sz / 16.0).round().max(1.0);
                let outline_off = t.get("outline").and_then(|v| v.as_bool()) == Some(false);
                let border_part = if outline_off { ":borderw=0".to_string() } else { format!(":borderw={}:bordercolor=black@0.75", border as i64) };
                let bg_on = bget(t, "bgOn");
                let bg_part = if bg_on { format!(":box=1:boxcolor=black@0.42:boxborderw={}", (sz * 0.18).round().max(4.0) as i64) } else { String::new() };
                let base = format!("drawtext=fontfile='{}':textfile='{}':fontsize={}:fontcolor=0x{}{}{}",
                    fg_path(&ff), fg_path(&tf_s), sz as i64, color, border_part, bg_part);
                if fget(t, "rot").abs() > 0.5 {
                    let ang = fget(t, "rot") * std::f64::consts::PI / 180.0;
                    let cv = format!("color=c=black@0.0:s={}x{},format=rgba,{}:x=(w-text_w)/2:y=(h-text_h)/2,rotate={:.5}:ow=iw:oh=ih:c=none[rtxt{}]",
                        ow as i64, oh as i64, base, ang, ti);
                    parts.push(cv);
                    rot_texts.push((*ti, nx, ny, en));
                } else {
                    chain.push(format!("{}:x=(w*{:.4})-(text_w/2):y=(h*{:.4})-(text_h/2){}", base, nx, ny, en));
                }
            }
        }
        parts.push(format!("{}concat=n={}:v=1:a=0[vcat]", v_labels.join(""), n));
        let mut cur_v = "vcat".to_string();
        if !chain.is_empty() {
            parts.push(format!("[vcat]{}[vbase]", chain.join(",")));
            cur_v = "vbase".into();
        }
        for (k, pp) in pip_rt.iter().enumerate() {
            let ox = ((ow - pp.w as f64) * pp.x).round() as i64;
            let oy = ((oh - pp.h as f64) * pp.y).round() as i64;
            let p0 = (pp.start_ms / 1000.0).max(0.0);
            let p1 = pp.end_ms / 1000.0;
            let mut p_en = String::new();
            if p0 > 0.01 || (p1 > 0.01 && p1 < out_dur - 0.05) {
                let end = if p1 > 0.0 { p1.min(out_dur) } else { out_dur };
                p_en = format!(":enable='between(t,{:.3},{:.3})'", p0, end);
            }
            parts.push(format!("[{}:v]scale={}:{},setsar=1[pipv{}]", pp.idx, pp.w, pp.h, k));
            parts.push(format!("[{}][pipv{}]overlay={}:{}:eof_action=pass{}[vpip{}]", cur_v, k, ox, oy, p_en, k));
            cur_v = format!("vpip{}", k);
        }
        for (k, rt) in rot_texts.iter().enumerate() {
            let ox = (rt.1 * ow).round() as i64;
            let oy = (rt.2 * oh).round() as i64;
            parts.push(format!("[{}][rtxt{}]overlay={}-overlay_w/2:{}-overlay_h/2:shortest=0{}[vrt{}]", cur_v, rt.0, ox, oy, rt.3, k));
            cur_v = format!("vrt{}", k);
        }
        if cur_v != "vout" { parts.push(format!("[{}]null[vout]", cur_v)); }
    }

    // 音频
    let want_audio = info_has_audio(&info) && !bget(opts, "muted");
    let has_bgm = bgm_idx >= 0;
    if want_audio {
        if n > 1 {
            let mut outs = String::new();
            for i in 0..n { outs.push_str(&format!("[asplit{}]", i)); }
            parts.push(format!("[0:a]asplit={}{}", n, outs));
        } else {
            parts.push("[0:a]anull[asplit0]".into());
        }
        for (i, sg) in segs.iter().enumerate() {
            let mut af = format!("[asplit{}]atrim=start={:.3}:end={:.3},asetpts=PTS-STARTPTS", i, sg.s, sg.e);
            if (speed - 1.0).abs() > 1e-9 { af.push_str(&format!(",{}", atempo_chain(speed))); }
            if i > 0 && sg.gap_before_ms > 0.0 {
                let d = sg.gap_before_ms.round() as i64; af.push_str(&format!(",adelay={0}|{0}|{0}|{0}|{0}|{0}|{0}|{0}", d));
            }
            parts.push(format!("{}[aseg{}]", af, i));
            a_labels.push(format!("[aseg{}]", i));
        }
        parts.push(format!("{}concat=n={}:v=0:a=1[acat]", a_labels.join(""), n));
        let vol = clampf(if !has_f(opts, "volume") { 1.0 } else { fget(opts, "volume") }, 0.0, 4.0);
        let vol_str = if (vol - 1.0).abs() > 0.01 { format!("volume={:.3}", vol) } else { "anull".into() };
        if has_bgm {
            let bgm = opts.get("bgm").cloned().unwrap_or_else(|| json!({}));
            let bvol = if has_f(&bgm, "volume") { fget(&bgm, "volume") } else { 0.25 };
            parts.push(bgm_chain(bgm_idx, bvol, out_dur, fget(&bgm, "fadeIn"), fget(&bgm, "fadeOut"), "abgm"));
            let duck = bgm.get("duck").and_then(|v| v.as_bool()) != Some(false);
            if duck {
                parts.push(format!("[acat]{},aformat=sample_fmts=fltp:sample_rates=44100:channel_layouts=stereo,asplit=2[amain][asc]", vol_str));
                parts.push("[abgm][asc]sidechaincompress=threshold=0.05:ratio=8:attack=15:release=280[abgmduck]".into());
                parts.push("[amain][abgmduck]amix=inputs=2:duration=first:dropout_transition=0[aout]".into());
            } else {
                parts.push(format!("[acat]{},aformat=sample_fmts=fltp:sample_rates=44100:channel_layouts=stereo[amain]", vol_str));
                parts.push("[amain][abgm]amix=inputs=2:duration=first:dropout_transition=0[aout]".into());
            }
        } else {
            parts.push(format!("[acat]{}[aout]", vol_str));
        }
    } else if has_bgm {
        let bgm = opts.get("bgm").cloned().unwrap_or_else(|| json!({}));
        let bvol = if has_f(&bgm, "volume") { fget(&bgm, "volume") } else { 0.25 };
        parts.push(bgm_chain(bgm_idx, bvol, out_dur, fget(&bgm, "fadeIn"), fget(&bgm, "fadeOut"), "aout"));
    }

    let mut args2 = args.clone();
    args2.extend(["-filter_complex".into(), parts.join(";")]);
    if has_video { args2.extend(["-map".into(), "[vout]".into()]); }
    if want_audio || has_bgm { args2.extend(["-map".into(), "[aout]".into()]); } else { args2.push("-an".into()); }
    if has_video {
        args2.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-pix_fmt".into(), "yuv420p".into()]);
        let bq = if sget(opts, "bitrate").is_empty() { "mid" } else { sget(opts, "bitrate") };
        let crf = match bq { "low" => "26", "high" => "18", _ => "21" };
        args2.extend(["-crf".into(), crf.into()]);
        let fps = fget(opts, "fps");
        if fps > 0.0 { args2.extend(["-r".into(), format!("{}", fps)]); }
    }
    if want_audio || has_bgm { args2.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "192k".into()]); }
    args2.extend(["-t".into(), format!("{:.3}", out_dur), "-movflags".into(), "+faststart".into()]);
    let raw_name = if sget(opts, "name").is_empty() { format!("{}_剪辑", file_stem(&input)) } else { sget(opts, "name").to_string() };
    let out = ctx.out_path(&format!("{}.mp4", clean_name(&raw_name)));
    args2.push(out.clone());
    let r = ctx.run(args2, out_dur, Some(&out)).await;
    // 清理临时文本
    let job_tag = ctx.job_id.clone().unwrap_or_else(|| format!("j{}", now_ms()));
    for ti in 0..arr(opts, "texts").len() {
        let _ = fs::remove_file(ctx.tmp_dir.join(format!("text_{}_{}.txt", job_tag, ti)));
    }
    if r.ok { json!({ "ok": true, "path": out }) } else { json!({ "ok": false, "error": r.error, "cancelled": r.cancelled }) }
}

