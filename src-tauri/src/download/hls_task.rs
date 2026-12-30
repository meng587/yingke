use super::*;

/* ---------------- HLS 下载 ---------------- */
fn split_hls_url(raw: &str) -> (String, u32, String) {
    if let Some(hash) = raw.find('#') {
        let base = raw[..hash].to_string();
        let frag = &raw[hash + 1..];
        if let Some(rest) = frag.strip_prefix("ykh=") {
            let h = rest.split('&').next().unwrap_or("").parse::<u32>().unwrap_or(0);
            return (base, h, String::new());
        }
        if frag.starts_with("http://") || frag.starts_with("https://") {
            return (base, 0, frag.to_string());
        }
    }
    (raw.to_string(), 0, String::new())
}

fn decrypt_segment(data: Vec<u8>, key: &[u8], iv: &[u8; 16]) -> Vec<u8> {
    use cbc::cipher::block_padding::Pkcs7;
    use cbc::cipher::{BlockDecryptMut, KeyIvInit};
    if key.len() != 16 { return data; }
    let mut buf = data;
    match cbc::Decryptor::<aes::Aes128>::new_from_slices(key, iv) {
        Ok(dec) => dec.decrypt_padded_mut::<Pkcs7>(&mut buf).map(|s| s.to_vec()).unwrap_or(buf),
        Err(_) => buf,
    }
}

fn iv_from_key(key: &Option<hls::Key>, seq: u64) -> [u8; 16] {
    let mut iv = [0u8; 16];
    if let Some(k) = key {
        if !k.iv.is_empty() {
            let hex = k.iv.trim_start_matches("0x").trim_start_matches("0X");
            let padded = format!("{:0>32}", hex);
            if let Some(bytes) = hex_decode(padded.as_str()) {
                if bytes.len() == 16 { iv.copy_from_slice(&bytes); return iv; }
            }
        }
    }
    iv[8..16].copy_from_slice(&seq.to_be_bytes());
    iv
}

fn hex_decode(s: &str) -> Option<Vec<u8>> {
    if s.len() % 2 != 0 { return None; }
    let mut out = Vec::with_capacity(s.len() / 2);
    let b = s.as_bytes();
    let val = |c: u8| -> Option<u8> {
        match c { b'0'..=b'9' => Some(c - b'0'), b'a'..=b'f' => Some(c - b'a' + 10), b'A'..=b'F' => Some(c - b'A' + 10), _ => None }
    };
    let mut i = 0;
    while i < b.len() {
        out.push((val(b[i])? << 4) | val(b[i + 1])?);
        i += 2;
    }
    Some(out)
}

async fn download_hls_segments(
    app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>, pl: &hls::Playlist, dir: &Path,
    prefix: &str, ua: &str, referer: &str, track_progress: bool,
) -> Result<Vec<u8>, String> {
    let _ = fs::create_dir_all(dir);
    let hdr = format!("Referer: {}\r\nUser-Agent: {}\r\n", if referer.is_empty() { "https://www.bilibili.com/" } else { referer }, ua);
    // 密钥
    let mut key_bytes: Option<Vec<u8>> = None;
    if let Some(k) = pl.segments.iter().find_map(|s| s.key.as_ref()) {
        if !k.uri.is_empty() {
            let kr = http::get_buf(&k.uri, ua, referer, "", 20000).await;
            if !kr.ok { return Err("HLS 解密密钥获取失败".into()); }
            key_bytes = Some(kr.buf);
        }
    }
    let _ = &hdr;
    let total = pl.segments.len();
    if track_progress {
        update_task(app, id, |t| {
            t["segTotal"] = json!(total);
            t["segDone"] = json!(0);
            t["stage"] = json!(format!("下载分片 0/{}", total));
        });
        emit_tasks(app);
    }
    let mut done_count = 0usize;
    let mut last_emit = 0u64;
    let mut results: Vec<Option<Vec<u8>>> = vec![None; total];
    let concurrency = 4usize;
    let mut idx = 0usize;
    while idx < total {
        if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
        let end = (idx + concurrency).min(total);
        let mut futs = Vec::new();
        for i in idx..end {
            let seg = pl.segments[i].clone();
            let ua = ua.to_string();
            let referer = referer.to_string();
            let key = key_bytes.clone();
            futs.push(async move {
                let mut last_err = String::new();
                for attempt in 0..3 {
                    if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
                    let r = http::get_buf(&seg.url, &ua, &referer, "", 30000).await;
                    if !r.ok {
                        last_err = format!("HTTP {}", r.code);
                        tokio::time::sleep(std::time::Duration::from_millis((300u64 << attempt).min(1200))).await;
                        continue;
                    }
                    let mut data = r.buf;
                    if let (Some(k), Some(kb)) = (&seg.key, &key) {
                        if !k.uri.is_empty() {
                            let iv = iv_from_key(&Some(k.clone()), seg.seq);
                            data = decrypt_segment(data, kb, &iv);
                        }
                    }
                    if data.is_empty() { last_err = "分片内容为空".into(); continue; }
                    return Ok::<Vec<u8>, String>(data);
                }
                Err(last_err)
            });
        }
        let fetched = join_all(futs).await;
        for (off, r) in fetched.into_iter().enumerate() {
            match r {
                Ok(data) => { results[idx + off] = Some(data); done_count += 1; }
                Err(e) => {
                    if ctrl.load(Ordering::Relaxed) || e.is_empty() { return Err(String::new()); }
                    return Err(format!("分片下载失败: {}", e));
                }
            }
        }
        // 落盘，降低内存占用
        for i in idx..end {
            if let Some(data) = results[i].take() {
                let seg_file = dir.join(format!("{}_{:05}.ts", prefix, i));
                tokio::fs::write(&seg_file, &data).await.map_err(|e| e.to_string())?;
            }
        }
        idx = end;
        if track_progress {
            let now = now_ms();
            if now.saturating_sub(last_emit) > 250 || done_count >= total {
                last_emit = now;
                update_task(app, id, |t| {
                    t["segDone"] = json!(done_count);
                    t["stage"] = json!(format!("下载分片 {}/{}", done_count, total));
                });
                emit_tasks(app);
            }
        }
    }
    // 合并为临时 TS
    let out_path = dir.join(format!("{}_all.ts", prefix));
    let mut f = tokio::fs::File::create(&out_path).await.map_err(|e| e.to_string())?;
    for i in 0..total {
        let seg_file = dir.join(format!("{}_{:05}.ts", prefix, i));
        if let Ok(data) = tokio::fs::read(&seg_file).await {
            f.write_all(&data).await.map_err(|e| e.to_string())?;
            let _ = tokio::fs::remove_file(&seg_file).await;
        }
    }
    f.flush().await.ok();
    Ok(Vec::new())
}

pub(super) async fn run_hls_task(app: &AppHandle, id: &str, ctrl: &Arc<AtomicBool>) -> Result<(), String> {
    let task = get_task(app, id).ok_or("任务不存在")?;
    let raw_url = task.get("url").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let (master_url, want_h, frag_audio) = split_hls_url(&raw_url);
    let (mut ua, mut referer, _) = headers_for(&task, &master_url);
    if task.get("platform").and_then(|v| v.as_str()) == Some("youtube") { ua = UA_PC.into(); }
    if referer.is_empty() { referer = task.get("referer").and_then(|v| v.as_str()).unwrap_or("").to_string(); }
    let file_path = task.get("filePath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let dir = PathBuf::from(format!("{}.hls", file_path));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    update_task(app, id, |t| { t["stage"] = json!("读取 HLS 播放列表…"); });
    emit_tasks(app);

    let mr = http::get_text(&master_url, &ua, &referer, "", 20000).await;
    if !mr.ok { return Err(format!("播放列表读取失败 HTTP {}", mr.code)); }
    let mut pl_url = master_url.clone();
    let mut pl = hls::parse_m3u8(&mr.body, &pl_url);
    let mut audio_url = String::new();
    if pl.has_master {
        if pl.variants.is_empty() { return Err("HLS 主列表没有可用清晰度".into()); }
        let mut pick = pl.variants[0].clone();
        if want_h > 0 {
            if let Some(v) = pl.variants.iter().find(|v| v.short_side == want_h) { pick = v.clone(); }
            else if let Some(v) = pl.variants.iter().filter(|v| v.short_side > 0 && v.short_side <= want_h)
                .max_by_key(|v| v.short_side) { pick = v.clone(); }
            else if let Some(v) = pl.variants.iter().min_by_key(|v| v.short_side) { pick = v.clone(); }
        } else {
            pick = pl.variants.iter().find(|v| v.short_side > 0 && v.short_side <= 1080).cloned()
                .unwrap_or_else(|| pl.variants.iter().max_by_key(|v| v.short_side).cloned().unwrap_or(pick));
            if let Some(best) = pl.variants.iter().max_by_key(|v| v.short_side) {
                if best.short_side <= 1080 { pick = best.clone(); }
            }
        }
        if !pl.audio.is_empty() {
            let grp = pick.group.clone();
            let au = pl.audio.iter()
                .find(|a| !grp.is_empty() && a.group == grp && a.default)
                .or_else(|| pl.audio.iter().find(|a| !grp.is_empty() && a.group == grp))
                .or_else(|| pl.audio.iter().find(|a| a.default))
                .or_else(|| pl.audio.first());
            if let Some(a) = au { audio_url = a.url.clone(); }
        }
        pl_url = pick.url.clone();
        let r2 = http::get_text(&pl_url, &ua, &referer, "", 20000).await;
        if !r2.ok { return Err(format!("子播放列表读取失败 HTTP {}", r2.code)); }
        pl = hls::parse_m3u8(&r2.body, &pl_url);
        if audio_url.is_empty() && !pl.audio.is_empty() {
            let au = pl.audio.iter().find(|a| a.default).or_else(|| pl.audio.first());
            if let Some(a) = au { audio_url = a.url.clone(); }
        }
    }
    if !frag_audio.is_empty() { audio_url = frag_audio; }
    if pl.segments.is_empty() { return Err("HLS 播放列表没有分片".into()); }

    let empty = download_hls_segments(app, id, ctrl, &pl, &dir, "v", &ua, &referer, true).await;
    if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
    empty?;
    let v_ts = dir.join("v_all.ts");

    let mut a_ts: Option<PathBuf> = None;
    if !audio_url.is_empty() {
        let ar = http::get_text(&audio_url, &ua, &referer, "", 20000).await;
        if ar.ok {
            let mut a_base = audio_url.clone();
            let mut apl = hls::parse_m3u8(&ar.body, &a_base);
            if apl.has_master && !apl.variants.is_empty() {
                let au0 = apl.audio.first().cloned();
                a_base = apl.variants[0].url.clone();
                let ar2 = http::get_text(&a_base, &ua, &referer, "", 20000).await;
                if ar2.ok {
                    apl = hls::parse_m3u8(&ar2.body, &a_base);
                    if apl.audio.is_empty() { if let Some(a) = au0 { apl.audio.push(a); } }
                }
            }
            if !apl.segments.is_empty() {
                let r = download_hls_segments(app, id, ctrl, &apl, &dir, "a", &ua, &referer, false).await;
                if ctrl.load(Ordering::Relaxed) { return Err(String::new()); }
                if r.is_ok() {
                    let p = dir.join("a_all.ts");
                    if p.exists() && fs::metadata(&p).map(|m| m.len() >= 100).unwrap_or(false) { a_ts = Some(p); }
                }
            }
        }
    }

    update_task(app, id, |t| { t["status"] = json!("muxing"); t["stage"] = json!("合并为 MP4…"); });
    emit_tasks(app);
    let _ = fs::remove_file(&file_path);
    let build_args = |reencode: bool| -> Vec<String> {
        let mut a: Vec<String> = vec!["-i".into(), v_ts.to_string_lossy().to_string()];
        if let Some(at) = &a_ts { a.push("-i".into()); a.push(at.to_string_lossy().to_string()); }
        if reencode {
            a.extend(["-c:v".into(), "libx264".into(), "-preset".into(), "veryfast".into(), "-crf".into(), "21".into(),
                "-pix_fmt".into(), "yuv420p".into(), "-c:a".into(), "aac".into(), "-b:a".into(), "192k".into()]);
        } else {
            a.extend(["-c".into(), "copy".into(), "-bsf:a".into(), "aac_adtstoasc".into()]);
        }
        if a_ts.is_some() { a.push("-shortest".into()); }
        a.extend(["-movflags".into(), "+faststart".into(), file_path.clone()]);
        a
    };
    let r = ffmpeg::run_ff(build_args(false), RunOpts::default()).await;
    let ok = r.ok && Path::new(&file_path).exists() && fs::metadata(&file_path).map(|m| m.len() >= 100).unwrap_or(false);
    if !ok {
        let _ = fs::remove_file(&file_path);
        let r2 = ffmpeg::run_ff(build_args(true), RunOpts::default()).await;
        if !(r2.ok && Path::new(&file_path).exists()) {
            return Err(format!("HLS 合并失败: {}", if r2.error.is_empty() { "ffmpeg 合并失败".into() } else { r2.error }));
        }
    }
    let _ = fs::remove_dir_all(&dir);
    let size = fs::metadata(&file_path).map(|m| m.len()).unwrap_or(0);
    update_task(app, id, |t| {
        t["status"] = json!("done");
        t["stage"] = json!("已完成");
        t["downloadedBytes"] = json!(size);
        t["totalBytes"] = json!(size);
        t["outPaths"] = json!([file_path]);
    });
    Ok(())
}

