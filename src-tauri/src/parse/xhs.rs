use super::*;

/* ---------------- 小红书 ---------------- */
fn parse_xhs_state(body: &str) -> Option<Value> {
    let mark = "window.__INITIAL_STATE__=";
    let i = body.find(mark)?;
    let start = i + mark.len();
    let end = body[start..].find("</script>").map(|x| start + x).unwrap_or(body.len());
    let mut txt = body[start..end].trim().to_string();
    if txt.ends_with(';') { txt.pop(); }
    let txt = txt.replace("undefined", "null");
    let st: Value = serde_json::from_str(&txt).ok()?;
    if let Some(n) = st.pointer("/noteData/data/noteData") {
        if n.is_object() { return Some(n.clone()); }
    }
    if let Some(om) = st.get("note").and_then(|v| v.as_object()) {
        for (_, e) in om {
            if let Some(n) = e.get("note") {
                if n.is_object() { return Some(n.clone()); }
            }
        }
    }
    None
}

fn gear_label(short: u32, w: u32, h: u32, size: f64) -> String {
    let mut out = hls::label_for_height(short);
    if w > 0 && h > 0 { out.push_str(&format!(" · {}×{}", w, h)); }
    if size > 0.0 { out.push_str(&format!(" · {:.1}MB", (size / 1048576.0 * 10.0).round() / 10.0)); }
    out
}

pub(super) async fn parse_xhs(url: &str, cookie: &str) -> Result<Value, PErr> {
    let reference = "https://www.xiaohongshu.com/";
    let mut landed = url.to_string();
    let resp = http::get_text(&landed, UA_IOS, reference, cookie, 20000).await;
    if !resp.ok { return Err(PErr::new("xhs", format!("小红书页面读取失败 HTTP {}", resp.code))); }
    let mut body = resp.body.clone();
    if !resp.url.is_empty() { landed = resp.url.clone(); }
    if body.len() < 3000 && !body.contains("__INITIAL_STATE__") && body.contains("xiaohongshu.com") {
        let loc = grab(&body, r#"href="(https://www\.xiaohongshu\.com[^"]+)""#);
        if loc.len() > 10 {
            let real = loc.replace("&amp;", "&");
            let r2 = http::get_text(&real, UA_IOS, reference, cookie, 20000).await;
            if r2.ok {
                body = r2.body.clone();
                landed = if r2.url.is_empty() { real } else { r2.url.clone() };
            }
        }
    }
    let mut note = parse_xhs_state(&body);
    if note.is_none() {
        let pc = http::get_text(&landed, UA_PC, reference, cookie, 20000).await;
        if pc.ok {
            if let Some(n2) = parse_xhs_state(&pc.body) {
                if !pc.url.is_empty() { landed = pc.url.clone(); }
                note = Some(n2);
            }
        }
    }
    if note.is_none() {
        if let Some(nid) = Regex::new(r"/(?:explore|discovery/item)/([0-9a-fA-F]{16,32})").ok()
            .and_then(|re| re.captures(&landed)).and_then(|c| c.get(1)).map(|m| m.as_str().to_string()) {
            let canon = format!("https://www.xiaohongshu.com/explore/{}", nid);
            for ua in [UA_PC, UA_IOS] {
                let rr = http::get_text(&canon, ua, reference, cookie, 20000).await;
                if rr.ok {
                    if let Some(n3) = parse_xhs_state(&rr.body) {
                        note = Some(n3);
                        break;
                    }
                }
            }
        }
    }
    let note = match note {
        Some(n) => n,
        None => return Err(PErr::new("xhs", "小红书笔记读取失败（可能需要登录 Cookie 或页面已改版）")),
    };
    let mut item = new_item("xhs");
    item["referer"] = json!(reference);
    let mut title = note.get("title").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if title.is_empty() { title = note.get("desc").and_then(|v| v.as_str()).unwrap_or("").to_string(); }
    item["title"] = json!(truncate_chars(&clean_title(&title), 60));
    let user = note.get("user");
    let author = user.and_then(|u| u.get("nickname").or_else(|| u.get("nickName")).or_else(|| u.get("nick_name")))
        .and_then(|v| v.as_str()).unwrap_or("");
    item["author"] = json!(author);
    let mut imgs: Vec<String> = Vec::new();
    if let Some(il) = note.get("imageList").and_then(|v| v.as_array()) {
        for g in il {
            let mut iu = String::new();
            if let Some(infos) = g.get("infoList").and_then(|v| v.as_array()) {
                for info in infos {
                    if info.get("imageScene").and_then(|v| v.as_str()) == Some("WB_DFT") {
                        if let Some(u) = info.get("url").and_then(|v| v.as_str()) {
                            if u.len() > 10 { iu = u.to_string(); break; }
                        }
                    }
                }
            }
            if iu.is_empty() {
                iu = g.get("urlDefault").or_else(|| g.get("url")).and_then(|v| v.as_str()).unwrap_or("").to_string();
            }
            if iu.len() > 10 { imgs.push(iu); }
        }
    }
    if !imgs.is_empty() { item["cover"] = json!(imgs[0]); }

    let mut origin = String::new();
    if let Some(key) = note.pointer("/video/consumer/originVideoKey").and_then(|v| v.as_str()) {
        if key.len() > 10 { origin = format!("https://sns-video-hw.xhscdn.com/{}", key); }
    }
    let mut origin_dims = String::new();
    if !origin.is_empty() {
        let osize = http::probe_size(&origin, UA_IOS, reference, cookie).await;
        if osize > 0 {
            let (dw, dh) = http::probe_dims(&origin, UA_IOS, reference, cookie).await;
            if dw > 0 && dh > 0 { origin_dims = format!("{}×{}", dw, dh); }
            let label = format!("原画 · 无水印{}{} · {:.1}MB",
                if origin_dims.is_empty() { "" } else { " · " },
                origin_dims,
                (osize as f64 / 1048576.0 * 10.0).round() / 10.0);
            push_variant(&mut item, make_variant(&label, &origin));
        }
    }
    // 网页流
    let mut streams: Vec<(u32, u32, f64, String)> = Vec::new();
    if let Some(stream) = note.pointer("/video/media/stream") {
        for codec in ["h264", "h265", "av1", "h266"] {
            if let Some(arr) = stream.get(codec).and_then(|v| v.as_array()) {
                for x in arr {
                    if let Some(mu) = x.get("masterUrl").and_then(|v| v.as_str()) {
                        if mu.len() > 10 {
                            streams.push((
                                x.get("width").and_then(|v| v.as_u64()).unwrap_or(0) as u32,
                                x.get("height").and_then(|v| v.as_u64()).unwrap_or(0) as u32,
                                x.get("size").and_then(|v| v.as_f64()).unwrap_or(0.0),
                                mu.to_string(),
                            ));
                        }
                    }
                }
            }
        }
    }
    streams.sort_by(|a, b| b.1.cmp(&a.1).then(b.2.partial_cmp(&a.2).unwrap_or(std::cmp::Ordering::Equal)));
    let mut seen_dims: HashSet<String> = HashSet::new();
    for (w, h, sz, mu) in streams {
        if item["variants"].as_array().map(|a| a.len()).unwrap_or(0) >= 6 { break; }
        let key = format!("{}x{}", w, h);
        if !seen_dims.insert(key.clone()) { continue; }
        if !origin_dims.is_empty() && key == origin_dims { continue; }
        let short = if w > 0 && h > 0 { w.min(h) } else { h };
        let label = format!("{} · 带角标", gear_label(short, w, h, sz));
        push_variant(&mut item, make_variant(&label, &mu));
    }
    let has_variants = item["variants"].as_array().map(|a| !a.is_empty()).unwrap_or(false);
    if has_variants {
        item["videoUrl"] = json!(item["variants"][0]["url"]);
        item["noWatermark"] = json!(true);
        item["platformName"] = json!("小红书");
    } else if !imgs.is_empty() {
        item["images"] = json!(imgs.into_iter().take(12).collect::<Vec<_>>());
    }
    Ok(item)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn xhs_state_extracts_note_data_and_tolerates_undefined() {
        let body = r#"<html><script>window.__INITIAL_STATE__={"noteData":{"data":{"noteData":{"title":"小红书离线样本","desc":"描述","user":{"nickname":"小红薯","avatar":undefined},"imageList":[]}}}}</script></html>"#;
        let n = parse_xhs_state(body).expect("should parse noteData");
        assert_eq!(n["title"], "小红书离线样本");
        assert_eq!(n["user"]["nickname"], "小红薯");
        assert!(n["user"]["avatar"].is_null());
    }

    #[test]
    fn xhs_state_falls_back_to_note_map() {
        let body = r#"<script>window.__INITIAL_STATE__={"note":{"abc":{"note":{"title":"旧结构样本","video":undefined}}}};</script>"#;
        let n = parse_xhs_state(body).expect("should parse note map");
        assert_eq!(n["title"], "旧结构样本");
        assert!(n["video"].is_null());
        assert!(parse_xhs_state("<html>no state</html>").is_none());
    }
}
