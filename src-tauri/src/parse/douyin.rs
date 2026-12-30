use super::*;

/* ---------------- 抖音 ---------------- */
pub(super) async fn parse_douyin(url: &str, cookie: &str, prefer_no_wm: bool) -> Result<Value, PErr> {
    let resp = http::get_text(url, UA_IOS, "https://www.douyin.com/", cookie, 20000).await;
    if !resp.ok && resp.body.is_empty() {
        return Err(PErr::new("douyin", format!("抖音页面读取失败 HTTP {}", resp.code)));
    }
    let body = unescape(&resp.body);
    let mut item = douyin_from_body(&resp.body, prefer_no_wm);
    if item["videoUrl"].as_str().unwrap_or("").is_empty() {
        let id = grab(&body, r#""aweme_id":"(\d{15,25})""#);
        if !id.is_empty() {
            let api = format!("https://www.iesdouyin.com/web/api/v2/aweme/iteminfo/?item_ids={}", id);
            let r2 = http::get_text(&api, UA_IOS, "https://www.iesdouyin.com/", cookie, 15000).await;
            if r2.ok {
                let b2 = unescape(&r2.body);
                let pa = grab(&b2, r#""play_addr":\{"uri":"[^"]*","url_list":\["([^"]+)""#);
                if !pa.is_empty() {
                    let clean = if prefer_no_wm { pa.replace("playwm", "play") } else { pa };
                    item["videoUrl"] = json!(clean);
                    item["noWatermark"] = json!(prefer_no_wm);
                    push_variant(&mut item, make_variant(if prefer_no_wm { "原画 · 无水印" } else { "原画 · 平台原链" }, &clean));
                }
            }
        }
    }
    if item["videoUrl"].as_str().unwrap_or("").is_empty() && !item["images"].as_array().map(|a| a.is_empty()).unwrap_or(true) {
        item["platformName"] = json!("图文");
    }
    Ok(item)
}

/// 从已下载的抖音页面正文提取媒体信息（纯函数，供离线回归测试）
fn douyin_from_body(raw: &str, prefer_no_wm: bool) -> Value {
    let body = unescape(raw);
    let mut item = new_item("douyin");
    item["referer"] = json!("https://www.douyin.com/");
    let mut title = grab(&body, r"<title>([^<]{1,160})</title>");
    if title.ends_with(" - 抖音") { title = title.trim_end_matches(" - 抖音").to_string(); }
    let desc = grab(&body, r#""desc":"([^"]{1,300})"#);
    if !desc.is_empty() && (title.is_empty() || desc.chars().count() > title.chars().count()) { title = desc; }
    item["title"] = json!(clean_title(&title));
    item["author"] = json!(clean_title(&grab(&body, r#""nickname":"([^"]{1,60})""#)));
    let mut cover = grab(&body, r#""origin_cover":\{"uri":"[^"]*","url_list":\["([^"]+)""#);
    if cover.is_empty() { cover = grab(&body, r#""cover":\{"uri":"[^"]*","url_list":\["([^"]+)""#); }
    item["cover"] = json!(cover);
    if let Ok(ms) = grab(&body, r#""duration":(\d{3,9})"#).parse::<f64>() {
        item["durationSec"] = json!((ms / 1000.0).floor());
    }

    // 图文作品
    if let Some(img_at) = body.find("\"images\":[") {
        let arr = balanced_json(&body, img_at + 9);
        if arr.len() > 2 {
            let urls = grab_all(&arr, r#""url_list":\["([^"]+)""#);
            let mut seen: HashSet<String> = HashSet::new();
            let mut imgs: Vec<String> = Vec::new();
            for u in urls {
                if imgs.len() >= 12 { break; }
                if u.len() > 10 && seen.insert(u.clone()) { imgs.push(u); }
            }
            if !imgs.is_empty() {
                if item["cover"].as_str().unwrap_or("").is_empty() { item["cover"] = json!(imgs[0]); }
                item["images"] = json!(imgs);
            }
        }
    }

    let play_addr = grab(&body, r#""play_addr":\{"uri":"[^"]*","url_list":\["([^"]+)""#);
    if !play_addr.is_empty() {
        let clean = if prefer_no_wm { play_addr.replace("/playwm/", "/play/").replace("playwm", "play") } else { play_addr.clone() };
        item["videoUrl"] = json!(clean);
        item["noWatermark"] = json!(prefer_no_wm);
        push_variant(&mut item, make_variant(if prefer_no_wm { "原画 · 无水印" } else { "原画 · 平台原链" }, &clean));
        if prefer_no_wm {
            let u2 = clean.replace("ratio=1080p", "ratio=720p");
            if u2 != clean { push_variant(&mut item, make_variant("720P · 无水印", &u2)); }
        }
    }
    if item["videoUrl"].as_str().unwrap_or("").is_empty() {
        for cand in grab_all(&body, r#"(https?://[^"\\\s]+?\.mp4[^"\\\s]*)"#) {
            if cand.contains("playwm") { continue; }
            let nowm = !cand.contains("watermark");
            item["videoUrl"] = json!(cand);
            item["noWatermark"] = json!(nowm);
            push_variant(&mut item, make_variant(if nowm { "视频 · 无水印" } else { "视频直链" }, &cand));
            break;
        }
    }
    item
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn douyin_body_prefers_no_watermark_and_builds_720_variant() {
        let raw = r#"<html><title>示例 - 抖音</title>{"desc":"离线样本标题","nickname":"测试作者","origin_cover":{"uri":"c","url_list":["https://p.example.com/c.jpg"]},"duration":12345,"play_addr":{"uri":"v","url_list":["https://v.example.com/playwm/demo.mp4?ratio=1080p"]},"images":[]}</html>"#;
        let item = douyin_from_body(raw, true);
        assert_eq!(item["title"], "离线样本标题");
        assert_eq!(item["author"], "测试作者");
        assert_eq!(item["cover"], "https://p.example.com/c.jpg");
        assert_eq!(item["durationSec"], 12.0);
        assert_eq!(item["videoUrl"], "https://v.example.com/play/demo.mp4?ratio=1080p");
        assert_eq!(item["noWatermark"], true);
        let vars = item["variants"].as_array().unwrap();
        assert_eq!(vars.len(), 2);
        assert_eq!(vars[0]["label"], "原画 · 无水印");
        assert_eq!(vars[1]["url"], "https://v.example.com/play/demo.mp4?ratio=720p");
        assert_eq!(vars[1]["label"], "720P · 无水印");
    }

    #[test]
    fn douyin_body_extracts_image_post() {
        let raw = r#"{"desc":"图文样本","images":[{"url_list":["https://img.example.com/a.jpg","https://img.example.com/a.jpg"]},{"url_list":["https://img.example.com/b.jpg"]}]}"#;
        let item = douyin_from_body(raw, true);
        let imgs: Vec<&str> = item["images"].as_array().unwrap().iter().filter_map(|x| x.as_str()).collect();
        assert_eq!(imgs, vec!["https://img.example.com/a.jpg", "https://img.example.com/b.jpg"]);
        assert_eq!(item["cover"], "https://img.example.com/a.jpg");
        assert_eq!(item["videoUrl"], "");
    }
}
