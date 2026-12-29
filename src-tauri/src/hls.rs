// 映刻 · HLS m3u8 解析（解析器与下载器共用，对应 Electron 版 downloader.js parseM3u8）
use std::collections::HashMap;

#[derive(Clone, Debug, Default)]
pub struct Key {
    pub method: String,
    pub uri: String,
    pub iv: String,
}

#[derive(Clone, Debug)]
pub struct Seg {
    pub url: String,
    pub seq: u64,
    pub key: Option<Key>,
}

#[derive(Clone, Debug)]
pub struct Variant {
    pub url: String,
    pub bw: u64,
    pub res: String,
    pub group: String,
    pub width: u32,
    pub height: u32,
    pub short_side: u32,
    pub label: String,
}

#[derive(Clone, Debug)]
pub struct Audio {
    pub url: String,
    pub group: String,
    pub default: bool,
}

#[derive(Clone, Debug, Default)]
pub struct Playlist {
    pub has_master: bool,
    pub variants: Vec<Variant>,
    pub audio: Vec<Audio>,
    pub segments: Vec<Seg>,
    pub seq: u64,
    pub key: Option<Key>,
}

pub fn parse_attrs(s: &str) -> HashMap<String, String> {
    let mut out = HashMap::new();
    let key_chars: Vec<char> = s.chars().collect();
    let mut i = 0usize;
    let n = key_chars.len();
    while i < n {
        // 读 key
        while i < n && (key_chars[i] == ' ' || key_chars[i] == ',' || key_chars[i] == '\t') { i += 1; }
        let kstart = i;
        while i < n && key_chars[i] != '=' && key_chars[i] != ',' { i += 1; }
        if i >= n || key_chars[i] != '=' {
            while i < n && key_chars[i] != ',' { i += 1; }
            continue;
        }
        let key: String = key_chars[kstart..i].iter().collect::<String>().trim().to_uppercase();
        i += 1;
        let val: String;
        if i < n && key_chars[i] == '"' {
            i += 1;
            let vstart = i;
            while i < n && key_chars[i] != '"' { i += 1; }
            val = key_chars[vstart..i].iter().collect();
            if i < n { i += 1; }
            while i < n && key_chars[i] != ',' { i += 1; }
        } else {
            let vstart = i;
            while i < n && key_chars[i] != ',' { i += 1; }
            val = key_chars[vstart..i].iter().collect::<String>().trim().to_string();
        }
        if !key.is_empty() { out.insert(key, val); }
        if i < n && key_chars[i] == ',' { i += 1; }
    }
    out
}

pub fn resolve_url(base: &str, rel: &str) -> String {
    let rel = rel.trim();
    if let Ok(u) = url::Url::parse(base) {
        if let Ok(j) = u.join(rel) { return j.to_string(); }
    }
    rel.to_string()
}

pub fn label_for_height(h: u32) -> String {
    if h >= 2000 { "4K".into() }
    else if h >= 1400 { "2K".into() }
    else if h >= 1000 { "1080P".into() }
    else if h >= 700 { "720P".into() }
    else if h >= 500 { "540P".into() }
    else if h >= 440 { "480P".into() }
    else if h > 0 { format!("{}P", h) }
    else { "HLS".into() }
}

pub fn parse_m3u8(text: &str, base_url: &str) -> Playlist {
    let mut pl = Playlist::default();
    let mut current_key: Option<Key> = None;
    let mut pending_stream: Option<HashMap<String, String>> = None;
    let mut seq = 0u64;
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() { continue; }
        if line.starts_with("#EXT-X-STREAM-INF") {
            pl.has_master = true;
            pending_stream = Some(parse_attrs(&line[18..]));
        } else if line.starts_with("#EXT-X-MEDIA") {
            let a = parse_attrs(&line[13..]);
            if a.get("TYPE").map(|s| s.as_str()) == Some("AUDIO") {
                if let Some(uri) = a.get("URI") {
                    if !uri.is_empty() {
                        let u = resolve_url(base_url, uri);
                        if !pl.audio.iter().any(|x| x.url == u) {
                            pl.audio.push(Audio {
                                url: u,
                                group: a.get("GROUP-ID").cloned().unwrap_or_default(),
                                default: a.get("DEFAULT").map(|x| x == "YES").unwrap_or(false),
                            });
                        }
                    }
                }
            }
        } else if line.starts_with("#EXT-X-KEY") {
            let a = parse_attrs(&line[11..]);
            let method = a.get("METHOD").cloned().unwrap_or_default();
            if !method.is_empty() && method != "NONE" {
                let uri = a.get("URI").map(|x| resolve_url(base_url, x)).unwrap_or_default();
                let iv = a.get("IV").cloned().unwrap_or_default();
                current_key = Some(Key { method, uri, iv });
                pl.key = current_key.clone();
            } else if method == "NONE" {
                current_key = None;
                pl.key = None;
            }
        } else if line.starts_with("#EXT-X-MEDIA-SEQUENCE") {
            seq = line.split(':').nth(1).and_then(|x| x.trim().parse::<u64>().ok()).unwrap_or(0);
            pl.seq = seq;
        } else if !line.starts_with('#') {
            let u = resolve_url(base_url, line);
            if let Some(st) = pending_stream.take() {
                let res = st.get("RESOLUTION").cloned().unwrap_or_default();
                let (mut w, mut h) = (0u32, 0u32);
                if let Some((a, b)) = res.split_once('x') {
                    w = a.trim().parse().unwrap_or(0);
                    h = b.trim().parse().unwrap_or(0);
                }
                let short = if w > 0 && h > 0 { w.min(h) } else { h };
                pl.variants.push(Variant {
                    url: u,
                    bw: st.get("BANDWIDTH").and_then(|x| x.parse().ok()).unwrap_or(0),
                    res,
                    group: st.get("AUDIO").cloned().unwrap_or_default(),
                    width: w, height: h, short_side: short,
                    label: label_for_height(short),
                });
            } else {
                let s = pl.seq + pl.segments.len() as u64;
                pl.segments.push(Seg { url: u, seq: s, key: current_key.clone() });
            }
        }
    }
    pl
}

/// 解析 m3u8 时（解析阶段）收集清晰度变体：优先按短边去重降序
pub fn variant_url_with_height(url: &str, short_side: u32) -> String {
    if short_side > 0 {
        let base = url.split('#').next().unwrap_or(url);
        format!("{}#ykh={}", base, short_side)
    } else { url.to_string() }
}