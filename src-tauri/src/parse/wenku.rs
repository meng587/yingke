use super::*;

/* ---------------- 百度文库 ---------------- */
fn wenku_doc_id(url: &str) -> String {
    let mut id = grab(url, r"/view/([A-Za-z0-9_-]+)");
    if id.is_empty() { id = grab(url, r"[?&]doc_id=([A-Za-z0-9_-]+)"); }
    if let Some(dot) = id.find(".html") { id.truncate(dot); }
    id
}

pub(super) async fn parse_wenku_api(url: &str) -> Result<Value, PErr> {
    let doc_id = wenku_doc_id(url);
    if doc_id.len() < 6 {
        return Err(PErr::new("wenku", "百度文库链接格式不正确，没有识别到文档 ID"));
    }
    let reference = "https://wenku.baidu.com/";
    let info_url = format!("https://wenku.baidu.com/api/doc/getdocinfo?callback=cb&doc_id={}", doc_id);
    let info_resp = http::get_text(&info_url, UA_IOS, reference, "", 20000).await;
    if !info_resp.ok {
        return Err(PErr::new("wenku", format!("百度文库文档信息读取失败（HTTP {}），请稍后重试", info_resp.code)));
    }
    let body = info_resp.body.trim();
    let json_part = if let Some(start) = body.find('(') {
        let end = body.rfind(')').unwrap_or(body.len());
        if end > start { &body[start + 1..end] } else { body }
    } else { body };
    let info: Value = serde_json::from_str(json_part).map_err(|_| PErr::new("wenku", "百度文库文档信息解析失败，可能已改版"))?;
    let di = info.get("docInfo").cloned().unwrap_or_else(|| json!({}));
    let mut title = di.get("docTitle").and_then(|v| v.as_str())
        .or_else(|| info.get("title").and_then(|v| v.as_str())).unwrap_or("百度文库文档").to_string();
    title = title.split_whitespace().collect::<Vec<_>>().join(" ");
    for ext in [".docx", ".doc", ".pdf", ".pptx", ".ppt", ".xlsx", ".xls", ".txt"] {
        if title.to_lowercase().ends_with(ext) { let n = title.len() - ext.len(); title.truncate(n); break; }
    }
    let title = if title.is_empty() { "百度文库文档".to_string() } else { title };
    let pages = di.get("totalPageNum").and_then(|v| v.as_u64()).filter(|n| *n > 0)
        .or_else(|| di.get("freepagenum").and_then(|v| v.as_u64()).filter(|n| *n > 0)).unwrap_or(1);
    let md5 = info.get("md5sum").and_then(|v| v.as_str()).unwrap_or("");
    let rsign = info.get("rsign").and_then(|v| v.as_str()).unwrap_or("");
    if md5.is_empty() {
        return Err(PErr::new("wenku", "该百度文库文档暂无可提取的正文（可能需要登录或会员）"));
    }
    let txt_url = format!("https://wkretype.bdimg.com/retype/text/{}?rn={}&type=txt{}&rsign={}", doc_id, pages, md5, rsign);
    let txt_resp = http::get_text(&txt_url, UA_IOS, reference, "", 30000).await;
    if !txt_resp.ok {
        return Err(PErr::new("wenku", format!("百度文库正文读取失败（HTTP {}），请稍后重试", txt_resp.code)));
    }
    let raw_pages: Value = serde_json::from_str(&txt_resp.body).map_err(|_| PErr::new("wenku", "百度文库正文格式异常，可能需要登录或会员"))?;
    let mut text = String::new();
    if let Some(arr) = raw_pages.as_array() {
        for pg in arr {
            let mut page_text = String::new();
            if let Some(parags) = pg.get("parags").and_then(|v| v.as_array()) {
                for parag in parags {
                    if let Some(c) = parag.get("c").and_then(|v| v.as_str()) { page_text.push_str(c); }
                }
            }
            if !page_text.is_empty() {
                if !text.is_empty() { text.push('\n'); }
                text.push_str(&page_text);
            }
        }
    }
    let text = text.replace("\\r\\n", "\n").replace("\r\n", "\n").replace('\u{000c}', "\n");
    let text = Regex::new(r"\n\s*\d{1,3}\s*\n").unwrap().replace_all(&text, "\n").to_string();
    let text = Regex::new(r"[ \t]+").unwrap().replace_all(&text, " ").to_string();
    let text = Regex::new(r"\n{3,}").unwrap().replace_all(&text, "\n\n").trim().to_string();
    if text.chars().count() < 10 {
        return Err(PErr::new("wenku", "该百度文库文档未返回正文，可能需要登录或会员"));
    }
    let mut item = new_item("wenku");
    item["platformName"] = json!("百度文库");
    item["title"] = json!(title);
    item["author"] = json!("百度文库");
    item["referer"] = json!(reference);
    item["noWatermark"] = json!(true);
    item["docText"] = json!(text);
    item["rawHint"] = json!(format!("百度文库文档 · 共 {} 页 · 已提取正文 {} 字", pages, text.chars().count()));
    Ok(item)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wenku_doc_id_supports_view_and_query_forms() {
        assert_eq!(wenku_doc_id("https://wenku.baidu.com/view/abc123def456.html?fr=x"), "abc123def456");
        assert_eq!(wenku_doc_id("https://wenku.baidu.com/view/abc123def456"), "abc123def456");
        assert_eq!(wenku_doc_id("https://wenku.baidu.com/x?doc_id=deadbeef99&x=1"), "deadbeef99");
        assert_eq!(wenku_doc_id("https://example.com/no-id"), "");
    }
}
