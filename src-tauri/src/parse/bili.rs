use super::*;

/* ---------------- B 站 ---------------- */
#[derive(Default)]
pub(super) struct BiliState {
    variants: Vec<Value>,
    audio: Option<(Vec<String>, f64)>,
}

fn bili_q_name(q: i64) -> String {
    match q {
        127.. => "8K".into(),
        126 => "杜比视界".into(),
        125 => "HDR".into(),
        120 => "4K".into(),
        116 => "1080P60".into(),
        112 => "1080P+".into(),
        80 => "1080P".into(),
        74 => "720P60".into(),
        64 => "720P".into(),
        32 => "480P".into(),
        16 => "360P".into(),
        _ if q > 0 => format!("Q{}", q),
        _ => "未知档".into(),
    }
}

fn bili_height_of_q(q: i64) -> u32 {
    match q {
        127.. => 4320,
        126 | 125 | 120 => 2160,
        116 | 112 | 80 => 1080,
        74 | 64 => 720,
        32 => 480,
        16 => 360,
        q if q >= 1000 => q as u32,
        q if q > 0 => q as u32,
        _ => 0,
    }
}

fn bili_stream_urls(v: &Value) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    let add = |out: &mut Vec<String>, u: &str| {
        let t = u.trim();
        if t.len() >= 10 && t.starts_with("http") && !out.iter().any(|x| x == t) { out.push(t.to_string()); }
    };
    for key in ["baseUrl", "base_url", "url", "u"] {
        if let Some(u) = v.get(key).and_then(|x| x.as_str()) { add(&mut out, u); }
    }
    for key in ["backupUrl", "backup_url"] {
        match v.get(key) {
            Some(Value::String(s)) => add(&mut out, s),
            Some(Value::Array(a)) => for x in a { if let Some(s) = x.as_str() { add(&mut out, s); } },
            _ => {}
        }
    }
    out
}

fn bili_url_score(u: &str) -> i32 {
    let h = host_of(u);
    if h.contains("bilivideo.com") && !h.contains("mcdn") { 0 }
    else if h.contains("bilivideo") { 1 }
    else if h.contains("akamai") { 2 }
    else { 3 }
}

fn bili_rank_urls(urls: Vec<String>) -> Vec<String> {
    let mut uniq: Vec<String> = Vec::new();
    for u in urls {
        if u.len() < 10 || uniq.contains(&u) { continue; }
        uniq.push(u);
    }
    let mut indexed: Vec<(usize, String)> = uniq.into_iter().enumerate().collect();
    indexed.sort_by(|a, b| bili_url_score(&a.1).cmp(&bili_url_score(&b.1)).then(a.0.cmp(&b.0)));
    indexed.into_iter().map(|(_, u)| u).collect()
}

pub(super) fn bili_collect_play_data(d: &Value, state: &mut BiliState) {
    if !d.is_object() { return; }
    if let Some(dash) = d.get("dash") {
        if let Some(as_arr) = dash.get("audio").and_then(|v| v.as_array()) {
            for a in as_arr {
                let urls = bili_rank_urls(bili_stream_urls(a));
                if urls.is_empty() { continue; }
                let bw = a.get("bandwidth").and_then(|v| v.as_f64()).unwrap_or(0.0);
                let replace = match &state.audio {
                    Some((_, b)) => bw > *b,
                    None => true,
                };
                if replace { state.audio = Some((urls, bw)); }
            }
        }
        if let Some(vs) = dash.get("video").and_then(|v| v.as_array()) {
            let mut got: Vec<&Value> = vs.iter()
                .filter(|v| v.get("codecid").and_then(|x| x.as_i64()).unwrap_or(0) != 13 && !bili_stream_urls(v).is_empty())
                .collect();
            got.sort_by(|a, b| {
                let ha = a.get("height").and_then(|v| v.as_i64()).unwrap_or(0);
                let hb = b.get("height").and_then(|v| v.as_i64()).unwrap_or(0);
                let ba = a.get("bandwidth").and_then(|v| v.as_i64()).unwrap_or(0);
                let bb = b.get("bandwidth").and_then(|v| v.as_i64()).unwrap_or(0);
                hb.cmp(&ha).then(bb.cmp(&ba))
            });
            let mut seen: HashSet<String> = HashSet::new();
            for v in got {
                let w = v.get("width").and_then(|x| x.as_i64()).unwrap_or(0) as u32;
                let h = v.get("height").and_then(|x| x.as_i64()).unwrap_or(0) as u32;
                let bw = v.get("bandwidth").and_then(|x| x.as_i64()).unwrap_or(0) as f64;
                let qid = v.get("id").and_then(|x| x.as_i64()).unwrap_or(0);
                let codecid = v.get("codecid").and_then(|x| x.as_i64()).unwrap_or(0);
                let urls = bili_rank_urls(bili_stream_urls(v));
                if urls.is_empty() { continue; }
                let key = format!("{}@{}x{}", qid, w, h);
                if !seen.insert(key) { continue; }
                let mut lb = bili_q_name(qid);
                if w > 0 && h > 0 { lb.push_str(&format!(" · {}×{}", w, h)); }
                if bw > 0.0 { lb.push_str(&format!(" · {:.1}Mbps", (bw / 1048576.0 * 10.0).round() / 10.0)); }
                if codecid == 12 { lb.push_str(" · HEVC"); }
                else if codecid == 7 { lb.push_str(" · H.264"); }
                lb.push_str(" · 音画分离");
                let mut vv = make_variant(&lb, &urls[0]);
                if urls.len() > 1 {
                    vv["backups"] = json!(urls[1..].to_vec());
                }
                vv["height"] = json!(if h > 0 { h } else { bili_height_of_q(qid) });
                vv["bandwidth"] = json!(bw as i64);
                vv["isDash"] = json!(true);
                state.variants.push(vv);
            }
        }
    }
    if let Some(durl) = d.get("durl").and_then(|v| v.as_array()) {
        let dq = d.get("mp4Quality").or_else(|| d.get("quality")).and_then(|x| x.as_i64()).unwrap_or(0);
        for du in durl {
            let mut raw: Vec<String> = Vec::new();
            for k in ["url", "u"] {
                if let Some(u) = du.get(k).and_then(|x| x.as_str()) { raw.push(u.to_string()); }
            }
            for k in ["backup_url", "backupUrl"] {
                match du.get(k) {
                    Some(Value::String(s)) => raw.push(s.clone()),
                    Some(Value::Array(a)) => for x in a { if let Some(s) = x.as_str() { raw.push(s.to_string()); } },
                    _ => {}
                }
            }
            let urls = bili_rank_urls(raw);
            if urls.is_empty() { continue; }
            let q = du.get("_quality").and_then(|x| x.as_i64()).unwrap_or(if dq > 0 { dq } else { 64 });
            let sz = du.get("size").and_then(|x| x.as_f64()).unwrap_or(0.0);
            let mut lb = bili_q_name(q);
            if sz > 0.0 { lb.push_str(&format!(" · {:.1}MB", (sz / 1048576.0 * 10.0).round() / 10.0)); }
            lb.push_str(" · 单流含音轨");
            let mut vv = make_variant(&lb, &urls[0]);
            if urls.len() > 1 { vv["backups"] = json!(urls[1..].to_vec()); }
            vv["height"] = json!(bili_height_of_q(q));
            vv["bandwidth"] = json!(0);
            state.variants.push(vv);
        }
    }
}

pub(super) fn bili_item_from_state(mut state: BiliState, meta: &Value) -> Option<Value> {
    if state.variants.is_empty() { return None; }
    for v in state.variants.iter_mut() {
        if v.get("isDash").and_then(|x| x.as_bool()).unwrap_or(false) {
            if let Some((urls, _)) = &state.audio {
                if !urls.is_empty() {
                    v["audioUrl"] = json!(urls[0]);
                    if urls.len() > 1 { v["audioBackups"] = json!(urls[1..].to_vec()); }
                }
            }
        }
    }
    state.variants.sort_by(|a, b| {
        let ha = a.get("height").and_then(|v| v.as_i64()).unwrap_or(0);
        let hb = b.get("height").and_then(|v| v.as_i64()).unwrap_or(0);
        let ba = a.get("bandwidth").and_then(|v| v.as_i64()).unwrap_or(0);
        let bb = b.get("bandwidth").and_then(|v| v.as_i64()).unwrap_or(0);
        hb.cmp(&ha).then(bb.cmp(&ba))
    });
    let mut dash_heights: HashSet<i64> = HashSet::new();
    for v in &state.variants {
        if v.get("isDash").and_then(|x| x.as_bool()).unwrap_or(false) {
            if let Some(h) = v.get("height").and_then(|x| x.as_i64()) {
                if h > 0 { dash_heights.insert(h); }
            }
        }
    }
    let mut seen_url: HashSet<String> = HashSet::new();
    let mut variants: Vec<Value> = Vec::new();
    for v in state.variants {
        let u = v.get("url").and_then(|x| x.as_str()).unwrap_or("").to_string();
        if u.is_empty() || seen_url.contains(&u) { continue; }
        let is_dash = v.get("isDash").and_then(|x| x.as_bool()).unwrap_or(false);
        let h = v.get("height").and_then(|x| x.as_i64()).unwrap_or(0);
        if !is_dash && h > 0 && dash_heights.contains(&h) { continue; }
        seen_url.insert(u);
        variants.push(v);
    }
    if variants.is_empty() { return None; }
    let mut item = new_item("bilibili");
    item["referer"] = json!("https://www.bilibili.com/");
    item["title"] = json!(meta.get("t").and_then(|v| v.as_str()).filter(|s| !s.is_empty()).unwrap_or("B站视频"));
    item["durationSec"] = json!(meta.get("dur").and_then(|v| v.as_f64()).unwrap_or(0.0));
    item["author"] = json!(meta.get("author").and_then(|v| v.as_str()).unwrap_or(""));
    item["cover"] = json!(meta.get("cover").and_then(|v| v.as_str()).unwrap_or(""));
    item["videoUrl"] = json!(variants[0].get("url").cloned().unwrap_or(Value::Null));
    item["audioUrl"] = json!(variants[0].get("audioUrl").and_then(|v| v.as_str()).unwrap_or(""));
    item["noWatermark"] = json!(true);
    item["variants"] = json!(variants);
    if let Some(col) = meta.get("col").and_then(|v| v.as_array()) {
        if col.len() > 1 {
            item["collection"] = json!(col);
            item["collectionTitle"] = json!(meta.get("colTitle").and_then(|v| v.as_str()).filter(|s| !s.is_empty()).unwrap_or("合集"));
        }
    }
    Some(item)
}

async fn bili_play_data(api_base: &str, params: &str, referer: &str, cookie: &str) -> Option<Value> {
    let url = format!("{}{}", api_base, params);
    let r = http::get_text(&url, UA_PC, referer, cookie, 20000).await;
    if !r.ok { return None; }
    serde_json::from_str::<Value>(&r.body).ok()
}

pub(super) async fn parse_bili_episode(part: &Value, cookie: &str) -> Option<Value> {
    let cid = part.get("cid").and_then(|v| v.as_str()).unwrap_or("");
    let bvid = part.get("bvid").and_then(|v| v.as_str()).unwrap_or("");
    let aid = part.get("aid").and_then(|v| v.as_str()).unwrap_or("");
    if cid.is_empty() || (bvid.is_empty() && aid.is_empty()) { return None; }
    let reference = format!("https://www.bilibili.com/video/{}", bvid);
    let key = if !aid.is_empty() && aid != "0" { format!("avid={}", aid) } else { format!("bvid={}", bvid) };
    let base = format!("https://api.bilibili.com/x/player/playurl?{}&cid={}&fnver=0&fourk=1&try_look=1", key, cid);
    let mut state = BiliState::default();
    for params in [format!("{}&qn=112&fnval=1", base), format!("{}&qn=127&fnval=4048", base)] {
        let r = http::get_text(&params, UA_PC, &reference, cookie, 20000).await;
        if !r.ok { continue; }
        if let Ok(pj) = serde_json::from_str::<Value>(&r.body) {
            if let Some(d) = pj.get("data") { bili_collect_play_data(d, &mut state); }
        }
    }
    bili_item_from_state(state, &json!({
        "bvid": bvid,
        "t": part.get("title").and_then(|v| v.as_str()).unwrap_or(bvid),
        "dur": part.get("durationSec").and_then(|v| v.as_f64()).unwrap_or(0.0),
        "cover": part.get("cover").and_then(|v| v.as_str()).unwrap_or("")
    }))
}

pub(super) async fn parse_bili_bangumi(url: &str, ep_id: &str, ss_id: &str, cookie: &str) -> Result<Value, PErr> {
    let vq = if !ep_id.is_empty() { format!("ep_id={}", ep_id) } else { format!("season_id={}", ss_id) };
    let api = format!("https://api.bilibili.com/pgc/view/web/season?{}", vq);
    let vr = http::get_text(&api, UA_PC, "https://www.bilibili.com/", cookie, 20000).await;
    if !vr.ok { return Err(PErr::new("bilibili", format!("B站番剧信息读取失败 HTTP {}", vr.code))); }
    let vj: Value = serde_json::from_str(&vr.body).map_err(|_| PErr::new("bilibili", "B站番剧信息格式异常"))?;
    if vj.get("code").and_then(|v| v.as_i64()) != Some(0) {
        return Err(PErr::new("bilibili", "B站番剧信息读取失败（可能需要登录）"));
    }
    let result = vj.get("result").cloned().unwrap_or_else(|| json!({}));
    let episodes = result.get("episodes").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    let mut cur: Option<&Value> = None;
    if !ep_id.is_empty() {
        cur = episodes.iter().find(|e| e.get("ep_id").and_then(|v| v.as_i64()).map(|x| x.to_string()) == Some(ep_id.to_string()));
    }
    if cur.is_none() { cur = episodes.first(); }
    let cur = match cur {
        Some(e) => e.clone(),
        None => {
            // 兼容旧结构：result 直接含 cid/bvid
            if result.get("cid").is_none() { return Err(PErr::new("bilibili", "未找到可播放的番剧剧集")); }
            result.clone()
        }
    };
    let cid = cur.get("cid").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default();
    let mut ep_for_play = if !ep_id.is_empty() { ep_id.to_string() } else {
        cur.get("ep_id").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default()
    };
    if ep_for_play.is_empty() {
        ep_for_play = grab(&vr.body, r#""ep_id":(\d+)"#);
    }
    if cid.is_empty() || ep_for_play.is_empty() {
        return Err(PErr::new("bilibili", "B站番剧未找到可用播放信息"));
    }
    let bvid = cur.get("bvid").and_then(|v| v.as_str()).unwrap_or("").to_string();
    let season_title = result.get("season_title").and_then(|v| v.as_str()).unwrap_or("");
    let long_title = cur.get("long_title").and_then(|v| v.as_str())
        .or_else(|| cur.get("title").and_then(|v| v.as_str())).unwrap_or("");
    let title = if !season_title.is_empty() && !long_title.is_empty() {
        format!("{} · {}", season_title, long_title)
    } else if !season_title.is_empty() { season_title.to_string() } else { long_title.to_string() };

    let play_url = format!("https://api.bilibili.com/pgc/player/web/playurl?ep_id={}&cid={}&qn=127&fnval=4048&fnver=0&fourk=1&try_look=1", ep_for_play, cid);
    let pr = http::get_text(&play_url, UA_PC, url, cookie, 20000).await;
    if !pr.ok { return Err(PErr::new("bilibili", format!("B站番剧播放地址读取失败 HTTP {}", pr.code))); }
    let pj: Value = serde_json::from_str(&pr.body).map_err(|_| PErr::new("bilibili", "B站番剧播放信息格式异常"))?;
    let pcode = pj.get("code").and_then(|v| v.as_i64()).unwrap_or(-1);
    if pcode != 0 {
        let msg = pj.get("message").and_then(|v| v.as_str()).unwrap_or("B站番剧播放信息读取失败").to_string();
        if ["登录", "大会员", "会员", "付费"].iter().any(|k| msg.contains(k)) {
            return Err(PErr::new("bilibili", msg));
        }
        return Err(PErr::new("bilibili", "B站番剧当前无法播放"));
    }
    let pd = pj.get("result").cloned().unwrap_or_else(|| json!({}));
    let mut state = BiliState::default();
    bili_collect_play_data(&pd, &mut state);
    if state.variants.is_empty() {
        if pd.get("accept_quality").and_then(|v| v.as_array()).map(|a| !a.is_empty()).unwrap_or(false) {
            return Err(PErr::new("bilibili", "B站番剧/影视需要登录或大会员，当前未获取到可播放地址"));
        }
        return Err(PErr::new("bilibili", "B站番剧未获取到可播放地址"));
    }
    let dur = cur.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0);
    let mut item = bili_item_from_state(state, &json!({
        "bvid": bvid, "t": title,
        "dur": if dur > 100000.0 { (dur / 1000.0).floor() } else { dur },
        "cover": cur.get("cover").and_then(|v| v.as_str()).unwrap_or("")
    })).ok_or_else(|| PErr::new("bilibili", "B站番剧未获取到可播放地址"))?;
    // 合集
    let mut col: Vec<Value> = Vec::new();
    for e in &episodes {
        let ep_title = e.get("long_title").and_then(|v| v.as_str())
            .or_else(|| e.get("title").and_then(|v| v.as_str())).unwrap_or("");
        let e_ep_id = e.get("ep_id").and_then(|v| v.as_i64()).unwrap_or(0);
        if e_ep_id <= 0 { continue; }
        let edur = e.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0);
        col.push(json!({
            "title": ep_title,
            "bvid": e.get("bvid").and_then(|v| v.as_str()).unwrap_or(""),
            "cid": e.get("cid").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default(),
            "aid": e.get("aid").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default(),
            "epId": e_ep_id.to_string(),
            "page": 0,
            "durationSec": if edur > 100000.0 { (edur / 1000.0).floor() } else { edur },
            "cover": e.get("cover").and_then(|v| v.as_str()).unwrap_or("")
        }));
    }
    if col.len() > 1 {
        item["collection"] = json!(col);
        item["collectionTitle"] = json!(if season_title.is_empty() { "番剧" } else { season_title });
    }
    Ok(item)
}

pub(super) async fn parse_bilibili(url: &str, cookie: &str) -> Result<Value, PErr> {
    let ep_id = grab(url, r"/bangumi/play/ep(\d+)");
    let ss_id = grab(url, r"/bangumi/play/ss(\d+)");
    if !ep_id.is_empty() || !ss_id.is_empty() {
        return parse_bili_bangumi(url, &ep_id, &ss_id, cookie).await;
    }
    let bvid = grab(url, r"(BV[0-9A-Za-z]{10})");
    let aid = grab(&url.to_lowercase(), r"/video/av(\d+)");
    if bvid.is_empty() && aid.is_empty() {
        let r = http::get_text(url, UA_PC, "https://www.bilibili.com/", cookie, 20000).await;
        let b = unescape(&r.body);
        let bv = grab(&b, r"(BV[0-9A-Za-z]{10})");
        if !bv.is_empty() {
            return Box::pin(parse_bilibili(&format!("https://www.bilibili.com/video/{}", bv), cookie)).await;
        }
        let ep = grab(&b, r"/bangumi/play/ep(\d+)");
        let ss = grab(&b, r"/bangumi/play/ss(\d+)");
        if !ep.is_empty() || !ss.is_empty() {
            return Box::pin(parse_bili_bangumi(url, &ep, &ss, cookie)).await;
        }
        return Err(PErr::new("bilibili", "B站短链未能识别出视频编号"));
    }
    let mut idq = if !bvid.is_empty() { format!("bvid={}", bvid) } else { format!("aid={}", aid) };
    let reference = format!("https://www.bilibili.com/video/{}", if !bvid.is_empty() { bvid.clone() } else { format!("av{}", aid) });
    let view_url = format!("https://api.bilibili.com/x/web-interface/view?{}", idq);
    let vr = http::get_text(&view_url, UA_PC, &reference, cookie, 20000).await;
    if !vr.ok { return Err(PErr::new("bilibili", format!("B站视频信息读取失败 HTTP {}", vr.code))); }
    let vj: Value = serde_json::from_str(&vr.body).map_err(|_| PErr::new("bilibili", "B站视频信息格式异常"))?;
    if vj.get("code").and_then(|v| v.as_i64()).unwrap_or(-1) != 0 {
        return Err(PErr::new("bilibili", vj.get("message").and_then(|v| v.as_str()).unwrap_or("B站视频信息读取失败")));
    }
    let d = vj.get("data").cloned().unwrap_or_else(|| json!({}));
    let mut item = new_item("bilibili");
    item["referer"] = json!("https://www.bilibili.com/");
    let title = d.get("title").and_then(|v| v.as_str()).unwrap_or("B站视频").to_string();
    item["title"] = json!(title);
    item["author"] = json!(d.pointer("/owner/name").and_then(|v| v.as_str()).unwrap_or(""));
    item["cover"] = json!(d.get("pic").and_then(|v| v.as_str()).unwrap_or(""));
    item["durationSec"] = json!(d.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0));
    let mut cid = d.get("cid").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default();
    let p_idx = grab(url, r"[?&]p=(\d+)").parse::<usize>().unwrap_or(1).max(1);
    let pages = d.get("pages").and_then(|v| v.as_array()).cloned().unwrap_or_default();
    if pages.len() >= p_idx {
        if let Some(c) = pages[p_idx - 1].get("cid").and_then(|v| v.as_i64()) { cid = c.to_string(); }
    }
    if cid.is_empty() { return Err(PErr::new("bilibili", "B站视频未找到分P信息")); }
    if p_idx > 1 { item["title"] = json!(format!("{} P{}", d.get("title").and_then(|v| v.as_str()).unwrap_or("B站视频"), p_idx)); }

    // 合集 / 多 P
    let mut cols: Vec<Value> = Vec::new();
    let mut col_title = String::new();
    if let Some(season) = d.get("ugc_season") {
        if let Some(sections) = season.get("sections").and_then(|v| v.as_array()) {
            for sec in sections {
                if let Some(eps) = sec.get("episodes").and_then(|v| v.as_array()) {
                    for ep in eps {
                        let arc = ep.get("arc").cloned().unwrap_or_else(|| json!({}));
                        let epage = ep.get("page").cloned().unwrap_or_else(|| json!({}));
                        let eb = ep.get("bvid").and_then(|v| v.as_str())
                            .or_else(|| arc.get("bvid").and_then(|v| v.as_str())).unwrap_or("").to_string();
                        let ecn = ep.get("cid").and_then(|v| v.as_i64())
                            .or_else(|| epage.get("cid").and_then(|v| v.as_i64()))
                            .or_else(|| arc.get("cid").and_then(|v| v.as_i64())).unwrap_or(0);
                        let ean = ep.get("aid").and_then(|v| v.as_i64())
                            .or_else(|| arc.get("aid").and_then(|v| v.as_i64())).unwrap_or(0);
                        if ecn > 0 && (!eb.is_empty() || ean > 0) {
                            let et = ep.get("title").and_then(|v| v.as_str())
                                .or_else(|| arc.get("title").and_then(|v| v.as_str())).unwrap_or("").to_string();
                            let edur = arc.get("duration").and_then(|v| v.as_f64())
                                .or_else(|| ep.get("duration").and_then(|v| v.as_f64()))
                                .or_else(|| epage.get("duration").and_then(|v| v.as_f64())).unwrap_or(0.0);
                            let ecov = ep.get("cover").and_then(|v| v.as_str())
                                .or_else(|| arc.get("pic").and_then(|v| v.as_str())).unwrap_or("");
                            cols.push(json!({
                                "title": et, "bvid": eb, "cid": ecn.to_string(), "aid": if ean > 0 { ean.to_string() } else { "0".to_string() },
                                "page": 0, "durationSec": edur, "cover": ecov
                            }));
                        }
                    }
                }
            }
        }
        if let Some(st) = season.get("title").and_then(|v| v.as_str()) { col_title = st.to_string(); }
    }
    if cols.len() <= 1 && pages.len() > 1 {
        cols.clear();
        col_title = "多P视频".to_string();
        for (pi, pg) in pages.iter().enumerate() {
            let pcid = pg.get("cid").and_then(|v| v.as_i64()).unwrap_or(0);
            if pcid <= 0 { continue; }
            let ppage = pg.get("page").and_then(|v| v.as_i64()).unwrap_or((pi + 1) as i64);
            cols.push(json!({
                "title": pg.get("part").and_then(|v| v.as_str()).map(|s| s.to_string()).unwrap_or_else(|| format!("第 {} P", ppage)),
                "bvid": bvid, "cid": pcid.to_string(),
                "aid": d.get("aid").and_then(|v| v.as_i64()).map(|x| x.to_string()).unwrap_or_default(),
                "page": ppage, "durationSec": pg.get("duration").and_then(|v| v.as_f64()).unwrap_or(0.0),
                "cover": item["cover"].clone()
            }));
        }
    }

    let mut state = BiliState::default();
    let single = format!("https://api.bilibili.com/x/player/playurl?{}&cid={}&qn=112&fnval=1&fnver=0&fourk=1&try_look=1", idq, cid);
    if let Some(pj) = bili_play_data("", &single, &reference, cookie).await {
        if let Some(pd) = pj.get("data") { bili_collect_play_data(pd, &mut state); }
    }
    let dash_url = format!("https://api.bilibili.com/x/player/playurl?{}&cid={}&qn=127&fnval=4048&fnver=0&fourk=1&try_look=1", idq, cid);
    if let Some(pj) = bili_play_data("", &dash_url, &reference, cookie).await {
        if let Some(pd) = pj.get("data") { bili_collect_play_data(pd, &mut state); }
    }
    let meta = json!({
        "bvid": bvid, "t": item["title"], "dur": item["durationSec"],
        "author": item["author"], "cover": item["cover"]
    });
    let built = bili_item_from_state(state, &meta);
    match built {
        Some(b) => {
            let mut variants = b["variants"].clone();
            if let Some(arr) = variants.as_array_mut() {
                let heights: Vec<i64> = arr.iter().filter_map(|v| v.get("height").and_then(|x| x.as_i64())).collect();
                let top = heights.into_iter().max().unwrap_or(0);
                if top > 0 && top < 1080 {
                    item["hint"] = json!(if !cookie.trim().is_empty() {
                        format!("当前 B 站登录态可能已失效，最高仅 {}P。请在「我的」重新登录 B 站账号后解锁 1080P 及以上画质。", top)
                    } else {
                        format!("当前未登录 B 站账号，最高仅 {}P（匿名上限）。登录后可解锁 1080P 及以上画质。", top)
                    });
                }
            }
            item["variants"] = variants;
            item["videoUrl"] = b["videoUrl"].clone();
            item["audioUrl"] = b["audioUrl"].clone();
            item["noWatermark"] = json!(true);
        }
        None => {
            return Err(PErr::new("bilibili", "B站视频未获取到可播放地址（可能需要登录 Cookie 或为付费内容）"));
        }
    }
    if cols.len() > 1 {
        item["collection"] = json!(cols);
        item["collectionTitle"] = json!(if col_title.is_empty() { "合集".to_string() } else { col_title });
    }
    let _ = &mut idq;
    Ok(item)
}


#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bili_quality_names_and_heights() {
        assert_eq!(bili_q_name(127), "8K");
        assert_eq!(bili_q_name(120), "4K");
        assert_eq!(bili_q_name(112), "1080P+");
        assert_eq!(bili_q_name(80), "1080P");
        assert_eq!(bili_q_name(64), "720P");
        assert_eq!(bili_height_of_q(80), 1080);
        assert_eq!(bili_height_of_q(64), 720);
    }

    #[test]
    fn bili_rank_urls_prefers_non_mcdn_bilivideo() {
        let urls = vec![
            "https://xy1x.mcdn.bilivideo.com/v.m4s".to_string(),
            "https://upos-sz-mirrorcos.bilivideo.com/v.m4s".to_string(),
            "https://upos-sz-mirrorali.bilivideo.com/v.m4s".to_string(),
            "https://upos-sz-mirrorcos.bilivideo.com/v.m4s".to_string(),
        ];
        let ranked = bili_rank_urls(urls);
        assert_eq!(ranked.len(), 3);
        assert_eq!(ranked[0], "https://upos-sz-mirrorcos.bilivideo.com/v.m4s");
        assert_eq!(ranked[1], "https://upos-sz-mirrorali.bilivideo.com/v.m4s");
        assert_eq!(ranked[2], "https://xy1x.mcdn.bilivideo.com/v.m4s");
    }

    #[test]
    fn bili_collect_and_item_build_from_dash_fixture() {
        let d = json!({
            "dash": {
                "audio": [
                    {"baseUrl": "https://xy1x.mcdn.bilivideo.com/a-low.m4s", "bandwidth": 64000},
                    {"baseUrl": "https://xy1x.mcdn.bilivideo.com/a-high.m4s", "bandwidth": 192000,
                     "backupUrl": ["https://upos-sz-mirrorali.bilivideo.com/a-high-bak.m4s"]}
                ],
                "video": [
                    {"id": 64, "width": 1280, "height": 720, "bandwidth": 1500000, "codecid": 12,
                     "baseUrl": "https://xy1x.mcdn.bilivideo.com/v-720.m4s"},
                    {"id": 80, "width": 1920, "height": 1080, "bandwidth": 3000000, "codecid": 12,
                     "baseUrl": "https://xy1x.mcdn.bilivideo.com/v-1080-hevc.m4s"},
                    {"id": 80, "width": 1920, "height": 1080, "bandwidth": 3500000, "codecid": 7,
                     "baseUrl": "https://xy1x.mcdn.bilivideo.com/v-1080-avc.m4s",
                     "backupUrl": ["https://upos-sz-mirrorali.bilivideo.com/v-1080-avc-bak.m4s"]},
                    {"id": 80, "width": 1920, "height": 1080, "bandwidth": 9999999, "codecid": 13,
                     "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/v-avatar.m4s"}
                ]
            }
        });
        let mut st = BiliState { variants: Vec::new(), audio: None };
        bili_collect_play_data(&d, &mut st);
        assert_eq!(st.variants.len(), 2);
        let (aud, bw) = st.audio.as_ref().expect("audio stream");
        assert!((bw - 192000.0).abs() < 1.0);
        assert_eq!(aud[0], "https://upos-sz-mirrorali.bilivideo.com/a-high-bak.m4s");
        assert_eq!(aud[1], "https://xy1x.mcdn.bilivideo.com/a-high.m4s");

        let meta = json!({"t": "B站离线样本", "dur": 61.0, "author": "UP主", "cover": "https://p.example.com/b.jpg"});
        let item = bili_item_from_state(st, &meta).expect("item");
        assert_eq!(item["platform"], "bilibili");
        assert_eq!(item["title"], "B站离线样本");
        assert_eq!(item["author"], "UP主");
        let vars = item["variants"].as_array().unwrap();
        assert_eq!(vars.len(), 2);
        assert_eq!(vars[0]["height"], 1080);
        let lb0 = vars[0]["label"].as_str().unwrap();
        assert!(lb0.starts_with("1080P") && lb0.contains("1920×1080") && lb0.contains("H.264") && lb0.contains("音画分离"), "label={lb0}");
        assert_eq!(vars[0]["url"], "https://upos-sz-mirrorali.bilivideo.com/v-1080-avc-bak.m4s");
        assert_eq!(vars[0]["backups"][0], "https://xy1x.mcdn.bilivideo.com/v-1080-avc.m4s");
        assert_eq!(vars[0]["audioUrl"], "https://upos-sz-mirrorali.bilivideo.com/a-high-bak.m4s");
        assert!(vars[1]["label"].as_str().unwrap().contains("720P"));
        assert_eq!(item["videoUrl"], vars[0]["url"]);
        assert_eq!(item["audioUrl"], "https://upos-sz-mirrorali.bilivideo.com/a-high-bak.m4s");
    }

    #[test]
    fn bili_item_from_state_returns_none_when_empty() {
        let st = BiliState { variants: Vec::new(), audio: None };
        assert!(bili_item_from_state(st, &json!({})).is_none());
    }
}
