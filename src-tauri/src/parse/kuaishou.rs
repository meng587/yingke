use super::*;

/* ---------------- 快手 ---------------- */
fn decode_shift_minus_one(s: &str) -> String {
    let mut out = String::new();
    for ch in s.chars() {
        let c = ch as i32 - 1;
        if !(32..=126).contains(&c) { return String::new(); }
        out.push((c as u8) as char);
    }
    out
}

pub(super) async fn parse_kuaishou(url: &str, cookie: &str) -> Result<Value, PErr> {
    let resp = http::get_text(url, UA_ANDROID, "https://www.kuaishou.com/", cookie, 20000).await;
    if !resp.ok { return Err(PErr::new("kuaishou", format!("快手页面读取失败 HTTP {}", resp.code))); }
    let body = unescape(&resp.body);
    let has_ks_media = body.contains("srcNoMark") || body.contains("mainMvUrls") || body.contains("\"atlas\"") || body.contains("photoUrl");
    if !has_ks_media && (body.contains("作品可能已被删除或尚未上传") || body.contains("\"result\":223")) {
        return Err(PErr::new("kuaishou", "快手作品已删除或不存在（作品可能尚未上传）"));
    }
    let mut item = kuaishou_from_body(&body);
    let title = item["title"].as_str().unwrap_or("").to_string();
    let no_media = item["variants"].as_array().map(|a| a.is_empty()).unwrap_or(true)
        && item["images"].as_array().map(|a| a.is_empty()).unwrap_or(true);
    if no_media {
        let final_url = resp.url.clone();
        let is_profile = title.contains("快手主页") || body.contains("\"userProfile\"")
            || final_url.contains("/profile/") || Regex::new(r"/user/[0-9A-Za-z_-]+").map(|re| re.is_match(&final_url)).unwrap_or(false);
        if is_profile {
            return Err(PErr::new("kuaishou", "快手短链指向的是用户主页，未包含具体视频；请复制具体视频作品的分享链接后重试"));
        }
    }
    if item["variants"].as_array().map(|a| a.is_empty()).unwrap_or(true)
        && !item["images"].as_array().map(|a| a.is_empty()).unwrap_or(true) {
        item["platformName"] = json!("图文");
    }
    // 抑制未使用变量告警（photoId 仅用于校验页面）
    let _ = decode_shift_minus_one("");
    Ok(item)
}

/// 从已下载的快手页面正文提取媒体信息（纯函数，供离线回归测试）
fn kuaishou_from_body(body: &str) -> Value {
    let mut item = new_item("kuaishou");
    item["referer"] = json!("https://www.kuaishou.com/");
    let mut title = grab(&body, r#""caption":"([^"]{1,300})""#);
    if title.is_empty() {
        title = grab(&body, r"<title>([^<]{1,160})</title>").trim_end_matches(" - 快手").to_string();
    }
    item["title"] = json!(clean_title(&title));
    let mut author = grab(&body, r#""userName":"([^"]{1,60})""#);
    if author.is_empty() { author = grab(&body, r#""name":"([^"]{1,60})""#); }
    item["author"] = json!(clean_title(&author));
    item["cover"] = json!(grab(&body, r#""coverUrl":"([^"]+)""#));

    // 图集
    if let Some(at) = body.find("\"atlas\":{") {
        if let Some(brace) = body[at..].find('{') {
            let obj = balanced_json(&body, at + brace);
            if obj.len() > 2 {
                let urls = grab_all(&obj, r#""url":"([^"]+)""#);
                let mut imgs: Vec<String> = Vec::new();
                for u in urls {
                    if imgs.len() >= 12 { break; }
                    if u.len() > 10 && !imgs.contains(&u) &&
                        (u.contains(".jpg") || u.contains(".jpeg") || u.contains(".png") || u.contains(".webp")) {
                        imgs.push(u);
                    }
                }
                if !imgs.is_empty() {
                    if item["cover"].as_str().unwrap_or("").is_empty() { item["cover"] = json!(imgs[0]); }
                    item["images"] = json!(imgs);
                }
            }
        }
    }

    let src_no_mark = grab(&body, r#""srcNoMark":"([^"]+)""#);
    let main_mv = grab(&body, r#""mainMvUrls":\[\{"url":"([^"]+)""#);
    let photo_url = grab(&body, r#""photoUrl":"([^"]+)""#);
    let mut cands: Vec<String> = Vec::new();
    for c in [&src_no_mark, &main_mv, &photo_url] {
        if !c.is_empty() { push_unique(&mut cands, c); }
    }
    for m in grab_all(&body, r#"(https?://[^"\\\s]+?\.mp4[^"\\\s]*)"#) { push_unique(&mut cands, &m); }
    if !cands.is_empty() {
        item["videoUrl"] = json!(cands[0]);
        item["noWatermark"] = json!(!cands[0].contains("watermark"));
        let mut seen_mv: HashSet<String> = HashSet::new();
        if let Some(main_at) = body.find("\"mainMvUrls\":[") {
            if let Some(br) = body[main_at..].find('[') {
                let arr = balanced_json(&body, main_at + br);
                if arr.len() > 2 {
                    let mut oj = 0usize;
                    while let Some(ob) = arr[oj..].find('{') {
                        let obj = balanced_json(&arr, oj + ob);
                        if obj.len() < 3 { break; }
                        oj = oj + ob + obj.len();
                        let u = grab(&obj, r#""url"\s*:\s*"([^"]+)""#);
                        if u.len() <= 10 || seen_mv.contains(&u) { continue; }
                        seen_mv.insert(u.clone());
                        let w = grab(&obj, r#""width"\s*:\s*(\d+)"#).parse::<u32>().unwrap_or(0);
                        let h = grab(&obj, r#""height"\s*:\s*(\d+)"#).parse::<u32>().unwrap_or(0);
                        let br_val = grab(&obj, r#""bitrate"\s*:\s*(\d+)"#).parse::<f64>().unwrap_or(0.0);
                        let short = if w > 0 && h > 0 { w.min(h) } else { h };
                        let label = if short > 0 {
                            let mut lb = format!("{}", hls::label_for_height(short));
                            if w > 0 && h > 0 { lb.push_str(&format!(" · {}×{}", w, h)); }
                            if br_val > 0.0 { lb.push_str(&format!(" · {:.2}Mbps", br_val / 1024.0 / 10.0)); }
                            lb
                        } else if item["variants"].as_array().map(|a| a.is_empty()).unwrap_or(true) {
                            "原画 · 无水印".to_string()
                        } else {
                            format!("线路{}", item["variants"].as_array().map(|a| a.len()).unwrap_or(0) + 1)
                        };
                        let mut v = make_variant(&label, &u);
                        if short > 0 { v["height"] = json!(short); }
                        push_variant(&mut item, v);
                        if item["variants"].as_array().map(|a| a.len()).unwrap_or(0) == 1 {
                            item["videoUrl"] = json!(u);
                            item["noWatermark"] = json!(!u.contains("watermark"));
                        }
                    }
                }
            }
        }
        for eu in [&src_no_mark, &main_mv, &photo_url] {
            if eu.len() <= 10 || seen_mv.contains(eu.as_str()) { continue; }
            seen_mv.insert(eu.clone());
            push_variant(&mut item, make_variant("备用 · 无水印", eu));
        }
        if item["variants"].as_array().map(|a| a.is_empty()).unwrap_or(true) {
            push_variant(&mut item, make_variant("视频 · 无水印", &cands[0]));
        }
    }
    item
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kuaishou_body_parses_main_mv_urls_with_labels() {
        let body = r#"{"caption":"快手离线样本","userName":"快手作者","coverUrl":"https://p.example.com/k.jpg","mainMvUrls":[{"url":"https://v.example.com/ks-720.mp4","width":720,"height":1280,"bitrate":1800000},{"url":"https://v.example.com/ks-1080.mp4","width":1080,"height":1920,"bitrate":3600000}]}"#;
        let item = kuaishou_from_body(body);
        assert_eq!(item["title"], "快手离线样本");
        assert_eq!(item["author"], "快手作者");
        assert_eq!(item["cover"], "https://p.example.com/k.jpg");
        assert_eq!(item["videoUrl"], "https://v.example.com/ks-720.mp4");
        let vars = item["variants"].as_array().unwrap();
        assert_eq!(vars.len(), 2);
        assert_eq!(vars[0]["url"], "https://v.example.com/ks-720.mp4");
        let lb0 = vars[0]["label"].as_str().unwrap();
        assert!(lb0.contains("720×1280") && lb0.contains("Mbps"), "label={lb0}");
        assert_eq!(vars[1]["url"], "https://v.example.com/ks-1080.mp4");
        let lb1 = vars[1]["label"].as_str().unwrap();
        assert!(lb1.contains("1080×1920"), "label={lb1}");
    }

    #[test]
    fn kuaishou_body_extracts_atlas_images() {
        let body = r#"{"caption":"图集样本","userName":"作者","atlas":{"id":"x","list":[{"url":"https://img.example.com/1.jpg"},{"url":"https://img.example.com/2.jpg"},{"url":"https://img.example.com/2.jpg"}],"size":2}}"#;
        let item = kuaishou_from_body(body);
        let imgs: Vec<&str> = item["images"].as_array().unwrap().iter().filter_map(|x| x.as_str()).collect();
        assert_eq!(imgs, vec!["https://img.example.com/1.jpg", "https://img.example.com/2.jpg"]);
        assert_eq!(item["cover"], "https://img.example.com/1.jpg");
        assert!(item["variants"].as_array().unwrap().is_empty());
    }
}
