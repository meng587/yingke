// 映刻 · Rust 原生解析引擎（对应 Electron 版 src/main/parsers.js 主要平台）
use std::collections::HashSet;

use regex::Regex;
use serde_json::{json, Value};

use crate::hls;
use crate::http::{self, UA_ANDROID, UA_IOS, UA_PC};
use crate::rules;
use crate::store::now_ms;
use std::path::Path;

mod douyin;
mod kuaishou;
mod xhs;
mod bili;
mod wenku;
use douyin::parse_douyin;
use kuaishou::parse_kuaishou;
use xhs::parse_xhs;
use bili::{BiliState, bili_collect_play_data, bili_item_from_state, parse_bili_episode, parse_bilibili};
use wenku::parse_wenku_api;

#[derive(Debug, Clone)]
pub struct PErr {
    pub msg: String,
    pub raw: String,
    pub platform: String,
}

impl PErr {
    fn new(platform: &str, msg: impl Into<String>) -> Self {
        let m = msg.into();
        PErr { raw: m.clone(), msg: m, platform: platform.to_string() }
    }
}

/* ---------------- 文本与 URL 工具 ---------------- */
pub fn unescape(text: &str) -> String {
    text.replace("\\u002F", "/")
        .replace("\\u0026", "&")
        .replace("\\u003D", "=")
        .replace("\\u003F", "?")
        .replace("\\/", "/")
        .replace("\\\"", "\"")
        .replace("&amp;", "&")
        .replace("&#x2F;", "/")
        .replace("&#x2f;", "/")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&#x27;", "'")
        .replace("&#x3D;", "=")
        .replace("&#x3F;", "?")
        .replace("&#x26;", "&")
        .replace("&#x2B;", "+")
        .replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
}

fn clean_title(t: &str) -> String {
    unescape(t).split_whitespace().collect::<Vec<_>>().join(" ")
}

fn clean_url(u: &str) -> String {
    let mut s = u.to_string();
    while let Some(c) = s.chars().last() {
        if ")]}.,;!?'\"".contains(c) { s.pop(); } else { break; }
    }
    s
}

fn host_of(url: &str) -> String {
    url::Url::parse(url).ok().and_then(|u| u.host_str().map(|h| h.to_lowercase())).unwrap_or_default()
}

fn is_platform_host(u: &str) -> bool {
    let h = host_of(u);
    if h.is_empty() { return false; }
    ["douyin", "iesdouyin", "xhslink", "xiaohongshu", "kuaishou", "chenzhongtech", "gifshow", "b23.tv",
        "bilibili", "youtube", "youtu.be", "weibo", "t.cn", "ixigua", "xigua", "acfun", "tiktok",
        "instagram", "instagr.am", "facebook", "fb.watch", "vimeo", "zhihu", "haokan.baidu", "wenku.baidu", "novelquickapp",
        "toutiao", "csdn", "pipix", "qq.com", "wetv", "v.qq.com"]
        .iter().any(|k| h.contains(k))
}

pub fn first_url(text: &str) -> String {
    let re = Regex::new(r#"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+"#).unwrap();
    let mut first = String::new();
    for m in re.find_iter(text) {
        let u = clean_url(m.as_str());
        if first.is_empty() { first = u.clone(); }
        if is_platform_host(&u) { return u; }
    }
    if !first.is_empty() { return first; }
    let bare = Regex::new(r#"(?:v\.douyin\.com|www\.douyin\.com|xhslink\.com|www\.xiaohongshu\.com|v\.kuaishou\.com|www\.kuaishou\.com|b23\.tv|www\.bilibili\.com|m\.weibo\.cn|weibo\.com|t\.cn|www\.ixigua\.com|m\.ixigua\.com|youtu\.be|www\.youtube\.com|m\.toutiao\.com|www\.toutiao\.com|haokan\.baidu\.com|wenku\.baidu\.com|wk\.baidu\.com|www\.acfun\.cn|www\.vimeo\.com|www\.tiktok\.com|www\.instagram\.com)[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*"#).unwrap();
    if let Some(m) = bare.find(text) {
        return clean_url(&format!("https://{}", m.as_str()));
    }
    String::new()
}

pub fn grab(text: &str, pat: &str) -> String {
    Regex::new(pat).ok()
        .and_then(|re| re.captures(text))
        .and_then(|c| c.get(1))
        .map(|m| m.as_str().to_string())
        .unwrap_or_default()
}

fn grab_all(text: &str, pat: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    if let Ok(re) = Regex::new(pat) {
        for c in re.captures_iter(text) {
            if let Some(m) = c.get(1) {
                let s = m.as_str().to_string();
                if !s.is_empty() && !out.contains(&s) { out.push(s); }
            }
        }
    }
    out
}

fn push_unique(list: &mut Vec<String>, value: &str) {
    let v = value.trim();
    if v.is_empty() { return; }
    if !list.iter().any(|x| x == v) { list.push(v.to_string()); }
}

fn truncate_chars(s: &str, n: usize) -> String {
    s.chars().take(n).collect()
}

/* ---------------- 平台识别 ---------------- */
pub fn detect_platform(url: &str) -> String {
    let bare = url.split('#').next().unwrap_or("").split('?').next().unwrap_or("").to_lowercase();
    let ext_re = Regex::new(r"\.(mp4|m3u8|m4v|mov|webm|flv)$").unwrap();
    if ext_re.is_match(&bare) { return "direct".into(); }
    let h = host_of(url);
    if h.contains("douyin") { "douyin".into() }
    else if h.contains("xhslink") || h.contains("xiaohongshu") { "xhs".into() }
    else if h.contains("kuaishou") || h.contains("chenzhongtech") || h.contains("gifshow") { "kuaishou".into() }
    else if h.contains("bilibili") || h.contains("b23.tv") { "bilibili".into() }
    else if h.contains("youtube.com") || h.contains("youtu.be") || h.contains("youtube-nocookie") { "youtube".into() }
    else if h.contains("weibo") || h.contains("t.cn") { "weibo".into() }
    else if h.contains("ixigua") || h.contains("xigua") { "xigua".into() }
    else if h.contains("wenku.baidu.com") || h.contains("wk.baidu.com") { "wenku".into() }
    else if h.contains("doc88.com") { "doc88".into() }
    else if h.contains("v.qq.com") { "tencent".into() }
    else if h.contains("edu.csdn.net") { "csdn".into() }
    else if h.contains("51cto.com") { "51cto".into() }
    else if h.contains("haokan.baidu.com") { "haokan".into() }
    else if h.contains("toutiao.com") { "toutiao".into() }
    else if h.contains("acfun.cn") { "acfun".into() }
    else if h.contains("vimeo.com") { "vimeo".into() }
    else if h.contains("pipix") { "pipix".into() }
    else if h.contains("tiktok.com") { "tiktok".into() }
    else if h.contains("instagram.com") || h.contains("instagr.am") { "instagram".into() }
    else if h.contains("facebook.com") || h.contains("fb.watch") || h.contains("fb.com") { "facebook".into() }
    else if h.contains("zhihu.com") { "zhihu".into() }
    else if h.contains("mp.weixin.qq.com") { "wechat".into() }
    else if h.contains("mgtv.com") { "mgtv".into() }
    else if h.contains("youku.com") { "youku".into() }
    else if h.contains("iqiyi.com") { "iqiyi".into() }
    else if h.contains("sohu.com") { "sohu".into() }
    else if h.contains("ifeng.com") { "ifeng".into() }
    else if h.contains("v.163.com") { "netease".into() }
    else if h.contains("thepaper.cn") { "thepaper".into() }
    else if h.contains("pearvideo.com") { "pear".into() }
    else if h.contains("x.com") || h.contains("twitter.com") || h.contains("t.co") || h.contains("fxtwitter.com") || h.contains("vxtwitter.com") || h.contains("fixupx.com") { "twitter".into() }
    else if h.contains("tumblr.com") || h == "tmblr.co" { "tumblr".into() }
    else if h.contains("novelquickapp") || h.contains("hongguo") { "hongguo".into() }
    else { "generic".into() }
}

pub fn platform_name(key: &str) -> &'static str {
    match key {
        "direct" => "直链",
        "douyin" | "kuaishou" => "短视频",
        "xhs" => "图文",
        "bilibili" => "中长视频",
        "youtube" => "长视频",
        "weibo" => "社交",
        "xigua" => "中视频",
        "pipix" => "短视频",
        "acfun" | "vimeo" => "中长视频",
        "tiktok" | "instagram" | "facebook" | "twitter" | "tumblr" => "社交",
        "zhihu" | "haokan" | "tencent" | "ifeng" | "netease" | "thepaper" | "pear" | "wechat" | "toutiao" => "视频",
        "mgtv" | "youku" | "iqiyi" | "sohu" => "中长视频",
        "wenku" | "doc88" => "文档",
        "csdn" | "51cto" => "课程",
        "hongguo" => "短剧",
        _ => "通用",
    }
}

fn platform_zh(key: &str) -> &'static str {
    match key {
        "direct" => "视频直链",
        "douyin" => "抖音",
        "xhs" => "小红书",
        "kuaishou" => "快手",
        "bilibili" => "B 站",
        "youtube" => "YouTube",
        "weibo" => "微博",
        "xigua" => "西瓜视频",
        "pipix" => "皮皮虾",
        "acfun" => "AcFun",
        "tiktok" => "TikTok",
        "instagram" => "Instagram",
        "facebook" => "Facebook",
        "vimeo" => "Vimeo",
        "zhihu" => "知乎",
        "haokan" => "好看视频",
        "tencent" => "腾讯视频",
        "csdn" => "CSDN",
        "51cto" => "51CTO",
        "twitter" => "推特",
        "tumblr" => "Tumblr",
        "wechat" => "微信公众号",
        "mgtv" => "芒果TV",
        "youku" => "优酷",
        "iqiyi" => "爱奇艺",
        "sohu" => "搜狐视频",
        "ifeng" => "凤凰视频",
        "netease" => "网易视频",
        "thepaper" => "澎湃视频",
        "pear" => "梨视频",
        "toutiao" => "今日头条",
        "wenku" => "百度文库",
        "doc88" => "道客巴巴",
        "hongguo" => "红果短剧",
        _ => "该链接",
    }
}

fn cookie_key(platform: &str) -> &'static str {
    match platform {
        "douyin" => "cookieDouyin",
        "xhs" => "cookieXhs",
        "kuaishou" => "cookieKuaishou",
        "bilibili" => "cookieBilibili",
        "csdn" => "cookieCsdn",
        "weibo" => "cookieWeibo",
        "xigua" => "cookieXigua",
        "youtube" => "cookieYoutube",
        "wenku" => "cookieBaidu",
        _ => "",
    }
}

pub fn cookie_for_platform(platform: &str, settings: &Value) -> String { cookie_for(platform, settings) }

fn cookie_for(platform: &str, settings: &Value) -> String {
    let k = cookie_key(platform);
    if k.is_empty() { String::new() } else { settings.get(k).and_then(|v| v.as_str()).unwrap_or("").to_string() }
}

/* ---------------- MediaItem 辅助 ---------------- */
fn new_item(platform: &str) -> Value {
    json!({
        "platform": platform,
        "platformName": platform_name(platform),
        "shareText": "",
        "sourceUrl": "",
        "title": "",
        "author": "",
        "cover": "",
        "durationSec": 0,
        "videoUrl": "",
        "audioUrl": "",
        "images": [],
        "variants": [],
        "noWatermark": true,
        "referer": "https://www.douyin.com/",
        "createdAt": now_ms(),
        "rawHint": "",
        "collectionTitle": "",
        "collection": []
    })
}

fn make_variant(label: &str, url: &str) -> Value {
    json!({ "label": label, "url": url })
}

fn push_variant(item: &mut Value, v: Value) {
    if let Some(arr) = item.get_mut("variants").and_then(|x| x.as_array_mut()) {
        arr.push(v);
    }
}

fn has_media(item: &Value) -> bool {
    let has_variants = item.get("variants").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false);
    let has_video = item.get("videoUrl").and_then(|v| v.as_str()).map(|s| !s.is_empty()).unwrap_or(false);
    let has_images = item.get("images").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false);
    let has_doc = item.get("docText").and_then(|v| v.as_str()).map(|s| !s.trim().is_empty()).unwrap_or(false);
    has_variants || has_video || has_images || has_doc
}

/* ---------------- HLS 清晰度 ---------------- */
/// 平台中文显示名（统计/诊断用）
pub fn platform_label(key: &str) -> String {
    if key == "generic" { return "通用网页".to_string(); }
    let s = platform_zh(key);
    if s == "该链接" { key.to_string() } else { s.to_string() }
}

pub async fn add_hls_variants(master_url: &str, referer: &str, cookie: &str, item: &mut Value) -> bool {
    let resp = http::get_text(master_url, UA_PC, referer, cookie, 20000).await;
    if !resp.ok || resp.body.is_empty() { return false; }
    let pl = hls::parse_m3u8(&resp.body, master_url);
    if pl.variants.is_empty() { return false; }
    let mut heights: Vec<u32> = Vec::new();
    for v in &pl.variants {
        if v.short_side > 0 && !heights.contains(&v.short_side) { heights.push(v.short_side); }
    }
    if heights.len() < 2 { return false; }
    heights.sort_by(|a, b| b.cmp(a));
    let max_n = heights.len().min(6);
    for i in 0..max_n {
        let h = heights[i];
        let u = hls::variant_url_with_height(master_url, h);
        let label = hls::label_for_height(h);
        let mut v = make_variant(&label, &u);
        v["height"] = json!(h);
        push_variant(item, v);
    }
    if let Some(o) = item.as_object_mut() { o.insert("videoUrl".into(), json!(master_url)); }
    true
}

/* ---------------- 直链 ---------------- */
async fn parse_direct(url: &str) -> Result<Value, PErr> {
    let mut item = new_item("direct");
    let base = url.split('#').next().unwrap_or(url).split('?').next().unwrap_or(url);
    let title = base.rsplit('/').next().unwrap_or(base).to_string();
    item["title"] = json!(if title.is_empty() { "视频直链" } else { title.as_str() });
    item["videoUrl"] = json!(url);
    item["referer"] = json!(url);
    item["noWatermark"] = json!(true);
    if url.to_lowercase().contains(".m3u8") {
        let added = add_hls_variants(url, url, "", &mut item).await;
        if !added { push_variant(&mut item, make_variant("HLS 流", url)); }
    } else {
        push_variant(&mut item, make_variant("视频直链", url));
    }
    Ok(item)
}

/* ---------------- 通用网页解析 ---------------- */
fn quality_label(u: &str) -> &'static str {
    // 只按“独立词元”识别清晰度，避免随机路径（如 oQA7Blgys2kHu）里的 2k/720 误判
    let s = u.to_lowercase();
    let re = regex::Regex::new(r"(?i)(?:^|[^a-z0-9])(2160p?|4k|1440p?|2k|1080p?|720p?|540p?|480p?|360p?)(?:[^a-z0-9]|$)").unwrap();
    if let Some(c) = re.captures(&s) {
        let t = c.get(1).map(|m| m.as_str()).unwrap_or("");
        if t.starts_with("2160") || t == "4k" { return "4K"; }
        if t.starts_with("1440") || t == "2k" { return "2K"; }
        if t.starts_with("1080") { return "1080P"; }
        if t.starts_with("720") { return "720P"; }
        if t.starts_with("540") { return "540P"; }
        if t.starts_with("480") { return "480P"; }
        if t.starts_with("360") { return "360P"; }
    }
    "视频直链"
}

fn quality_score(u: &str) -> i32 {
    match quality_label(u) {
        "4K" => 60, "2K" => 50, "1080P" => 40, "720P" => 30, "540P" => 20, "480P" => 15, "360P" => 10, _ => 0,
    }
}

fn page_looks_playable(body: &str) -> bool {
    ["\\.mp4", "\\.m3u8", "playAddr", "playable_url", "video_url", "contentUrl", "playUrl", "og:video"]
        .iter().any(|k| body.contains(k))
}

fn add_page_image(out: &mut Vec<String>, raw: &str) {
    if out.len() >= 12 { return; }
    let mut u = raw.trim().to_string();
    if u.len() < 8 { return; }
    if u.starts_with("//") { u = format!("https:{}", u); }
    if !u.starts_with("http") { return; }
    let low = u.to_lowercase();
    if low.contains(".ico") || low.contains("avatar") || low.contains("/logo") || low.contains("favicon") { return; }
    if !out.contains(&u) { out.push(u); }
}

fn collect_page_images(body: &str) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let metas = [
        r#"<meta[^>]+property=["']og:image(?::secure_url|:url)?["'][^>]+content=["']([^"']+)["']"#,
        r#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image(?::secure_url|:url)?["']"#,
        r#"<meta[^>]+name=["']twitter:image(?::src)?["'][^>]+content=["']([^"']+)["']"#,
        r#"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#,
    ];
    for p in metas { add_page_image(&mut out, &grab(body, p)); }
    add_page_image(&mut out, &grab(body, r#""image"\s*:\s*"([^"]+)""#));
    for key in ["images", "imageList", "largeImageList", "pics"] {
        if out.len() >= 12 { break; }
        let arr = json_array_body(body, key);
        if arr.is_empty() { continue; }
        let urls = grab_all(&arr, r#""url"\s*:\s*"([^"]+)""#);
        if !urls.is_empty() {
            for u in urls { if out.len() >= 12 { break; } add_page_image(&mut out, &u); }
        } else {
            for u in grab_all(&arr, r#""([^"]+)""#) {
                if out.len() >= 12 { break; }
                add_page_image(&mut out, &u);
            }
        }
    }
    out
}

/// 从 text 的 start（必须是 '{' 或 '['）开始，截出配平的 JSON 片段（忽略字符串里的括号）
fn balanced_json(text: &str, start: usize) -> String {
    let bytes = text.as_bytes();
    if start >= bytes.len() { return String::new(); }
    let open = bytes[start] as char;
    let close = if open == '{' { '}' } else { ']' };
    let mut depth = 0i32;
    let mut in_str = false;
    let mut esc = false;
    let mut i = start;
    while i < bytes.len() {
        let ch = bytes[i] as char;
        if in_str {
            if esc { esc = false; }
            else if ch == '\\' { esc = true; }
            else if ch == '"' { in_str = false; }
        } else if ch == '"' { in_str = true; }
        else if ch == open { depth += 1; }
        else if ch == close {
            depth -= 1;
            if depth == 0 { return text[start..=i].to_string(); }
        }
        i += 1;
    }
    String::new()
}

fn json_array_body(body: &str, key: &str) -> String {
    let pat = format!("\"{}\"", key);
    let mut from = 0usize;
    while let Some(pos) = body[from..].find(&pat) {
        let idx = from + pos + pat.len();
        let rest = &body[idx..];
        if let Some(off) = rest.find('[') {
            if off < 8 {
                let s = balanced_json(body, idx + off);
                if !s.is_empty() { return s; }
            }
        }
        from = idx;
    }
    String::new()
}

async fn parse_by_page(url: &str, platform: &str, cookie: &str, data_dir: &Path) -> Result<Value, PErr> {
    let mut resp = http::get_text(url, UA_PC, url, cookie, 20000).await;
    let pc_ok = resp.ok && page_looks_playable(&resp.body);
    if !resp.ok || resp.body.len() < 200 || !pc_ok {
        let mr = http::get_text(url, UA_IOS, url, cookie, 20000).await;
        if mr.ok && (mr.body.len() > resp.body.len() || (!pc_ok && page_looks_playable(&mr.body))) {
            resp = mr;
        }
    }
    if !resp.ok {
        return Err(PErr::new(platform, format!("页面读取失败 HTTP {}", resp.code)));
    }
    let body = unescape(&resp.body);
    parse_by_body(url, platform, &body, data_dir, cookie).await
}

/// 用已渲染的页面 HTML（隐藏浏览器兜底）解析
pub async fn parse_by_body(url: &str, platform: &str, body: &str, data_dir: &Path, cookie: &str) -> Result<Value, PErr> {
    let mut item = new_item(platform);
    item["referer"] = json!(url);

    // 规则包：按域名匹配平台规则（标题/作者/封面/视频/图集 + 排除正则）
    let (rule_pack, _) = rules::load_pack(data_dir);
    let rule_hit = rules::rule_for_host(&rule_pack, &host_of(url));
    let mut rule_video = String::new();
    let mut rule_title = String::new();
    let mut rule_cover = String::new();
    let mut rule_author = String::new();
    let mut rule_images: Vec<String> = Vec::new();
    if let Some((_, rule)) = &rule_hit {
        let zh = rule.get("zh").and_then(|v| v.as_str()).filter(|s| !s.is_empty())
            .or_else(|| rule.get("name").and_then(|v| v.as_str()).filter(|s| !s.is_empty()));
        if let Some(name) = zh { item["platformName"] = json!(name); }
        for v in rules::rule_captures(&body, rule, "title") {
            if rule_title.is_empty() && !rules::is_excluded(&v, rule, "excludeVideo") { rule_title = clean_title(&v); }
        }
        if rule_title.is_empty() { rule_title = rules::rule_captures(&body, rule, "title").into_iter().next().map(|v| clean_title(&v)).unwrap_or_default(); }
        for v in rules::rule_captures(&body, rule, "cover") {
            let u = if v.starts_with("//") { format!("https:{}", v) } else { v };
            if u.starts_with("http") && !rules::is_excluded(&u, rule, "excludeImage") { rule_cover = u; break; }
        }
        for v in rules::rule_captures(&body, rule, "author") {
            let a = clean_title(&v);
            if !a.is_empty() { rule_author = a; break; }
        }
        for v in rules::rule_captures(&body, rule, "video") {
            let u = if v.starts_with("//") { format!("https:{}", v) } else { v };
            if u.starts_with("http") && !rules::is_excluded(&u, rule, "excludeVideo") { rule_video = u; break; }
        }
        for v in rules::rule_captures(&body, rule, "images") {
            let u = if v.starts_with("//") { format!("https:{}", v) } else { v };
            if u.starts_with("http") && !rules::is_excluded(&u, rule, "excludeImage") && !rule_images.contains(&u) {
                rule_images.push(u);
            }
        }
    }

    let mut title = grab(&body, r"<title>([^<]{1,160})</title>");
    if title.is_empty() { title = grab(&body, r#""title"\s*:\s*"([^"]{1,160})""#); }
    if title.is_empty() { title = grab(&body, r#"<meta[^>]+property=["']og:title["'][^>]+content=["']([^"']{1,160})["']"#); }
    if title.is_empty() { title = grab(&body, r#"<meta[^>]+name=["']twitter:title["'][^>]+content=["']([^"']{1,160})["']"#); }
    if !rule_title.is_empty() { title = rule_title.clone(); }
    item["title"] = json!(clean_title(&title));

    let mut author = grab(&body, r#""nickname"\s*:\s*"([^"]{1,60})""#);
    if author.is_empty() { author = grab(&body, r#""author"\s*:\s*"([^"]{1,60})""#); }
    if author.is_empty() { author = grab(&body, r#""author_name"\s*:\s*"([^"]{1,60})""#); }
    if author.is_empty() { author = grab(&body, r#"<meta[^>]+name=["']author["'][^>]+content=["']([^"']{1,60})["']"#); }
    if !rule_author.is_empty() { author = rule_author.clone(); }
    item["author"] = json!(clean_title(&author));

    let mut cover = grab(&body, r#""cover"\s*:\s*"([^"]+)""#);
    if cover.is_empty() { cover = grab(&body, r#""thumbnailUrl"\s*:\s*"([^"]+)""#); }
    if cover.is_empty() { cover = grab(&body, r#""poster"\s*:\s*"([^"]+)""#); }
    if cover.is_empty() { cover = grab(&body, r#"<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']"#); }
    if cover.is_empty() { cover = grab(&body, r#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']"#); }
    if cover.starts_with("//") { cover = format!("https:{}", cover); }
    if !rule_cover.is_empty() { cover = rule_cover.clone(); }
    item["cover"] = json!(cover);

    // mp4 候选
    let mut mp4_cands: Vec<(String, i32)> = Vec::new();
    for raw in grab_all(&body, r#"((?:https?:)?//[^"\\\s]+?\.mp4[^"\\\s]*)"#) {
        let mut c = raw.clone();
        if c.starts_with("//") { c = format!("https:{}", c); }
        let c = c.replace("playwm", "play");
        if mp4_cands.iter().any(|(u, _)| u == &c) { continue; }
        let sc = quality_score(&c);
        mp4_cands.push((c, sc));
    }
    mp4_cands.sort_by(|a, b| b.1.cmp(&a.1));

    let mut ogv = grab(&body, r#"<meta[^>]+property=["']og:video(?::url|:secure_url)?["'][^>]+content=["']([^"']+)["']"#);
    if ogv.is_empty() { ogv = grab(&body, r#"<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:video(?::url|:secure_url)?["']"#); }
    if ogv.is_empty() { ogv = grab(&body, r#"<meta[^>]+name=["']twitter:player:stream["'][^>]+content=["']([^"']+)["']"#); }
    if ogv.starts_with("//") { ogv = format!("https:{}", ogv); }
    let ogv_ok = ogv.starts_with("http") && (ogv.contains(".mp4") || ogv.contains(".m3u8") || ogv.contains("video"));
    let mut best = if ogv_ok { ogv } else { String::new() };
    if !rule_video.is_empty() { best = rule_video.clone(); }
    if best.is_empty() && !mp4_cands.is_empty() { best = mp4_cands[0].0.clone(); }
    if best.is_empty() {
        let mut cu = grab(&body, r#""contentUrl"\s*:\s*"([^"]+)""#);
        if cu.is_empty() { cu = grab(&body, r#""video_url"\s*:\s*"([^"]+)""#); }
        if cu.starts_with("//") { cu = format!("https:{}", cu); }
        if cu.starts_with("http") { best = cu; }
    }
    if best.is_empty() {
        for key in ["playAddr", "downloadAddr", "playable_url_quality_hd", "playable_url", "playUrl", "play_url",
            "videoUrl", "playbackUrl", "hlsUrl", "hls_url", "masterUrl", "master_url", "mp4Url", "mp4_url",
            "hd_src", "sd_src", "videoUrlHd", "videoUrlSd", "video_addr"] {
            let p = format!(r#""{}"\s*:\s*"([^"]+)""#, key);
            let mut pv = grab(&body, &p);
            if pv.starts_with("//") { pv = format!("https:{}", pv); }
            if pv.starts_with("http") { best = pv; break; }
        }
    }
    if best.is_empty() {
        let mut tv = grab(&body, r#"<video[^>]+src=["'](https?://[^"']+)["']"#);
        if tv.is_empty() { tv = grab(&body, r#"<source[^>]+src=["'](https?://[^"']+)["']"#); }
        if tv.starts_with("http") && !tv.contains("blob:") { best = tv; }
    }
    if best.contains(".m3u8") {
        // 交给下方 m3u8 分支统一处理
        best = String::new();
    }
    if !best.is_empty() {
        let clean = best.replace("playwm", "play");
        item["videoUrl"] = json!(clean);
        item["noWatermark"] = json!(!clean.contains("watermark") && !clean.contains("playwm"));
        let mut seen_labels: Vec<String> = Vec::new();
        let mut seen_urls: Vec<String> = Vec::new();
        let bl = quality_label(&clean).to_string();
        seen_labels.push(bl.clone());
        seen_urls.push(clean.clone());
        push_variant(&mut item, make_variant(&bl, &clean));
        for (vu, sc) in &mp4_cands {
            let n = item["variants"].as_array().map(|a| a.len()).unwrap_or(0);
            if n >= 6 { break; }
            if seen_urls.contains(vu) { continue; }
            let rawq = quality_label(vu).to_string();
            if *sc > 0 && seen_labels.contains(&rawq) { continue; }
            seen_labels.push(rawq.clone());
            seen_urls.push(vu.clone());
            push_variant(&mut item, make_variant(&rawq, vu));
        }
    } else {
        // HLS
        let mut m3us: Vec<(String, i32)> = Vec::new();
        for raw in grab_all(&body, r#"((?:https?:)?//[^"\\\s]+?\.m3u8[^"\\\s]*)"#) {
            let mut mu = raw;
            if mu.starts_with("//") { mu = format!("https:{}", mu); }
            if mu.len() < 12 || !mu.contains("m3u8") || m3us.iter().any(|(u, _)| u == &mu) { continue; }
            let low = mu.to_lowercase();
            let is_master = low.contains("master") || low.contains("index");
            let mut rank = quality_score(&mu) * 10 + if is_master { 100 } else { 0 };
            rank += if low.contains("hevc") { -2 } else { 1 };
            m3us.push((mu, rank));
        }
        m3us.sort_by(|a, b| b.1.cmp(&a.1));
        if !m3us.is_empty() {
            let best_m3u = m3us[0].0.clone();
            item["videoUrl"] = json!(best_m3u);
            item["noWatermark"] = json!(true);
            let added = add_hls_variants(&best_m3u, url, cookie, &mut item).await;
            let mut cand_vars: Vec<Value> = Vec::new();
            let mut labels_seen: Vec<String> = Vec::new();
            for (cu, _) in &m3us {
                if cand_vars.len() >= 6 { break; }
                let cq = quality_score(cu);
                if cq <= 0 { continue; }
                let cl = quality_label(cu).to_string();
                if labels_seen.contains(&cl) { continue; }
                labels_seen.push(cl.clone());
                cand_vars.push(make_variant(&cl, cu));
            }
            if !cand_vars.is_empty() && (!added || cand_vars.len() > item["variants"].as_array().map(|a| a.len()).unwrap_or(0)) {
                item["variants"] = json!(cand_vars);
                item["videoUrl"] = json!(cand_vars[0]["url"]);
            } else if !added && cand_vars.is_empty() {
                let hq = quality_score(&best_m3u);
                let hlabel = if hq > 0 { format!("HLS · {}", quality_label(&best_m3u)) } else { "HLS 流".to_string() };
                push_variant(&mut item, make_variant(&hlabel, &best_m3u));
            }
        }
    }

    // 无视频时收集图集
    let has_video = item["videoUrl"].as_str().map(|s| !s.is_empty()).unwrap_or(false);
    if !has_video {
        let mut imgs = collect_page_images(&body);
        if !rule_images.is_empty() {
            let filtered: Vec<String> = rule_images.iter().filter(|u| !rules::is_excluded(u, rule_hit.as_ref().map(|(_, r)| r).unwrap_or(&Value::Null), "excludeImage")).cloned().collect();
            if !filtered.is_empty() { imgs = filtered; }
        }
        if !imgs.is_empty() {
            if item["cover"].as_str().unwrap_or("").is_empty() { item["cover"] = json!(imgs[0]); }
            item["images"] = json!(imgs);
        }
    }

    let og_dur = grab(&body, r#"<meta[^>]+property=["']og:video:duration["'][^>]+content=["'](\d{1,6})["']"#);
    if let Ok(d) = og_dur.parse::<f64>() {
        if d > 0.0 { item["durationSec"] = json!(d); }
    } else if item["durationSec"].as_f64().unwrap_or(0.0) <= 0.0 {
        if let Ok(d) = grab(&body, r#""duration"\s*:\s*(\d{1,6})"#).parse::<f64>() {
            if d > 0.0 { item["durationSec"] = json!(d); }
        }
    }
    if platform == "generic" && item["platformName"].as_str() == Some("通用") {
        let h = host_of(url);
        let h = h.trim_start_matches("www.");
        if !h.is_empty() { item["platformName"] = json!(h); }
    }
    Ok(item)
}

/* ---------------- 错误归类 ---------------- */
pub fn classify_error(msg: &str) -> &'static str {
    let m = msg.to_lowercase();
    if ["时间", "timeout", "超时", "network", "网络", "econn", "abort", "dns"].iter().any(|k| m.contains(k)) { "网络异常" }
    else if ["login", "cookie", "登录", "sessdata", "session", "会员"].iter().any(|k| m.contains(k)) { "需要登录" }
    else if ["验证", "风控", "captcha", "verify", "412", "429", "403", "封禁"].iter().any(|k| m.contains(k)) { "风控验证" }
    else if ["不存在", "已删除", "下架", "not found", "404"].iter().any(|k| m.contains(k)) { "内容不可见" }
    else if ["暂不支持", "没有识别"].iter().any(|k| m.contains(k)) { "不支持" }
    else if ["解析失败", "格式", "改版", "parse"].iter().any(|k| m.contains(k)) { "接口变更" }
    else { "未知原因" }
}

fn err_hint(platform: &str, raw: &str) -> String {
    let m = raw.to_lowercase();
    let zh = platform_zh(platform);
    if platform == "wenku" {
        if m.contains("verify") || m.contains("验证") {
            return "百度文库需要完成安全验证：请点击「弹出页面验证/登录」，在弹出的页面完成安全验证或登录后关闭窗口，再点击重试解析。".into();
        }
        if m.contains("empty") || m.contains("没有") || m.contains("为空") || m.contains("未返回正文") {
            return "未能从该百度文库页面读取到正文或页面图片：可能需要登录/会员才能查看完整内容，或该文档为付费文档。".into();
        }
        return raw.to_string();
    }
    if platform == "kuaishou" && (m.contains("主页") || m.contains("具体视频")) {
        return raw.to_string();
    }
    if ["timeout", "timed out", "超时", "econnreset", "网络", "socket", "连接失败", "failed to connect"].iter().any(|k| m.contains(k)) {
        return "网络连接超时，请检查网络后重试".into();
    }
    if platform == "bilibili" && (m.contains("登录") || m.contains("会员") || m.contains("大会员") || m.contains("付费")) {
        return raw.to_string();
    }
    format!("{}解析失败：{}", zh, if raw.trim().is_empty() { "平台可能已改版或该链接暂不支持" } else { raw })
}

/* ---------------- 主入口 ---------------- */
pub async fn parse_url(input: &str, settings: &Value, data_dir: &Path) -> Result<Value, PErr> {
    let url = first_url(input);
    if url.is_empty() {
        return Err(PErr::new("generic", "没有识别到链接，请粘贴完整分享内容"));
    }
    let platform = detect_platform(&url);
    let cookie = cookie_for(&platform, settings);
    let prefer_no_wm = settings.get("preferNoWatermark").and_then(|v| v.as_bool()).unwrap_or(true);

    let mut item = if platform == "direct" {
        parse_direct(&url).await?
    } else {
        let native: Result<Option<Value>, PErr> = match platform.as_str() {
            "douyin" => parse_douyin(&url, &cookie, prefer_no_wm).await.map(Some),
            "xhs" => parse_xhs(&url, &cookie).await.map(Some),
            "kuaishou" => parse_kuaishou(&url, &cookie).await.map(Some),
            "bilibili" => parse_bilibili(&url, &cookie).await.map(Some),
            "wenku" => parse_wenku_api(&url).await.map(Some),
            _ => Ok(None),
        };
        let mut got: Option<Value> = None;
        let mut last_err: Option<PErr> = None;
        match native {
            Ok(Some(it)) if has_media(&it) => got = Some(it),
            Ok(Some(it)) => { got = Some(it); }
            Ok(None) => {}
            Err(e) => { last_err = Some(e); }
        }
        if got.as_ref().map(|it| has_media(it)).unwrap_or(false) {
            got.unwrap()
        } else {
            // 通用网页兜底
            let fallback = parse_by_page(&url, &platform, &cookie, data_dir).await;
            match fallback {
                Ok(it) if has_media(&it) => it,
                Ok(it) => {
                    if got.is_some() { got.unwrap() } else { it }
                }
                Err(fb_err) => {
                    if let Some(g) = got { g } else {
                        let e = last_err.unwrap_or(fb_err);
                        let msg = err_hint(&platform, &e.raw);
                        return Err(PErr { msg, raw: e.raw, platform });
                    }
                }
            }
        }
    };

    if platform == "douyin" || platform == "kuaishou" {
        if item["platformName"].as_str().map(|s| !s.is_empty()).unwrap_or(false) {
            // keep
        } else { item["platformName"] = json!("短视频"); }
    }
    if item["platformName"].as_str() == Some("通用") && platform == "generic" {
        let h = host_of(&url);
        let h = h.trim_start_matches("www.");
        item["platformName"] = json!(if h.is_empty() { "网页".to_string() } else { h.to_string() });
    }
    item["shareText"] = json!(input);
    item["sourceUrl"] = json!(url);
    item["createdAt"] = json!(now_ms());
    Ok(item)
}

/// 解析下载队列点击分集时调用（B 站合集/番剧）
pub async fn parse_collection_part(part: &Value, platform: &str, settings: &Value) -> Result<Value, PErr> {
    let cookie = cookie_for(platform, settings);
    let item = if platform == "bilibili" {
        // 番剧分集：epId + cid 直接请求 PGC 播放接口
        if let Some(ep) = part.get("epId").and_then(|v| v.as_str()) {
            let cid = part.get("cid").and_then(|v| v.as_str()).unwrap_or("");
            let play_url = format!("https://api.bilibili.com/pgc/player/web/playurl?ep_id={}&cid={}&qn=127&fnval=4048&fnver=0&fourk=1&try_look=1", ep, cid);
            let pr = http::get_text(&play_url, UA_PC, "https://www.bilibili.com/", &cookie, 20000).await;
            if !pr.ok { return Err(PErr::new("bilibili", "该分集解析失败（可能需要登录 Cookie 或为付费内容）")); }
            let pj: Value = serde_json::from_str(&pr.body).map_err(|_| PErr::new("bilibili", "分集播放信息格式异常"))?;
            if pj.get("code").and_then(|v| v.as_i64()).unwrap_or(-1) != 0 {
                return Err(PErr::new("bilibili", pj.get("message").and_then(|v| v.as_str()).unwrap_or("该分集解析失败")));
            }
            let pd = pj.get("result").cloned().unwrap_or_else(|| json!({}));
            let mut state = BiliState::default();
            bili_collect_play_data(&pd, &mut state);
            bili_item_from_state(state, &json!({
                "bvid": part.get("bvid").and_then(|v| v.as_str()).unwrap_or(""),
                "t": part.get("title").and_then(|v| v.as_str()).unwrap_or("分集"),
                "dur": part.get("durationSec").and_then(|v| v.as_f64()).unwrap_or(0.0),
                "cover": part.get("cover").and_then(|v| v.as_str()).unwrap_or("")
            })).ok_or_else(|| PErr::new("bilibili", "该分集没有可用视频地址"))?
        } else {
            parse_bili_episode(part, &cookie).await.ok_or_else(|| PErr::new("bilibili", "该分集解析失败（可能需要登录 Cookie 或为付费内容）"))?
        }
    } else {
        return Err(PErr::new(platform, "该分集解析暂未支持"));
    };
    let mut it = item;
    it["platform"] = json!(platform);
    Ok(it)
}

pub fn can_login(platform: &str) -> bool {
    matches!(platform, "douyin" | "xhs" | "kuaishou" | "weibo" | "xigua" | "bilibili" | "youtube" | "wenku")
}

pub fn has_cookie(platform: &str, settings: &Value) -> bool {
    !cookie_for(platform, settings).trim().is_empty()
}

/* ---------------- 探测 URL 元数据（前端清晰度列表用） ---------------- */
pub async fn probe_url_meta(url: &str, referer: &str, ua: &str, cookie: &str) -> Value {
    if url.is_empty() { return json!({"size": 0, "width": 0, "height": 0}); }
    let ua = if ua.is_empty() { UA_PC } else { ua };
    let (size, dims) = tokio::join!(
        http::probe_size(url, ua, referer, cookie),
        http::probe_dims(url, ua, referer, cookie)
    );
    json!({ "size": size, "width": dims.0, "height": dims.1 })
}

/* ---------------- 隐藏浏览器渲染结果兜底 ---------------- */
fn looks_media_url(u: &str) -> bool {
    let low = u.to_lowercase();
    if !(low.starts_with("http://") || low.starts_with("https://") || low.starts_with("//")) { return false; }
    let base = low.split('?').next().unwrap_or(&low);
    [".mp4", ".m3u8", ".flv", ".mov", ".webm", ".mkv"].iter().any(|ext| base.ends_with(ext))
        || low.contains("mime_type=video") || low.contains("video_mp4") || low.contains("play_addr") || low.contains(".m3u8?")
}

/// 将隐藏 webview 抓到的渲染后 HTML 交给通用页面解析；若页面仍无媒体，再从渲染结果/网络抓包中提取媒体直链
pub async fn parse_rendered(
    url: &str,
    platform: &str,
    body: &str,
    data_dir: &Path,
    extra_urls: &[String],
    cookie: &str,
) -> Result<Value, PErr> {
    let mut item = parse_by_body(url, platform, body, data_dir, cookie).await?;
    if has_media(&item) { return Ok(item); }
    let mut seen: Vec<String> = Vec::new();
    for raw in extra_urls {
        let mut u = raw.trim().to_string();
        if u.starts_with("//") { u = format!("https:{}", u); }
        if !looks_media_url(&u) { continue; }
        if u.contains(".ts?") || u.to_lowercase().contains(".ts") && !u.to_lowercase().contains(".m3u8") { continue; }
        if seen.contains(&u) { continue; }
        seen.push(u);
        if seen.len() >= 12 { break; }
    }
    if seen.is_empty() { return Ok(item); }
    // HLS 主清单优先
    let mut m3u = String::new();
    for u in &seen {
        if u.to_lowercase().contains(".m3u8") { m3u = u.clone(); break; }
    }
    item["videoUrl"] = json!(seen[0]);
    item["referer"] = json!(url);
    if !m3u.is_empty() {
        let got_hls = add_hls_variants(&m3u, url, cookie, &mut item).await;
        if !got_hls { push_variant(&mut item, make_variant("HLS 流", &m3u)); }
        item["videoUrl"] = json!(m3u);
    }
    let mut added = 0usize;
    for u in &seen {
        if u == &m3u { continue; }
        let label = if quality_score(u) > 0 { format!("网页直链 · {}", quality_label(u)) } else { format!("网页直链 {}", added + 1) };
        push_variant(&mut item, make_variant(&label, u));
        added += 1;
        if added >= 5 { break; }
    }
    if item["videoUrl"].as_str().map(|s| s.is_empty()).unwrap_or(true) {
        if let Some(first) = item["variants"].as_array().and_then(|a| a.first()).and_then(|v| v["url"].as_str()) {
            item["videoUrl"] = json!(first);
        }
    }
    if item["title"].as_str().map(|s| s.trim().is_empty()).unwrap_or(true) {
        // 从 URL 回退标题，稍后由前端/下载命名兜底
        let seg = url.split('?').next().unwrap_or(url).trim_end_matches('/').rsplit('/').next().unwrap_or("");
        if !seg.is_empty() && seg.len() < 80 { item["title"] = json!(seg); }
    }
    Ok(item)
}

pub fn has_media_pub(item: &Value) -> bool { has_media(item) }

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unescape_common_escapes() {
        let s = r#"https:\/\/a.com\u002Fx?q=1&amp;b=2&quot;"#;
        assert_eq!(unescape(s), "https://a.com/x?q=1&b=2\"");
        assert_eq!(unescape("a&#x2f;b&#x3F;c&#x26;d"), "a/b?c&d");
    }

    #[test]
    fn first_url_prefers_platform_link_and_strips_trailing_punct() {
        let text = "复制打开抖音看看 https://www.baidu.com/x，再点 https://v.douyin.com/AbCd12/。";
        assert_eq!(first_url(text), "https://v.douyin.com/AbCd12/");
        assert_eq!(first_url("https://example.com/a.mp4)."), "https://example.com/a.mp4");
        assert_eq!(first_url("复制本条消息后打开 v.douyin.com/xyz123/ 看看"), "https://v.douyin.com/xyz123/");
        assert_eq!(first_url("没有链接"), "");
    }

    #[test]
    fn detect_platform_covers_main_routes() {
        assert_eq!(detect_platform("https://v.douyin.com/abc/"), "douyin");
        assert_eq!(detect_platform("https://www.xiaohongshu.com/explore/1"), "xhs");
        assert_eq!(detect_platform("https://b23.tv/abc"), "bilibili");
        assert_eq!(detect_platform("https://www.bilibili.com/video/BV1?p=2"), "bilibili");
        assert_eq!(detect_platform("https://youtu.be/abc"), "youtube");
        assert_eq!(detect_platform("https://x.com/u/status/1"), "twitter");
        assert_eq!(detect_platform("https://novelquickapp.com/s/OxIbBIXkpe8/"), "hongguo");
        assert_eq!(detect_platform("https://cdn.example.com/a/video.MP4?sign=1"), "direct");
        assert_eq!(detect_platform("https://cdn.example.com/live.m3u8?token=1"), "direct");
        assert_eq!(detect_platform("https://unknown.example.com/x"), "generic");
    }

    #[test]
    fn error_classification_matches_user_facing_groups() {
        assert_eq!(classify_error("请求超时 timeout"), "网络异常");
        assert_eq!(classify_error("需要登录 Cookie"), "需要登录");
        assert_eq!(classify_error("HTTP 412 风控"), "风控验证");
        assert_eq!(classify_error("视频已删除 404"), "内容不可见");
        assert_eq!(classify_error("暂不支持该链接"), "不支持");
        assert_eq!(classify_error("解析失败，页面改版"), "接口变更");
        assert_eq!(classify_error("something odd"), "未知原因");
    }

    #[test]
    fn cookie_helpers_map_platform_fields() {
        let settings = json!({"cookieBilibili": "SESSDATA=1", "cookieDouyin": "sid=2"});
        assert_eq!(cookie_for_platform("bilibili", &settings), "SESSDATA=1");
        assert_eq!(cookie_for_platform("douyin", &settings), "sid=2");
        assert_eq!(cookie_for_platform("generic", &settings), "");
        assert!(has_cookie("bilibili", &settings));
        assert!(!has_cookie("youtube", &settings));
        assert!(can_login("bilibili"));
        assert!(!can_login("generic"));
    }

    #[test]
    fn balanced_json_ignores_brackets_inside_strings() {
        let text = r#"prefix {"a":"x}y\"{","b":{"c":[1,2]}} tail"#;
        let start = text.find('{').unwrap();
        let got = balanced_json(text, start);
        assert_eq!(got, r#"{"a":"x}y\"{","b":{"c":[1,2]}}"#);
        assert!(serde_json::from_str::<Value>(&got).is_ok());
        assert_eq!(balanced_json("not json", 0), "");
        assert_eq!(balanced_json("{\"a\":1", 0), "");
        assert_eq!(balanced_json(&text, text.len()), "");
    }

    #[test]
    fn json_array_body_extracts_nested_array() {
        let body = r#"<script>var x = {"items":[{"id":1,"list":[2,3]}],"other":1};</script>"#;
        let got = json_array_body(body, "items");
        assert_eq!(got, r#"[{"id":1,"list":[2,3]}]"#);
        assert_eq!(json_array_body(body, "missing"), "");
    }

    #[test]
    fn looks_media_url_detects_common_media_links() {
        assert!(looks_media_url("https://a.com/video.mp4?sign=1"));
        assert!(looks_media_url("//a.com/live.m3u8?token=x"));
        assert!(looks_media_url("https://a.com/play?mime_type=video_mp4"));
        assert!(!looks_media_url("https://a.com/page.html"));
        assert!(!looks_media_url("ftp://a.com/v.mp4"));
    }
}

