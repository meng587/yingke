// 映刻 · Tauri 2（Rust）桌面端入口
// 前端继续复用 renderer/ 下的现有页面，由 tauri-bridge.js 把 window.api 映射到本进程按领域拆分的 IPC 命令。
mod autoclean;
mod download;
mod ffmpeg;
mod hls;
mod http;
mod ipc;
mod media;
mod parse;
mod rules;
mod store;
mod update;
mod webparse;

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use ffmpeg::Jobs;
use serde_json::{json, Value};
use store::Store;
use tauri::{AppHandle, Emitter, LogicalSize, Manager, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindow, WebviewWindowBuilder};

pub struct AppState {
    pub store: Mutex<Store>,
    pub jobs: Jobs,
    pub downloads: download::Downloads,
    pub rules: rules::RulesState,
}


/// 解析主入口：原生/通用页面解析失败或拿不到媒体时，走隐藏浏览器（真 WebView 渲染）兜底
async fn parse_with_fallback(app: &AppHandle, text: &str, settings: &Value, data_dir: &Path) -> (Result<Value, parse::PErr>, &'static str) {
    let first = parse::parse_url(text, settings, data_dir).await;
    match first {
        Ok(item) if parse::has_media_pub(&item) => (Ok(item), ""),
        other => {
            let link = parse::first_url(text);
            let pf = parse::detect_platform(&link);
            if (link.starts_with("http://") || link.starts_with("https://")) && pf != "direct" {
                if let Some(rendered) = webparse::fetch_rendered(app, &link, &pf).await {
                    let html = rendered.get("html").and_then(|v| v.as_str()).unwrap_or("");
                    if html.len() > 200 {
                        let extra: Vec<String> = rendered.get("urls").and_then(|v| v.as_array())
                            .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
                            .unwrap_or_default();
                        let cookie = parse::cookie_for_platform(&pf, settings);
                        if let Ok(it) = parse::parse_rendered(&link, &pf, html, data_dir, &extra, &cookie).await {
                            if parse::has_media_pub(&it) {
                                return (Ok(it), "web");
                            }
                        }
                    }
                }
            }
            (other, "")
        }
    }
}

fn reveal_in_folder(path: &str) -> bool {
    let p = Path::new(path);
    if !p.exists() { return false; }
    #[cfg(target_os = "macos")]
    {
        return std::process::Command::new("open").args(["-R", path]).status().map(|s| s.success()).unwrap_or(false);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        let _ = std::process::Command::new("explorer")
            .arg(format!("/select,{}", path))
            .creation_flags(0x08000000)
            .spawn();
        return true;
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let parent = p.parent().map(|x| x.to_string_lossy().to_string()).unwrap_or_default();
        return std::process::Command::new("xdg-open").arg(parent).status().map(|s| s.success()).unwrap_or(false);
    }
}

fn open_path(path: &str) -> String {
    #[cfg(target_os = "macos")]
    {
        match std::process::Command::new("open").arg(path).status() {
            Ok(s) if s.success() => return String::new(),
            Ok(_) => return "打开失败".into(),
            Err(e) => return e.to_string(),
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        match std::process::Command::new("explorer").arg(path).creation_flags(0x08000000).spawn() {
            Ok(_) => return String::new(),
            Err(e) => return e.to_string(),
        }
    }
    #[cfg(all(unix, not(target_os = "macos")))]
    {
        match std::process::Command::new("xdg-open").arg(path).spawn() {
            Ok(_) => return String::new(),
            Err(e) => return e.to_string(),
        }
    }
}

fn platform_name() -> &'static str {
    if cfg!(target_os = "macos") { "darwin" }
    else if cfg!(windows) { "win32" }
    else { "linux" }
}

fn file_path_to_string(fp: tauri_plugin_dialog::FilePath) -> Option<String> {
    fp.into_path().ok().map(|p| p.to_string_lossy().to_string())
}

fn login_cfg(platform: &str) -> Option<(&'static str, &'static str, &'static str, &'static str)> {
    // (登录地址, cookie 域名后缀, settings 字段, 平台名)
    match platform {
        "bilibili" => Some(("https://passport.bilibili.com/login", "bilibili.com", "cookieBilibili", "B站")),
        "douyin" => Some(("https://www.douyin.com/", "douyin.com", "cookieDouyin", "抖音")),
        "xhs" => Some(("https://www.xiaohongshu.com/", "xiaohongshu.com", "cookieXhs", "小红书")),
        "kuaishou" => Some(("https://www.kuaishou.com/", "kuaishou.com", "cookieKuaishou", "快手")),
        "weibo" => Some(("https://m.weibo.cn/", "weibo.cn", "cookieWeibo", "微博")),
        "xigua" => Some(("https://www.ixigua.com/", "ixigua.com", "cookieXigua", "西瓜视频")),
        "youtube" => Some(("https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fwww.youtube.com%2F", "youtube.com", "cookieYoutube", "YouTube")),
        "wenku" => Some(("https://wenku.baidu.com/", "baidu.com", "cookieBaidu", "百度文库")),
        _ => None,
    }
}

fn cookie_domain_match(cookie_domain: &str, want: &str) -> bool {
    let d = cookie_domain.trim_start_matches('.').to_lowercase();
    let w = want.trim_start_matches('.').to_lowercase();
    if d.is_empty() { return false; }
    d == w || d.ends_with(&format!(".{}", w))
}

fn collect_cookie_header(list: Vec<tauri::webview::Cookie<'static>>, domain: &str) -> Result<String, String> {
    let mut parts: Vec<String> = Vec::new();
    let mut seen: Vec<String> = Vec::new();
    for c in list {
        let cd = c.domain().unwrap_or("");
        if !cookie_domain_match(cd, domain) { continue; }
        let name = c.name().to_string();
        if name.is_empty() || seen.contains(&name) { continue; }
        seen.push(name.clone());
        parts.push(format!("{}={}", name, c.value()));
    }
    if parts.is_empty() {
        return Err("未获取到登录 Cookie，请登录成功后再关闭窗口".into());
    }
    Ok(parts.join("; "))
}

/// 打开平台官方登录页的 Tauri 窗口；用户关闭窗口时读取该 webview 中对应域名的 Cookie。
async fn run_login_window(app: &AppHandle, platform: &str) -> Value {
    let Some((url_s, domain, key, zh)) = login_cfg(platform) else {
        return json!({ "ok": false, "error": "不支持该平台" });
    };
    let label = format!("login-{}", platform);
    if let Some(old) = app.get_webview_window(&label) {
        let _ = old.destroy();
    }
    let url = match tauri::Url::parse(url_s) {
        Ok(u) => u,
        Err(e) => return json!({ "ok": false, "error": format!("登录地址无效: {}", e) }),
    };
    let (tx, rx) = std::sync::mpsc::channel::<Result<String, String>>();
    let win = match WebviewWindowBuilder::new(app, &label, WebviewUrl::External(url))
        .title(format!("映刻 · {}登录", zh))
        .inner_size(1080.0, 760.0)
        .center()
        .resizable(true)
        .user_agent(http::UA_PC)
        .build()
    {
        Ok(w) => w,
        Err(e) => return json!({ "ok": false, "error": format!("打开登录窗口失败: {}", e) }),
    };
    let tx_slot: Arc<Mutex<Option<std::sync::mpsc::Sender<Result<String, String>>>>> = Arc::new(Mutex::new(Some(tx)));
    let win_c = win.clone();
    win.on_window_event(move |ev| {
        if let tauri::WindowEvent::CloseRequested { api, .. } = ev {
            api.prevent_close();
            let taken = tx_slot.lock().ok().and_then(|mut g| g.take());
            if let Some(tx) = taken {
                let w = win_c.clone();
                let dom = domain.to_string();
                tauri::async_runtime::spawn(async move {
                    let w2 = w.clone();
                    let res = tauri::async_runtime::spawn_blocking(move || {
                        let list = w2.cookies().map_err(|e| format!("读取 Cookie 失败: {}", e))?;
                        collect_cookie_header(list, &dom)
                    }).await.unwrap_or_else(|e| Err(format!("读取 Cookie 失败: {}", e)));
                    let _ = w.destroy();
                    let _ = tx.send(res);
                });
            }
        }
    });
    // 等待窗口关闭或超时（不阻塞界面线程）
    let res = tauri::async_runtime::spawn_blocking(move || {
        rx.recv_timeout(Duration::from_secs(300)).unwrap_or_else(|_| Err("登录超时，请重新打开登录窗口".into()))
    }).await.unwrap_or_else(|e| Err(e.to_string()));
    match res {
        Ok(ck) if ck.len() >= 4 => {
            let patch = json!({ key: ck });
            {
                let st = app.state::<AppState>();
                let mut g = st.inner().store.lock().unwrap();
                g.set_settings(&patch);
            }
            json!({ "ok": true, "cookie": ck })
        }
        Ok(_) => json!({ "ok": false, "error": "未获取到有效 Cookie，请登录成功后再关闭窗口" }),
        Err(msg) => {
            // 超时：关闭仍在打开的登录窗口
            if let Some(w) = app.get_webview_window(&label) { let _ = w.destroy(); }
            json!({ "ok": false, "error": msg })
        }
    }
}

fn ver_parts(v: &str) -> Vec<i64> {
    v.trim().trim_start_matches('v').trim_start_matches('V')
        .split(|c: char| !c.is_ascii_digit()).filter(|x| !x.is_empty())
        .filter_map(|x| x.parse::<i64>().ok()).collect()
}

fn ver_cmp(a: &str, b: &str) -> i32 {
    let (a, b) = (ver_parts(a), ver_parts(b));
    for i in 0..3 {
        let x = *a.get(i).unwrap_or(&0);
        let y = *b.get(i).unwrap_or(&0);
        if x > y { return 1; }
        if x < y { return -1; }
    }
    0
}

async fn check_update(app: &AppHandle) -> Value {
    let current = app.package_info().version.to_string();
    let sources = [
        ("AtomGit", "https://api.atomgit.com/api/v5/repos/ZhangMC666/yingke/raw/latest.json?ref=main"),
        ("GitHub", "https://raw.githubusercontent.com/meng587/yingke/main/latest.json"),
    ];
    let mut errors: Vec<String> = Vec::new();
    let mut manifest: Option<Value> = None;
    let mut source = "";
    for (name, url) in sources {
        let r = http::get_text(url, "yingke-updater/1.0", "", "", 8000).await;
        if !r.ok || !r.body.trim_start().starts_with('{') {
            errors.push(format!("{}: HTTP {}", name, if r.code == 0 { "err".to_string() } else { r.code.to_string() }));
            continue;
        }
        match serde_json::from_str::<Value>(&r.body) {
            Ok(v) if v.get("version").and_then(|x| x.as_str()).map(|s| !s.is_empty()).unwrap_or(false)
                && v.get("assets").map(|x| x.is_object()).unwrap_or(false) => {
                manifest = Some(v);
                source = name;
                break;
            }
            Ok(_) => errors.push(format!("{}: 更新清单格式无效", name)),
            Err(e) => errors.push(format!("{}: {}", name, e)),
        }
    }
    let Some(m) = manifest else {
        return json!({ "ok": false, "error": format!("无法获取更新信息（{}）", errors.join("；")), "currentVersion": current });
    };
    let latest = m.get("version").and_then(|v| v.as_str()).unwrap_or("0").to_string();
    let min_ver = m.get("minVersion").or_else(|| m.get("min_version")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let notes = m.get("notes").or_else(|| m.get("body")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let platform = if cfg!(target_os = "macos") { "darwin" } else if cfg!(windows) { "win32" } else { "linux" };
    let arch = if cfg!(target_arch = "aarch64") { "arm64" } else if cfg!(target_arch = "x86_64") { "x64" } else { "other" };
    let asset = m.get("assets").and_then(|a| {
        if let Some(obj) = a.as_object() {
            obj.get(&format!("{}-{}", platform, arch)).or_else(|| obj.get(platform)).cloned()
        } else if let Some(arr) = a.as_array() {
            arr.iter().find(|x| {
                x.get("platform").and_then(|v| v.as_str()).map(|p| p == platform).unwrap_or(true)
                    && x.get("arch").and_then(|v| v.as_str()).map(|p| p == arch).unwrap_or(true)
            }).cloned()
        } else { None }
    });
    let has_update = ver_cmp(&latest, &current) > 0;
    let required = !min_ver.is_empty() && ver_cmp(&current, &min_ver) < 0;
    let mut out = json!({
        "ok": true, "current": current, "currentVersion": current, "latest": latest,
        "minVersion": min_ver, "required": required, "hasUpdate": has_update || required,
        "notes": notes, "source": source, "asset": asset
    });
    if (has_update || required) && out.get("asset").map(|a| a.is_null()).unwrap_or(true) {
        out["ok"] = json!(false);
        out["error"] = json!(format!("新版本暂未提供适配当前系统的安装包（{}-{}）", platform, arch));
    }
    out
}


fn setup_chinese_menu(app: &tauri::AppHandle) -> tauri::Result<()> {
    use tauri::menu::{Menu, MenuItem, PredefinedMenuItem as P, Submenu};

    let open_video = MenuItem::with_id(app, "file.openVideo", "打开本地视频剪辑…", true, Some("CmdOrCtrl+O"))?;
    let open_dl = MenuItem::with_id(app, "file.openDownloads", "打开下载目录", true, None::<&str>)?;
    let open_out = MenuItem::with_id(app, "file.openOutputs", "打开输出目录", true, None::<&str>)?;
    let check_update = MenuItem::with_id(app, "help.checkUpdate", "检查更新…", true, None::<&str>)?;
    let check_rules = MenuItem::with_id(app, "help.checkRules", "更新解析规则", true, None::<&str>)?;
    let help_about = MenuItem::with_id(app, "help.about", "关于映刻", true, None::<&str>)?;
    let page_parse = MenuItem::with_id(app, "page.parse", "解析下载", true, Some("CmdOrCtrl+1"))?;
    let page_tasks = MenuItem::with_id(app, "page.tasks", "下载任务", true, Some("CmdOrCtrl+2"))?;
    let page_tools = MenuItem::with_id(app, "page.tools", "影音工具", true, Some("CmdOrCtrl+3"))?;
    let page_mine = MenuItem::with_id(app, "page.mine", "我的", true, Some("CmdOrCtrl+4"))?;
    let fullscreen = MenuItem::with_id(app, "view.fullscreen", "切换全屏", true, Some("F11"))?;

    #[cfg(target_os = "macos")]
    let app_settings = MenuItem::with_id(app, "app.settings", "设置…", true, Some("CmdOrCtrl+,"))?;

    #[cfg(target_os = "macos")]
    let app_menu = Submenu::with_items(app, "映刻", true, &[
        &P::about(app, Some("关于映刻"), None)?,
        &P::separator(app)?,
        &app_settings,
        &P::separator(app)?,
        &P::hide(app, Some("隐藏映刻"))?,
        &P::hide_others(app, Some("隐藏其他"))?,
        &P::show_all(app, Some("全部显示"))?,
        &P::separator(app)?,
        &P::quit(app, Some("退出映刻"))?,
    ])?;

    #[cfg(target_os = "macos")]
    let file_menu = Submenu::with_items(app, "文件", true, &[
        &open_video,
        &P::separator(app)?,
        &open_dl,
        &open_out,
        &P::separator(app)?,
        &P::close_window(app, Some("关闭窗口"))?,
    ])?;
    #[cfg(not(target_os = "macos"))]
    let file_menu = Submenu::with_items(app, "文件", true, &[
        &open_video,
        &P::separator(app)?,
        &open_dl,
        &open_out,
        &P::separator(app)?,
        &P::quit(app, Some("退出映刻"))?,
    ])?;

    let edit_menu = Submenu::with_items(app, "编辑", true, &[
        &P::undo(app, Some("撤销"))?,
        &P::redo(app, Some("重做"))?,
        &P::separator(app)?,
        &P::cut(app, Some("剪切"))?,
        &P::copy(app, Some("复制"))?,
        &P::paste(app, Some("粘贴"))?,
        &P::select_all(app, Some("全选"))?,
    ])?;

    let view_menu = Submenu::with_items(app, "显示", true, &[
        &page_parse,
        &page_tasks,
        &page_tools,
        &page_mine,
        &P::separator(app)?,
        &fullscreen,
    ])?;

    #[cfg(target_os = "macos")]
    let window_menu = Submenu::with_items(app, "窗口", true, &[
        &P::minimize(app, Some("最小化"))?,
        &P::maximize(app, Some("缩放"))?,
    ])?;

    #[cfg(target_os = "macos")]
    let help_menu = Submenu::with_items(app, "帮助", true, &[
        &check_update,
        &check_rules,
    ])?;
    #[cfg(not(target_os = "macos"))]
    let help_menu = Submenu::with_items(app, "帮助", true, &[
        &check_update,
        &check_rules,
        &P::separator(app)?,
        &help_about,
    ])?;

    #[cfg(target_os = "macos")]
    let menu = Menu::with_items(app, &[&app_menu, &file_menu, &edit_menu, &view_menu, &window_menu, &help_menu])?;
    #[cfg(not(target_os = "macos"))]
    let menu = Menu::with_items(app, &[&file_menu, &edit_menu, &view_menu, &help_menu])?;
    app.set_menu(menu)?;
    Ok(())
}

#[derive(Clone, Copy)]
struct WorkArea { x: i32, y: i32, w: u32, h: u32, scale: f64 }

fn monitor_work_area(m: &tauri::Monitor) -> WorkArea {
    let wa = m.work_area();
    WorkArea { x: wa.position.x, y: wa.position.y, w: wa.size.width, h: wa.size.height, scale: m.scale_factor() }
}

fn available_work_areas(win: &WebviewWindow) -> Vec<WorkArea> {
    let mut out: Vec<WorkArea> = win.available_monitors().unwrap_or_default().iter()
        .map(monitor_work_area)
        .filter(|a| a.w > 0 && a.h > 0)
        .collect();
    if out.is_empty() {
        if let Ok(Some(m)) = win.primary_monitor() {
            let a = monitor_work_area(&m);
            if a.w > 0 && a.h > 0 { out.push(a); }
        }
    }
    out
}

fn overlap_area(a: (i32, i32, u32, u32), b: (i32, i32, u32, u32)) -> u64 {
    let ax2 = a.0 as i64 + a.2 as i64;
    let ay2 = a.1 as i64 + a.3 as i64;
    let bx2 = b.0 as i64 + b.2 as i64;
    let by2 = b.1 as i64 + b.3 as i64;
    let ox = (ax2.min(bx2) - (a.0 as i64).max(b.0 as i64)).max(0) as u64;
    let oy = (ay2.min(by2) - (a.1 as i64).max(b.1 as i64)).max(0) as u64;
    ox * oy
}

/// 恢复上次窗口位置尺寸；首次启动或记录失效时按当前显示器工作区自动适配并居中
fn restore_or_fit_window(win: &WebviewWindow, saved: &Value) {
    let areas = available_work_areas(win);
    if areas.is_empty() { return; }
    let sw = saved.get("w").and_then(|v| v.as_u64()).unwrap_or(0);
    let sh = saved.get("h").and_then(|v| v.as_u64()).unwrap_or(0);
    if sw >= 480 && sh >= 360 {
        let sx = saved.get("x").and_then(|v| v.as_i64()).unwrap_or(0);
        let sy = saved.get("y").and_then(|v| v.as_i64()).unwrap_or(0);
        let saved_rect = (sx.clamp(i32::MIN as i64, i32::MAX as i64) as i32, sy.clamp(i32::MIN as i64, i32::MAX as i64) as i32,
                           sw.min(u32::MAX as u64) as u32, sh.min(u32::MAX as u64) as u32);
        let best = *areas.iter().max_by_key(|a| overlap_area(saved_rect, (a.x, a.y, a.w, a.h))).unwrap();
        if overlap_area(saved_rect, (best.x, best.y, best.w, best.h)) >= 80_000 {
            let w = (sw.min(best.w as u64) as u32).max(320);
            let h = (sh.min(best.h as u64) as u32).max(240);
            let min_x = best.x as i64;
            let max_x = (best.x as i64 + best.w as i64 - w as i64).max(min_x);
            let min_y = best.y as i64;
            let max_y = (best.y as i64 + best.h as i64 - h as i64).max(min_y);
            let x = sx.clamp(min_x, max_x) as i32;
            let y = sy.clamp(min_y, max_y) as i32;
            let _ = win.set_size(PhysicalSize::new(w, h));
            let _ = win.set_position(PhysicalPosition::new(x, y));
            if saved.get("maximized").and_then(|v| v.as_bool()).unwrap_or(false) {
                let _ = win.maximize();
            }
            return;
        }
    }
    let area = win.primary_monitor().ok().flatten().map(|m| monitor_work_area(&m)).unwrap_or(areas[0]);
    let scale = area.scale.max(1.0);
    let lw = area.w as f64 / scale;
    let lh = area.h as f64 / scale;
    let target_w = 1400.0_f64.min((lw * 0.94).max(1180.0_f64.min(lw)));
    let target_h = 900.0_f64.min((lh * 0.88).max(720.0_f64.min(lh)));
    let _ = win.set_size(LogicalSize::new(target_w, target_h));
    let _ = win.center();
}

static LAST_WINDOW_SAVE: Mutex<Option<std::time::Instant>> = Mutex::new(None);

fn save_window_state(app: &AppHandle, force: bool) {
    if !force {
        if let Ok(mut g) = LAST_WINDOW_SAVE.lock() {
            if let Some(t) = *g {
                if t.elapsed() < Duration::from_millis(500) { return; }
            }
            *g = Some(std::time::Instant::now());
        }
    }
    let Some(win) = app.get_webview_window("main") else { return; };
    if win.is_minimized().unwrap_or(false) { return; }
    let maximized = win.is_maximized().unwrap_or(false);
    let state = app.state::<AppState>();
    let Ok(mut st) = state.store.lock() else { return; };
    if maximized {
        let mut cur = st.window_state();
        if !cur.is_object() { cur = json!({}); }
        cur["maximized"] = json!(true);
        let have_bounds = cur.get("w").and_then(|v| v.as_u64()).unwrap_or(0) >= 200
            && cur.get("h").and_then(|v| v.as_u64()).unwrap_or(0) >= 150;
        if !have_bounds {
            if let (Ok(p), Ok(s)) = (win.outer_position(), win.outer_size()) {
                cur["x"] = json!(p.x); cur["y"] = json!(p.y);
                cur["w"] = json!(s.width); cur["h"] = json!(s.height);
            }
        }
        st.set_window_state(cur);
    } else if let (Ok(p), Ok(s)) = (win.outer_position(), win.outer_size()) {
        if s.width >= 200 && s.height >= 150 {
            st.set_window_state(json!({"x": p.x, "y": p.y, "w": s.width, "h": s.height, "maximized": false}));
        }
    }
}

fn attach_drop_handler(win: &WebviewWindow, app: AppHandle) {
    // Tauri 默认接管系统拖放（HTML5 File.path 不可用），把落下的真实路径转成事件交给前端
    win.on_window_event(move |event| {
        match event {
            tauri::WindowEvent::DragDrop(tauri::DragDropEvent::Drop { paths, .. }) => {
                let list: Vec<String> = paths.iter().map(|p| p.to_string_lossy().to_string()).collect();
                let _ = app.emit("yk:drop", list);
            }
            tauri::WindowEvent::Moved(_) | tauri::WindowEvent::Resized(_) => save_window_state(&app, false),
            tauri::WindowEvent::CloseRequested { .. } => save_window_state(&app, true),
            tauri::WindowEvent::Focused(true) => {
                if let Some(w) = app.get_webview_window("main") {
                    let _ = w.request_user_attention(None);
                }
            }
            _ => {}
        }
    });
}

#[cfg(target_os = "macos")]
fn reopen_main_window(app: &AppHandle) {
    let cfg = match app.config().app.windows.first().cloned() { Some(c) => c, None => return };
    match WebviewWindowBuilder::from_config(app, &cfg).and_then(|b| b.build()) {
        Ok(win) => {
            let saved = app.state::<AppState>().store.lock().map(|s| s.window_state()).unwrap_or(Value::Null);
            restore_or_fit_window(&win, &saved);
            attach_drop_handler(&win, app.clone());
        }
        Err(e) => eprintln!("reopen main window failed: {e}"),
    }
}

fn main() {
    let app = tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _argv, _cwd| {
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.unminimize();
                let _ = w.show();
                let _ = w.set_focus();
            }
        }))
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .plugin(tauri_plugin_notification::init())
        .setup(|app| {
            let handle = app.handle().clone();
            let store = Store::init(&handle);
            app.manage(AppState { store: Mutex::new(store), jobs: Jobs::default(), downloads: download::Downloads::default(), rules: rules::RulesState::default() });
            download::start_runner(handle.clone());
            let _ = setup_chinese_menu(&handle);
            app.on_menu_event(|app, event| {
                let id = event.id().as_ref();
                if id == "view.fullscreen" {
                    if let Some(w) = app.get_webview_window("main") {
                        let cur = w.is_fullscreen().unwrap_or(false);
                        let _ = w.set_fullscreen(!cur);
                    }
                } else if id.starts_with("page.") || id.starts_with("file.") || id.starts_with("help.") || id == "app.settings" {
                    let _ = app.emit("yk:menu", id);
                }
            });
            let saved_window = app.state::<AppState>().store.lock().map(|s| s.window_state()).unwrap_or(Value::Null);
            if let Some(win) = app.get_webview_window("main") {
                restore_or_fit_window(&win, &saved_window);
                attach_drop_handler(&win, handle.clone());
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            ipc::ipc_app_info,
            ipc::ipc_clip_read,
            ipc::ipc_clip_write,
            ipc::ipc_dialog_pick,
            ipc::ipc_dialog_save_file,
            ipc::ipc_shell_show_item,
            ipc::ipc_shell_open_path,
            ipc::ipc_settings_get,
            ipc::ipc_settings_set,
            ipc::ipc_settings_reset,
            ipc::ipc_history_list,
            ipc::ipc_history_remove,
            ipc::ipc_history_clear,
            ipc::ipc_storage_stats,
            ipc::ipc_storage_clear_cache,
            ipc::ipc_storage_clear_outputs,
            ipc::ipc_exports_list,
            ipc::ipc_exports_add,
            ipc::ipc_exports_remove,
            ipc::ipc_exports_clear,
            ipc::ipc_exports_reveal,
            ipc::ipc_exports_open,
            ipc::ipc_exports_resume,
            ipc::ipc_exports_drop_resume,
            ipc::ipc_tasks_list,
            ipc::ipc_tasks_pause,
            ipc::ipc_tasks_resume,
            ipc::ipc_tasks_remove,
            ipc::ipc_tasks_pause_all,
            ipc::ipc_tasks_resume_all,
            ipc::ipc_tasks_clear_finished,
            ipc::ipc_tasks_save_as,
            ipc::ipc_dl_item,
            ipc::ipc_dl_variant,
            ipc::ipc_dl_images,
            ipc::ipc_dl_text,
            ipc::ipc_dl_collection,
            ipc::ipc_parse_run,
            ipc::ipc_parse_stats,
            ipc::ipc_parse_diag,
            ipc::ipc_parse_reset_stats,
            ipc::ipc_parse_probe_url,
            ipc::ipc_auth_login,
            ipc::ipc_rules_status,
            ipc::ipc_rules_check,
            ipc::ipc_media_probe,
            ipc::ipc_media_preview_frame,
            ipc::ipc_media_thumb,
            ipc::ipc_media_save_frame,
            ipc::ipc_media_parse_sub,
            ipc::ipc_subtitle_save,
            ipc::ipc_media_run,
            ipc::ipc_job_cancel,
            ipc::ipc_update_check,
            ipc::ipc_update_download,
            ipc::ipc_update_install,
            ipc::ipc_window_set_theme,
            ipc::ipc_window_set_progress,
            ipc::ipc_window_attention,
            ipc::ipc_notify_send
        ])
        .build(tauri::generate_context!())
        .expect("error while building tauri application");
    app.run(|app_handle, event| {
        if let tauri::RunEvent::ExitRequested { .. } = &event {
            save_window_state(app_handle, true);
        }
        match event {
        // macOS 惯例：关闭窗口后留在 Dock，点击图标（Reopen）再重建主窗口
        tauri::RunEvent::ExitRequested { api, code, .. } => {
            #[cfg(target_os = "macos")]
            if code.is_none() {
                api.prevent_exit();
            }
            #[cfg(not(target_os = "macos"))]
            let _ = (api, code);
        }
        #[cfg(target_os = "macos")]
        tauri::RunEvent::Reopen { has_visible_windows, .. } => {
            if !has_visible_windows && app_handle.get_webview_window("main").is_none() {
                reopen_main_window(app_handle);
            }
        }
        _ => {}
        }
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn version_comparison_handles_prefix_and_missing_parts() {
        assert_eq!(ver_parts("v1.2.3-beta"), vec![1, 2, 3]);
        assert_eq!(ver_cmp("v1.0.28", "1.0.28"), 0);
        assert_eq!(ver_cmp("1.0.28", "1.0.29"), -1);
        assert_eq!(ver_cmp("1.0.28", "1.0.27"), 1);
        assert_eq!(ver_cmp("1.2", "1.10"), -1);
        assert_eq!(ver_cmp("1.0.28", "1.0.28.5"), 0);
    }

    #[test]
    fn cookie_domain_match_requires_domain_boundary() {
        assert!(cookie_domain_match(".bilibili.com", "bilibili.com"));
        assert!(cookie_domain_match("passport.bilibili.com", "bilibili.com"));
        assert!(cookie_domain_match("BILIBILI.COM", "bilibili.com"));
        assert!(!cookie_domain_match("evilbilibili.com", "bilibili.com"));
        assert!(!cookie_domain_match("bilibili.com.cn", "bilibili.com"));
        assert!(!cookie_domain_match("", "bilibili.com"));
    }

    #[test]
    fn overlap_area_handles_partial_and_disjoint_rects() {
        assert_eq!(overlap_area((0, 0, 100, 100), (50, 50, 100, 100)), 2500);
        assert_eq!(overlap_area((0, 0, 100, 100), (100, 0, 100, 100)), 0);
        assert_eq!(overlap_area((0, 0, 100, 100), (10, 10, 20, 20)), 400);
        assert_eq!(overlap_area((0, 0, 100, 100), (200, 200, 50, 50)), 0);
    }

    #[test]
    fn login_configs_and_platform_name_are_defined() {
        for k in ["bilibili", "douyin", "xhs", "kuaishou", "weibo", "xigua", "youtube", "wenku"] {
            let cfg = login_cfg(k).expect("supported login platform");
            assert!(cfg.0.starts_with("https://"));
            assert!(!cfg.1.is_empty());
            assert!(cfg.2.starts_with("cookie"));
        }
        assert!(login_cfg("generic").is_none());
        assert!(!platform_name().is_empty());
    }
}
