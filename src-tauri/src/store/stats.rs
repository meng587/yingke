use serde_json::{json, Value};

use super::naming::local_hhmm;
use super::{now_ms, Store};

impl Store {
    pub fn parse_stats(&self) -> Value {
        self.root.get("parseStats").cloned().unwrap_or_else(|| json!([]))
    }

    pub fn parse_diag(&self) -> Value {
        self.root.get("parseDiag").cloned().unwrap_or_else(|| json!([]))
    }
    /// 记录一次解析通道尝试：写入策略评分（成功 +2 上限 8，失败 -1 下限 -4）并追加诊断记录（最近 30 条）

    pub fn record_parse(&mut self, platform: &str, strategy: &str, ok: bool, ms: i64, err: &str, link: &str) {
        let platform = if platform.trim().is_empty() { "generic" } else { platform.trim() };
        let strategy = if strategy.trim().is_empty() { "native" } else { strategy.trim() };
        let mut list: Vec<Value> = self.parse_stats().as_array().cloned().unwrap_or_default();
        let pos = list.iter().position(|x| {
            x.get("platform").and_then(|v| v.as_str()) == Some(platform)
                && x.get("strategy").and_then(|v| v.as_str()) == Some(strategy)
        });
        let mut item = match pos {
            Some(i) => list[i].clone(),
            None => json!({ "platform": platform, "strategy": strategy, "ok": 0, "fail": 0, "score": 0, "msSum": 0, "msCount": 0 }),
        };
        let ok_n = item.get("ok").and_then(|v| v.as_i64()).unwrap_or(0);
        let fail_n = item.get("fail").and_then(|v| v.as_i64()).unwrap_or(0);
        let score = item.get("score").and_then(|v| v.as_i64()).unwrap_or(0);
        let ms_sum = item.get("msSum").and_then(|v| v.as_i64()).unwrap_or(0);
        let ms_cnt = item.get("msCount").and_then(|v| v.as_i64()).unwrap_or(0);
        if ok {
            item["ok"] = json!(ok_n + 1);
            item["score"] = json!((score + 2).min(8));
            if ms > 0 {
                item["msSum"] = json!(ms_sum + ms);
                item["msCount"] = json!(ms_cnt + 1);
            }
        } else {
            item["fail"] = json!(fail_n + 1);
            item["score"] = json!((score - 1).max(-4));
        }
        match pos {
            Some(i) => list[i] = item,
            None => list.push(item),
        }
        self.root["parseStats"] = json!(list);

        // 诊断记录
        let host = {
            let s = link.trim();
            let rest = match s.find("://") { Some(i) => &s[i + 3..], None => s };
            let h = rest.split('/').next().unwrap_or("").split('?').next().unwrap_or("");
            h.chars().take(40).collect::<String>()
        };
        let msg: String = err.chars().take(120).collect();
        let entry = json!({
            "at": now_ms(), "platform": platform, "strategy": strategy, "ok": ok,
            "ms": ms.max(0), "err": if ok { "" } else { msg.as_str() }, "host": host
        });
        let mut diag: Vec<Value> = self.parse_diag().as_array().cloned().unwrap_or_default();
        diag.push(entry);
        if diag.len() > 30 { let cut = diag.len() - 30; diag.drain(0..cut); }
        self.root["parseDiag"] = json!(diag);
        self.save_touch();
    }

    pub fn parse_diag_lines(&self, max: usize) -> Vec<String> {
        let arr = self.parse_diag();
        let list = arr.as_array().cloned().unwrap_or_default();
        let n = list.len();
        let start = if n > max { n - max } else { 0 };
        let mut out = Vec::new();
        for e in list[start..].iter().rev() {
            let at = e.get("at").and_then(|v| v.as_i64()).unwrap_or(0);
            let (hh, mm) = local_hhmm(at);
            let platform = e.get("platform").and_then(|v| v.as_str()).unwrap_or("");
            let strategy = e.get("strategy").and_then(|v| v.as_str()).unwrap_or("");
            let ok = e.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
            let ms = e.get("ms").and_then(|v| v.as_i64()).unwrap_or(0);
            let host = e.get("host").and_then(|v| v.as_str()).unwrap_or("");
            let err = e.get("err").and_then(|v| v.as_str()).unwrap_or("");
            let mut ln = format!("{}:{} {}/{} {} {}ms", hh, mm, platform, strategy, if ok { "成功" } else { "失败" }, ms);
            if !host.is_empty() { ln.push(' '); ln.push_str(host); }
            if !ok && !err.is_empty() { ln.push_str(" · "); ln.push_str(err); }
            out.push(ln);
        }
        out
    }

    /// 解析自动优化面板：总尝试次数、摘要与各平台明细

    pub fn parse_stats_panel(&self) -> Value {
        let list = self.parse_stats().as_array().cloned().unwrap_or_default();
        let mut total = 0i64;
        for x in &list {
            total += x.get("ok").and_then(|v| v.as_i64()).unwrap_or(0) + x.get("fail").and_then(|v| v.as_i64()).unwrap_or(0);
        }
        let keys = ["douyin", "xhs", "kuaishou", "weibo", "xigua", "bilibili", "youtube", "toutiao", "twitter", "tumblr", "csdn", "acfun", "hongguo", "wenku", "doc88", "direct", "generic"];
        let names = ["抖音", "小红书", "快手", "微博", "西瓜", "B站", "YouTube", "头条", "推特", "Tumblr", "CSDN", "AcFun", "红果短剧", "百度文库", "道客巴巴", "视频直链", "通用网页"];
        let label = |st: &str| -> String {
            match st {
                "custom" => "自建接口", "native" => "内置接口", "detail" => "详情接口", "page" => "页面取数", "web" => "浏览器兜底", _ => st,
            }.to_string()
        };
        let fmt_one = |st: &Value| -> String {
            let s = st.get("strategy").and_then(|v| v.as_str()).unwrap_or("");
            let mut one = format!("{} 成{}/败{}", label(s),
                st.get("ok").and_then(|v| v.as_i64()).unwrap_or(0),
                st.get("fail").and_then(|v| v.as_i64()).unwrap_or(0));
            let cnt = st.get("msCount").and_then(|v| v.as_i64()).unwrap_or(0);
            let sum = st.get("msSum").and_then(|v| v.as_i64()).unwrap_or(0);
            if cnt > 0 {
                let sec = (sum as f64 / cnt as f64 / 100.0).round() / 10.0;
                one.push_str(&format!(" {}s", sec));
            }
            one
        };
        let mut lines: Vec<String> = Vec::new();
        for (i, k) in keys.iter().enumerate() {
            let parts: Vec<String> = list.iter().filter(|x| x.get("platform").and_then(|v| v.as_str()) == Some(*k)).map(&fmt_one).collect();
            if !parts.is_empty() { lines.push(format!("{}：{}", names[i], parts.join(" · "))); }
        }
        let mut seen: Vec<String> = keys.iter().map(|s| s.to_string()).collect();
        for x in &list {
            let pf = x.get("platform").and_then(|v| v.as_str()).unwrap_or("").to_string();
            if pf.is_empty() || seen.contains(&pf) { continue; }
            seen.push(pf.clone());
            let parts: Vec<String> = list.iter().filter(|y| y.get("platform").and_then(|v| v.as_str()) == Some(pf.as_str())).map(&fmt_one).collect();
            if !parts.is_empty() { lines.push(format!("{}：{}", crate::parse::platform_label(&pf), parts.join(" · "))); }
        }
        json!({
            "total": total,
            "detail": lines.join("\n"),
            "diag": self.parse_diag_lines(30),
            "summary": if total > 0 { format!("已记录 {} 次解析，自动按成功率调整尝试顺序", total) } else { "暂无记录，解析时自动学习".to_string() }
        })
    }

    pub fn reset_parse_stats(&mut self) {
        self.root["parseStats"] = json!([]);
        self.root["parseDiag"] = json!([]);
        self.save_touch();
    }
}
