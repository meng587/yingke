// 映刻 · 隐藏浏览器兜底（对应 Electron 版 src/main/webparse.js 的通用页面通道）
// 用不可见的系统 WebView 真加载分享页，注入网络抓包钩子，等待脚本渲染后取回 HTML/video 地址/网络响应，
// 再交给 parse::parse_rendered 统一解析。
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use tauri::{AppHandle, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

use crate::http;

static SEQ: AtomicUsize = AtomicUsize::new(0);

const UA_PC: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const UA_IOS: &str = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.6 Mobile/15E148 Safari/604.1";

const HOOK_JS: &str = r#"(function(){
  try {
    if (window.__ykHooked) return; window.__ykHooked = true;
    window.__ykNet = []; window.__ykGears = [];
    function push(u, body, ct){
      try {
        if (!u) return;
        var s = typeof body === 'string' ? body : '';
        window.__ykNet.push({ u: String(u).slice(0, 2000), ct: String(ct || ''), len: s.length, body: s.length > 40000 ? s.slice(0, 40000) : s });
        if (window.__ykNet.length > 70) window.__ykNet.shift();
        var su = String(u);
        if (/\.(mp4|m3u8|flv|mov|webm)(\?|$)/i.test(su) || /mime_type=video|video_mp4/i.test(su)) {
          if (!window.__ykGears.some(function(x){ return x.u === su; })) window.__ykGears.push({ u: su.slice(0, 2000) });
          if (window.__ykGears.length > 30) window.__ykGears.shift();
        }
      } catch (e) {}
    }
    try {
      var open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url){ this.__ykU = url; this.__ykM = method; return open.apply(this, arguments); };
      XMLHttpRequest.prototype.send = function(){
        var x = this;
        x.addEventListener('load', function(){
          try {
            var ct = x.getResponseHeader('content-type') || '';
            if (/json|text|html|xml|javascript|mpegurl|octet-stream/i.test(ct)) push(x.responseURL || x.__ykU, x.responseText, ct);
          } catch (e) {}
        });
        return send.apply(this, arguments);
      };
    } catch (e) {}
    try {
      if (window.fetch) {
        var of = window.fetch;
        window.fetch = function(input, init){
          var u = typeof input === 'string' ? input : (input && input.url) || '';
          return of.apply(this, arguments).then(function(resp){
            try {
              var ct = (resp.headers && resp.headers.get('content-type')) || '';
              push(resp.url || u, '', ct);
              if (/json|text|html|xml|javascript|mpegurl/i.test(ct)) {
                resp.clone().text().then(function(t){
                  try {
                    var hit = window.__ykNet.filter(function(x){ return x.u === String(resp.url || u).slice(0,2000); })[0];
                    if (hit) { hit.len = t.length; hit.body = t.slice(0, 40000); }
                    else push(resp.url || u, t, ct);
                  } catch (e) {}
                }).catch(function(){});
              }
            } catch (e) {}
            return resp;
          });
        };
      }
    } catch (e) {}
  } catch (e) {}
})();"#;

const EXTRACT_JS: &str = r#"(function(){
  try {
    var vids = [];
    try {
      document.querySelectorAll('video, audio, source').forEach(function(el){
        var u = el.currentSrc || el.src || '';
        if (u && u.length > 8 && vids.indexOf(u) < 0) vids.push(u);
        try { el.querySelectorAll && el.querySelectorAll('source').forEach(function(s){ if (s.src && vids.indexOf(s.src) < 0) vids.push(s.src); }); } catch (e) {}
      });
    } catch (e) {}
    var html = '';
    try { html = document.documentElement ? document.documentElement.outerHTML : ''; } catch (e) {}
    var metas = [];
    try {
      document.querySelectorAll('meta[property="og:video"],meta[property="og:video:url"],meta[property="og:video:secure_url"],meta[property="og:image"],meta[property="og:title"]').forEach(function(m){
        var c = m.getAttribute('content') || '';
        if (c) metas.push(c.slice(0, 1500));
      });
    } catch (e) {}
    var net = [];
    try {
      (window.__ykNet || []).forEach(function(x){ net.push({ u: x.u, ct: x.ct, len: x.len, body: x.body }); });
    } catch (e) {}
    var gears = [];
    try { (window.__ykGears || []).forEach(function(x){ gears.push(x.u); }); } catch (e) {}
    return {
      ok: true,
      url: String(location.href || ''),
      title: String(document.title || ''),
      ready: String(document.readyState || ''),
      html: String(html).slice(0, 600000),
      vids: vids.slice(0, 24),
      metas: metas,
      gears: gears,
      net: net
    };
  } catch (e) {
    return { ok: false, err: String(e) };
  }
})()"#;

fn choose_ua(platform: &str, host: &str) -> &'static str {
    if matches!(platform, "xhs" | "weibo" | "xigua" | "kuaishou" | "douyin") || host.contains("m.weibo") || host.contains("ixigua") {
        UA_IOS
    } else {
        UA_PC
    }
}

fn min_wait_ms(platform: &str) -> u64 {
    match platform {
        "xhs" => 4200,
        "weibo" => 2000,
        "xigua" => 3500,
        "youtube" => 5000,
        "wenku" => 3500,
        _ => 2200,
    }
}

fn max_wait_ms(platform: &str) -> u64 {
    match platform {
        "youtube" => 18000,
        "xigua" => 14000,
        "xhs" => 14000,
        "wenku" => 14000,
        _ => 13000,
    }
}

async fn eval_json(win: &WebviewWindow, js: &str) -> Option<Value> {
    let (tx, rx) = tokio::sync::oneshot::channel::<String>();
    let tx = Mutex::new(Some(tx));
    let r = win.eval_with_callback(js, move |s| {
        if let Ok(mut g) = tx.lock() {
            if let Some(t) = g.take() { let _ = t.send(s); }
        }
    });
    if r.is_err() { return None; }
    let s = tokio::time::timeout(Duration::from_millis(3500), rx).await.ok()?.ok()?;
    if s.trim().is_empty() || s.trim() == "null" { return None; }
    if let Ok(v) = serde_json::from_str::<Value>(&s) {
        if v.is_object() || v.is_array() { return Some(v); }
        if let Some(st) = v.as_str() {
            if let Ok(v2) = serde_json::from_str::<Value>(st) { return Some(v2); }
        }
    }
    serde_json::from_str::<Value>(&s).ok()
}

fn collect_media(result: &Value) -> (Vec<String>, String) {
    let mut urls: Vec<String> = Vec::new();
    let mut push = |u: &str| {
        let t = u.trim().trim_matches('"');
        if t.len() > 10 && t.starts_with("http") && !urls.iter().any(|x| x == t) {
            urls.push(t.to_string());
        }
    };
    if let Some(arr) = result.get("vids").and_then(|v| v.as_array()) {
        for v in arr { if let Some(s) = v.as_str() { push(s); } }
    }
    if let Some(arr) = result.get("gears").and_then(|v| v.as_array()) {
        for v in arr { if let Some(s) = v.as_str() { push(s); } }
    }
    if let Some(arr) = result.get("metas").and_then(|v| v.as_array()) {
        for v in arr { if let Some(s) = v.as_str() { push(s); } }
    }
    if let Some(arr) = result.get("net").and_then(|v| v.as_array()) {
        for n in arr {
            let u = n.get("u").and_then(|v| v.as_str()).unwrap_or("");
            let ct = n.get("ct").and_then(|v| v.as_str()).unwrap_or("");
            let body = n.get("body").and_then(|v| v.as_str()).unwrap_or("");
            if ct.contains("mpegurl") || ct.contains("video") || ct.contains("octet-stream") { push(u); }
            // 从 JSON/文本响应里扫媒体直链
            if !body.is_empty() {
                for pat in ["\"masterUrl\":\"", "\"backupUrl\":", "\"playUrl\":\"", "\"videoUrl\":\"", "\"url\":\"http", "https://", "http://"] {
                    let mut start = 0usize;
                    let mut hits = 0usize;
                    while let Some(idx) = body[start..].find(pat) {
                        if hits > 40 { break; }
                        let abs = start + idx;
                        let seg_start = if pat == "https://" || pat == "http://" { abs } else { abs + pat.len() };
                        let tail = &body[seg_start..];
                        let end = tail.find(|c: char| c == '"' || c == '\\' || c == '\'' || c == ' ' || c == '\n' || c == '\r' || c == ',' || c == '}' || c == ']').unwrap_or(tail.len().min(1500));
                        let cand = &tail[..end.min(1500)];
                        let low = cand.to_lowercase();
                        if low.starts_with("http") && (low.contains(".mp4") || low.contains(".m3u8") || low.contains(".flv") || low.contains(".mov") || low.contains(".webm") || low.contains("mime_type=video") || low.contains("video_mp4")) {
                            push(cand);
                        }
                        start = abs + pat.len().max(1);
                        hits += 1;
                    }
                }
            }
        }
    }
    let html = result.get("html").and_then(|v| v.as_str()).unwrap_or("").to_string();
    (urls, html)
}

/// 用隐藏 webview 加载页面并回收渲染结果。成功返回 `{html, vids, url, title, ...}`
pub async fn fetch_rendered(app: &AppHandle, url: &str, platform: &str) -> Option<Value> {
    let parsed: url::Url = url.parse().ok()?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" { return None; }
    let host = parsed.host_str().unwrap_or("").to_string();
    let ua = choose_ua(platform, &host);
    let label = format!("ykwp{}", SEQ.fetch_add(1, Ordering::SeqCst));
    let builder = WebviewWindowBuilder::new(app, &label, WebviewUrl::External(parsed))
        .title("映刻 · 页面解析")
        .visible(false)
        .skip_taskbar(true)
        .inner_size(1280.0, 820.0)
        .user_agent(ua)
        .initialization_script(HOOK_JS);
    let win = match builder.build() {
        Ok(w) => w,
        Err(_) => return None,
    };
    let started = Instant::now();
    let min_wait = Duration::from_millis(min_wait_ms(platform));
    let deadline = Duration::from_millis(max_wait_ms(platform));
    let mut last_good: Option<Value> = None;
    let mut complete_since: Option<Instant> = None;

    loop {
        tokio::time::sleep(Duration::from_millis(650)).await;
        let elapsed = started.elapsed();
        if elapsed > deadline { break; }
        if let Some(v) = eval_json(&win, EXTRACT_JS).await {
            if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) {
                let html_len = v.get("html").and_then(|x| x.as_str()).map(|s| s.len()).unwrap_or(0);
                let ready = v.get("ready").and_then(|x| x.as_str()).unwrap_or("");
                let has_vid = v.get("vids").and_then(|x| x.as_array()).map(|a| !a.is_empty()).unwrap_or(false)
                    || v.get("gears").and_then(|x| x.as_array()).map(|a| !a.is_empty()).unwrap_or(false);
                if html_len > 300 { last_good = Some(v.clone()); }
                if elapsed >= min_wait && ((ready == "complete" && html_len > 600) || has_vid) {
                    if complete_since.is_none() { complete_since = Some(Instant::now()); }
                    // 页面加载完后再多等一会儿，让 SPA 的首屏接口返回
                    let grace = match platform {
                        "xhs" => 2600,
                        "weibo" => 1600,
                        "xigua" => 2200,
                        "youtube" => 2500,
                        _ => 1500,
                    };
                    if complete_since.map(|t| t.elapsed() >= Duration::from_millis(grace)).unwrap_or(false) {
                        last_good = Some(v);
                        break;
                    }
                }
            }
        }
    }
    let final_res = if let Some(v) = last_good.clone() { Some(v) } else { eval_json(&win, EXTRACT_JS).await };
    let _ = win.destroy();
    match final_res {
        Some(v) if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) => {
            let (urls, html) = collect_media(&v);
            let title = v.get("title").and_then(|x| x.as_str()).unwrap_or("").to_string();
            let final_url = v.get("url").and_then(|x| x.as_str()).unwrap_or("").to_string();
            Some(json!({ "html": html, "urls": urls, "title": title, "finalUrl": final_url, "htmlLen": html.len() }))
        }
        _ => None,
    }
}

#[allow(dead_code)]
fn _unused_http_ua() -> &'static str { http::UA_PC }