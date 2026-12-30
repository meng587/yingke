// 链接解析、解析统计/诊断、登录窗口与规则库。
use serde::Deserialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, State};

use crate::ipc::validate;
use crate::{http, parse, parse_with_fallback, rules, store::now_ms};
use crate::AppState;

#[tauri::command]
pub async fn ipc_parse_run(
    app: AppHandle,
    state: State<'_, AppState>,
    text: String,
) -> Result<Value, String> {
    let settings = state.store.lock().unwrap_or_else(|e| e.into_inner()).settings();
    let data_dir = state.store.lock().unwrap_or_else(|e| e.into_inner()).data_dir.clone();
    let t0 = now_ms();
    let guess_link = parse::first_url(&text);
    let guess_pf = parse::detect_platform(&guess_link);
    let base_strategy = if matches!(guess_pf.as_str(), "douyin" | "xhs" | "kuaishou" | "bilibili" | "wenku") {
        "native"
    } else {
        "page"
    };
    let (outcome, fallback_used) = parse_with_fallback(&app, &text, &settings, &data_dir).await;
    let strategy = if fallback_used.is_empty() { base_strategy } else { fallback_used };
    match outcome {
        Ok(item) => {
            let link = item
                .get("sourceUrl")
                .and_then(|v| v.as_str())
                .map(|s| s.to_string())
                .filter(|s| !s.is_empty())
                .unwrap_or_else(|| parse::first_url(&text));
            let ms = (now_ms() - t0) as i64;
            {
                let pf = item.get("platform").and_then(|v| v.as_str()).unwrap_or(&guess_pf);
                let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
                st.record_parse(pf, strategy, true, ms, "", &link);
                if !link.is_empty() {
                    st.add_history(&link);
                }
            }
            let _ = app.emit("parse:tip", json!({ "stage": "done" }));
            Ok(json!({ "ok": true, "item": item }))
        }
        Err(e) => {
            let platform = e.platform.clone();
            let category = parse::classify_error(&e.raw);
            let has_cookie = parse::has_cookie(&platform, &settings);
            let can_login = parse::can_login(&platform);
            {
                let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
                st.record_parse(&platform, strategy, false, (now_ms() - t0) as i64, &e.raw, &guess_link);
            }
            let mut msg = e.msg.clone();
            if has_cookie
                && (category == "需要登录" || category == "风控验证")
                && !msg.contains("Cookie 可能已失效")
            {
                msg.push_str(" 已填写的登录 Cookie 可能已失效，可在「我的」重新登录对应平台后再试。");
            }
            let _ = app.emit("parse:tip", json!({ "stage": "done" }));
            Ok(json!({
                "ok": false,
                "error": msg,
                "raw": e.raw,
                "platform": platform,
                "category": category,
                "hasCookie": has_cookie,
                "canLogin": can_login
            }))
        }
    }
}

#[tauri::command]
pub async fn ipc_parse_stats(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(st.parse_stats_panel())
}

#[tauri::command]
pub async fn ipc_parse_diag(state: State<'_, AppState>) -> Result<Value, String> {
    let st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    Ok(json!(st.parse_diag_lines(30)))
}

#[tauri::command]
pub async fn ipc_parse_reset_stats(state: State<'_, AppState>) -> Result<Value, String> {
    let mut st = state.store.lock().unwrap_or_else(|e| e.into_inner());
    st.reset_parse_stats();
    Ok(json!(true))
}

#[derive(Debug, Deserialize, Default)]
#[serde(default)]
pub struct ProbeUrlOpts {
    pub url: String,
    pub referer: String,
    pub cookie: String,
}

#[tauri::command]
pub async fn ipc_parse_probe_url(opts: ProbeUrlOpts) -> Result<Value, String> {
    let url = validate::http_url(&opts.url)?;
    Ok(parse::probe_url_meta(&url, opts.referer.trim(), http::UA_PC, &opts.cookie).await)
}

#[tauri::command]
pub async fn ipc_auth_login(app: AppHandle, platform: String) -> Result<Value, String> {
    Ok(crate::run_login_window(&app, &platform).await)
}

#[tauri::command]
pub async fn ipc_rules_status(app: AppHandle) -> Result<Value, String> {
    Ok(rules::status(&app))
}

#[tauri::command]
pub async fn ipc_rules_check(app: AppHandle) -> Result<Value, String> {
    Ok(rules::check(&app).await)
}
