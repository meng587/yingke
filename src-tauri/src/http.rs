// 映刻 · Rust HTTP 客户端（对应 Electron 版 src/main/http.js）
use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::OnceLock;
use std::time::Duration;

use futures_util::StreamExt;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue, ACCEPT};
use reqwest::{Client, Method, Response};
use serde_json::Value;
use tokio::io::AsyncWriteExt;

pub const UA_IOS: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1";
pub const UA_ANDROID: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36";
pub const UA_PC: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";

fn base_client() -> Client {
    Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .redirect(reqwest::redirect::Policy::limited(10))
        .build()
        .unwrap_or_else(|_| Client::new())
}

fn client() -> &'static Client {
    static C: OnceLock<Client> = OnceLock::new();
    C.get_or_init(base_client)
}

fn no_redirect_client() -> &'static Client {
    static C: OnceLock<Client> = OnceLock::new();
    C.get_or_init(|| {
        Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap_or_else(|_| Client::new())
    })
}

fn headers_for(ua: &str, referer: &str, cookie: &str, extra: &[(&str, &str)]) -> HeaderMap {
    let mut h = HeaderMap::new();
    let set = |h: &mut HeaderMap, k: &str, v: &str| {
        if let (Ok(n), Ok(val)) = (HeaderName::from_bytes(k.as_bytes()), HeaderValue::from_str(v)) {
            h.insert(n, val);
        }
    };
    set(&mut h, "user-agent", if ua.is_empty() { UA_PC } else { ua });
    set(&mut h, "accept", "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8");
    set(&mut h, "accept-language", "zh-CN,zh;q=0.9,en;q=0.8");
    if !referer.is_empty() { set(&mut h, "referer", referer); }
    if !cookie.is_empty() { set(&mut h, "cookie", cookie); }
    for (k, v) in extra { set(&mut h, k, v); }
    h
}

#[derive(Clone, Debug, Default)]
pub struct Resp {
    pub ok: bool,
    pub code: u16,
    pub body: String,
    pub url: String,
    pub error: String,
}

async fn resp_to_text(url: &str, r: Result<Response, reqwest::Error>) -> Resp {
    match r {
        Ok(res) => {
            let code = res.status().as_u16();
            let final_url = res.url().to_string();
            match res.text().await {
                Ok(body) => Resp {
                    ok: code >= 200 && code < 400 && !body.is_empty(),
                    code, body, url: final_url, error: String::new(),
                },
                Err(e) => Resp { ok: false, code, body: String::new(), url: final_url, error: e.to_string() },
            }
        }
        Err(e) => Resp { ok: false, code: 0, body: String::new(), url: url.to_string(), error: e.to_string() },
    }
}

pub async fn get_text(url: &str, ua: &str, referer: &str, cookie: &str, timeout_ms: u64) -> Resp {
    get_text_extra(url, ua, referer, cookie, timeout_ms, &[]).await
}

pub async fn get_text_extra(url: &str, ua: &str, referer: &str, cookie: &str, timeout_ms: u64, extra: &[(&str, &str)]) -> Resp {
    let req = client()
        .get(url)
        .headers(headers_for(ua, referer, cookie, extra))
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    resp_to_text(url, req.send().await).await
}

pub async fn get_text_headers(url: &str, headers: &[(&str, &str)], timeout_ms: u64) -> Resp {
    let mut h = HeaderMap::new();
    for (k, v) in headers {
        if let (Ok(n), Ok(val)) = (HeaderName::from_bytes(k.as_bytes()), HeaderValue::from_str(v)) {
            h.insert(n, val);
        }
    }
    let req = client().get(url).headers(h).timeout(Duration::from_millis(timeout_ms.max(1000)));
    resp_to_text(url, req.send().await).await
}

pub async fn post_json(url: &str, body: &Value, ua: &str, referer: &str, cookie: &str, timeout_ms: u64) -> Resp {
    let mut h = headers_for(ua, referer, cookie, &[("content-type", "application/json"), ("accept", "application/json")]);
    h.insert(ACCEPT, HeaderValue::from_static("application/json"));
    let req = client().post(url).headers(h).body(body.to_string())
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    resp_to_text(url, req.send().await).await
}

pub async fn post_json_headers(url: &str, body: &Value, headers: &[(&str, &str)], timeout_ms: u64) -> Resp {
    let mut h = HeaderMap::new();
    for (k, v) in headers {
        if let (Ok(n), Ok(val)) = (HeaderName::from_bytes(k.as_bytes()), HeaderValue::from_str(v)) {
            h.insert(n, val);
        }
    }
    if !h.contains_key(reqwest::header::CONTENT_TYPE) {
        h.insert(reqwest::header::CONTENT_TYPE, HeaderValue::from_static("application/json"));
    }
    let req = client().post(url).headers(h).body(body.to_string())
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    resp_to_text(url, req.send().await).await
}

pub async fn post_form_headers(url: &str, body: &str, headers: &[(&str, &str)], timeout_ms: u64) -> Resp {
    let mut h = HeaderMap::new();
    for (k, v) in headers {
        if let (Ok(n), Ok(val)) = (HeaderName::from_bytes(k.as_bytes()), HeaderValue::from_str(v)) {
            h.insert(n, val);
        }
    }
    if !h.contains_key(reqwest::header::CONTENT_TYPE) {
        h.insert(reqwest::header::CONTENT_TYPE, HeaderValue::from_static("application/x-www-form-urlencoded"));
    }
    let req = client().post(url).headers(h).body(body.to_string())
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    resp_to_text(url, req.send().await).await
}

pub struct BufResp {
    pub ok: bool,
    pub code: u16,
    pub buf: Vec<u8>,
    pub error: String,
}

pub async fn get_buf(url: &str, ua: &str, referer: &str, cookie: &str, timeout_ms: u64) -> BufResp {
    let extra = [("accept", "*/*")];
    let req = client().get(url).headers(headers_for(ua, referer, cookie, &extra))
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    match req.send().await {
        Ok(res) => {
            let code = res.status().as_u16();
            match res.bytes().await {
                Ok(b) => {
                    let buf = b.to_vec();
                    BufResp { ok: code >= 200 && code < 400 && !buf.is_empty(), code, buf, error: String::new() }
                }
                Err(e) => BufResp { ok: false, code, buf: Vec::new(), error: e.to_string() },
            }
        }
        Err(e) => BufResp { ok: false, code: 0, buf: Vec::new(), error: e.to_string() },
    }
}

pub async fn location_of(url: &str, ua: &str, referer: &str, method: &str, timeout_ms: u64) -> String {
    let m = match method.to_uppercase().as_str() {
        "HEAD" => Method::HEAD,
        "POST" => Method::POST,
        _ => Method::GET,
    };
    let req = no_redirect_client().request(m, url)
        .headers(headers_for(ua, referer, "", &[("accept", "*/*")]))
        .timeout(Duration::from_millis(timeout_ms.max(1000)));
    match req.send().await {
        Ok(res) => {
            let loc = res.headers().get(reqwest::header::LOCATION)
                .and_then(|v| v.to_str().ok()).unwrap_or("").to_string();
            if loc.is_empty() { return String::new(); }
            if let Ok(base) = url::Url::parse(url) {
                if let Ok(joined) = base.join(&loc) { return joined.to_string(); }
            }
            loc
        }
        Err(_) => String::new(),
    }
}

pub async fn head_location(url: &str, ua: &str, referer: &str) -> String {
    location_of(url, ua, referer, "HEAD", 8000).await
}

pub async fn get_location(url: &str, ua: &str, referer: &str) -> String {
    location_of(url, ua, referer, "GET", 15000).await
}

pub async fn probe_size(url: &str, ua: &str, referer: &str, cookie: &str) -> u64 {
    let extra = [("accept", "*/*"), ("range", "bytes=0-0")];
    let req = client().get(url).headers(headers_for(ua, referer, cookie, &extra))
        .timeout(Duration::from_secs(9));
    let res = match req.send().await { Ok(r) => r, Err(_) => return 0 };
    let mut size = 0u64;
    if let Some(cr) = res.headers().get("content-range").and_then(|v| v.to_str().ok()) {
        if let Some(slash) = cr.rfind('/') {
            if let Ok(n) = cr[slash + 1..].trim().parse::<u64>() { if n > 0 { size = n; } }
        }
    }
    if size == 0 {
        if let Some(cl) = res.headers().get("content-length").and_then(|v| v.to_str().ok()) {
            if let Ok(n) = cl.trim().parse::<u64>() { if n > 0 { size = n; } }
        }
    }
    size
}

fn dims_from_mp4(buf: &[u8]) -> Option<(u32, u32)> {
    let n = buf.len();
    let tag = [0x74u8, 0x6B, 0x68, 0x64];
    let mut i = 0usize;
    while i + 96 <= n {
        if buf[i..i + 4] == tag {
            let body = i + 4;
            let version = buf[body];
            let base = if version == 1 { body + 36 + 52 } else { body + 24 + 52 };
            if base + 8 <= n {
                let w = u32::from_be_bytes([buf[base], buf[base + 1], buf[base + 2], buf[base + 3]]) >> 16;
                let h = u32::from_be_bytes([buf[base + 4], buf[base + 5], buf[base + 6], buf[base + 7]]) >> 16;
                if w > 0 && h > 0 && w <= 8000 && h <= 8000 { return Some((w, h)); }
            }
        }
        i += 1;
    }
    None
}

async fn fetch_range(url: &str, ua: &str, referer: &str, cookie: &str, range: &str) -> Vec<u8> {
    let extra = [("accept", "*/*"), ("range", range)];
    let req = client().get(url).headers(headers_for(ua, referer, cookie, &extra))
        .timeout(Duration::from_secs(15));
    match req.send().await {
        Ok(res) if !res.status().is_client_error() && !res.status().is_server_error() => {
            res.bytes().await.map(|b| b.to_vec()).unwrap_or_default()
        }
        _ => Vec::new(),
    }
}

/// 返回 (width, height)；探测不到时返回 (0, 0)
pub async fn probe_dims(url: &str, ua: &str, referer: &str, cookie: &str) -> (u32, u32) {
    let b1 = fetch_range(url, ua, referer, cookie, "bytes=0-262143").await;
    if let Some((w, h)) = dims_from_mp4(&b1) { return (w, h); }
    let b2 = fetch_range(url, ua, referer, cookie, "bytes=-262144").await;
    if let Some((w, h)) = dims_from_mp4(&b2) { return (w, h); }
    (0, 0)
}

pub enum DlOutcome {
    Done { total: u64 },
    Paused { total: u64 },
    Error(String),
}

/// 流式下载并支持断点续传；ctrl 置 true 时停下并保留残片
pub async fn download_resume<F>(
    url: &str,
    file_path: &str,
    ua: &str,
    referer: &str,
    cookie: &str,
    ctrl: &AtomicBool,
    mut on_progress: F,
) -> DlOutcome
where
    F: FnMut(u64, u64),
{
    let mut start = 0u64;
    if let Ok(st) = tokio::fs::metadata(file_path).await {
        if st.is_file() { start = st.len(); }
    }
    let mut extra: Vec<(&str, &str)> = vec![("accept", "*/*")];
    let range_val = if start > 0 { Some(format!("bytes={}-", start)) } else { None };
    if let Some(r) = &range_val { extra.push(("range", r.as_str())); }
    let req = client().get(url).headers(headers_for(ua, referer, cookie, &extra));
    let res = match req.send().await {
        Ok(r) => r,
        Err(e) => return DlOutcome::Error(format!("网络错误 {}", e)),
    };
    let status = res.status().as_u16();
    if status == 416 {
        on_progress(start, start);
        return DlOutcome::Done { total: start };
    }
    if status >= 400 {
        return DlOutcome::Error(format!("HTTP {}", status));
    }
    let len_hdr = res.content_length().unwrap_or(0);
    let (file_pos, total) = if status == 206 {
        let total = if len_hdr > 0 { start + len_hdr } else { 0 };
        (start, total)
    } else {
        // 服务端忽略 Range，整份重下
        (0, len_hdr)
    };
    let mut file = if file_pos > 0 {
        match tokio::fs::OpenOptions::new().append(true).open(file_path).await {
            Ok(f) => f,
            Err(e) => return DlOutcome::Error(format!("打开文件失败: {}", e)),
        }
    } else {
        match tokio::fs::File::create(file_path).await {
            Ok(f) => f,
            Err(e) => return DlOutcome::Error(format!("打开文件失败: {}", e)),
        }
    };
    let mut received = file_pos;
    let mut last_notify = 0u64;
    let mut stream = res.bytes_stream();
    loop {
        if ctrl.load(Ordering::Relaxed) {
            let _ = file.flush().await;
            return DlOutcome::Paused { total: if total > 0 { total } else { received } };
        }
        let next = match tokio::time::timeout(Duration::from_millis(300), stream.next()).await {
            Err(_) => {
                if ctrl.load(Ordering::Relaxed) {
                    let _ = file.flush().await;
                    return DlOutcome::Paused { total: if total > 0 { total } else { received } };
                }
                continue;
            }
            Ok(n) => n,
        };
        match next {
            None => break,
            Some(Err(e)) => {
                let _ = file.flush().await;
                if ctrl.load(Ordering::Relaxed) {
                    return DlOutcome::Paused { total: if total > 0 { total } else { received } };
                }
                return DlOutcome::Error(format!("下载中断 {}", e));
            }
            Some(Ok(chunk)) => {
                if chunk.is_empty() { continue; }
                if let Err(e) = file.write_all(&chunk).await {
                    return DlOutcome::Error(format!("写入失败: {}", e));
                }
                received += chunk.len() as u64;
                let now = crate::store::now_ms();
                if now.saturating_sub(last_notify) > 120 || (total > 0 && received >= total) {
                    last_notify = now;
                    on_progress(received, total);
                }
            }
        }
    }
    let _ = file.flush().await;
    if total > 0 && received < total {
        on_progress(received, total);
        return DlOutcome::Error(format!("下载不完整 {}/{}", received, total));
    }
    let fin = if total == 0 || received >= total { received } else { total };
    on_progress(received, fin);
    DlOutcome::Done { total: fin }
}

/// 同步等待文件不存在（保留给外部调用）
pub fn _path_missing(p: &str) -> bool { !Path::new(p).exists() }
