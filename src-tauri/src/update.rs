// 映刻 · 应用内更新（对应 Electron 版 src/main/updater.js）
// 下载更新包到临时目录，流式 SHA256 校验；Windows / macOS 打包版支持退出后替换安装并重启。
use std::fs;
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use futures_util::StreamExt;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use tokio::io::AsyncWriteExt;
use tauri::{AppHandle, Emitter};

use crate::http;

static LAST_VERIFIED: Mutex<Option<(String, String, u64)>> = Mutex::new(None);

fn hex(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len() * 2);
    for b in bytes { out.push_str(&format!("{:02x}", b)); }
    out
}

fn is_sha256(s: &str) -> bool {
    let t = s.trim();
    t.len() == 64 && t.chars().all(|c| c.is_ascii_hexdigit())
}

fn clean_file_name(name: &str) -> String {
    let s: String = name.chars().map(|c| if "\\/:*?\"<>|".contains(c) { '_' } else { c }).collect();
    if s.trim().is_empty() { "yingke-update.zip".to_string() } else { s }
}

fn update_dir() -> PathBuf {
    let d = std::env::temp_dir().join("yingke-update");
    let _ = fs::create_dir_all(&d);
    d
}

/// 流式计算文件 SHA256 并校验大小
fn verify_file(path: &str, expected_sha: &str, expected_size: u64) -> Result<(String, u64), String> {
    let meta = fs::metadata(path).map_err(|e| format!("更新包不存在：{}", e))?;
    let size = meta.len();
    if expected_size > 0 && (size as i64 - expected_size as i64).abs() > 1024 {
        return Err("更新包大小不符，已拒绝安装".into());
    }
    let mut f = fs::File::open(path).map_err(|e| format!("读取更新包失败：{}", e))?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1024 * 1024];
    loop {
        let n = f.read(&mut buf).map_err(|e| format!("读取更新包失败：{}", e))?;
        if n == 0 { break; }
        hasher.update(&buf[..n]);
    }
    let got = hex(&hasher.finalize());
    if got != expected_sha.trim().to_lowercase() {
        return Err("更新包 SHA256 校验失败，已拒绝安装".into());
    }
    Ok((got, size))
}

pub async fn download(app: &AppHandle, asset: &Value) -> Value {
    let emit_app = app.clone();
    download_inner(asset, move |v: Value| { let _ = emit_app.emit("update:progress", v); }).await
}

/// 可注入进度回调的下载实现（便于单测不依赖 AppHandle）
async fn download_inner<F: Fn(Value)>(asset: &Value, progress: F) -> Value {
    let urls: Vec<String> = asset.get("urls").and_then(|v| v.as_array()).map(|arr| {
        arr.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).filter(|u| u.starts_with("http://") || u.starts_with("https://")).collect()
    }).unwrap_or_default();
    if urls.is_empty() {
        return json!({ "ok": false, "error": "没有可用的下载地址" });
    }
    let want_sha = asset.get("sha256").and_then(|v| v.as_str()).unwrap_or("").trim().to_lowercase();
    if !is_sha256(&want_sha) {
        return json!({ "ok": false, "error": "更新清单缺少安装包 SHA256 校验值，已拒绝更新" });
    }
    let want_size = asset.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
    let file_name = clean_file_name(asset.get("file").and_then(|v| v.as_str()).unwrap_or("yingke-update.zip"));
    let dir = update_dir();
    let final_path = dir.join(&file_name);
    let part_path = dir.join(format!("{}.part", file_name));

    let client = match reqwest::Client::builder()
        .user_agent("yingke-updater/1.0")
        .connect_timeout(Duration::from_secs(20))
        .build()
    {
        Ok(c) => c,
        Err(e) => return json!({ "ok": false, "error": format!("初始化下载器失败：{}", e) }),
    };

    let mut errors: Vec<String> = Vec::new();
    for url in urls {
        let _ = fs::remove_file(&part_path);
        let res: Result<(u64, String), String> = async {
            let resp = client.get(&url).send().await.map_err(|e| format!("网络错误：{}", e))?;
            let status = resp.status();
            if !status.is_success() {
                return Err(format!("HTTP {}", status.as_u16()));
            }
            let mut total = resp.content_length().unwrap_or(0);
            if want_size > 0 { total = want_size; }
            let mut file = tokio::fs::File::create(&part_path).await.map_err(|e| format!("写入临时文件失败：{}", e))?;
            let mut hasher = Sha256::new();
            let mut received: u64 = 0;
            let mut last_emit = Instant::now() - Duration::from_secs(10);
            let mut stream = resp.bytes_stream();
            while let Some(chunk) = stream.next().await {
                let chunk = chunk.map_err(|e| format!("下载中断：{}", e))?;
                hasher.update(&chunk);
                file.write_all(&chunk).await.map_err(|e| format!("写入临时文件失败：{}", e))?;
                received += chunk.len() as u64;
                if last_emit.elapsed().as_millis() >= 160 {
                    last_emit = Instant::now();
                    let percent = if total > 0 { (received as f64 / total as f64 * 100.0).min(100.0) } else { 0.0 };
                    progress(json!({
                        "phase": "downloading", "received": received, "total": if total > 0 { total } else { received },
                        "percent": percent, "url": url
                    }));
                }
            }
            file.flush().await.ok();
            drop(file);
            let got = hex(&hasher.finalize());
            progress(json!({
                "phase": "downloading", "received": received, "total": if total > 0 { total } else { received },
                "percent": 100, "url": url
            }));
            if want_size > 0 && (received as i64 - want_size as i64).abs() > 1024 {
                return Err("更新包大小不符".into());
            }
            if got != want_sha {
                return Err("更新包 SHA256 校验失败".into());
            }
            let _ = fs::remove_file(&final_path);
            fs::rename(&part_path, &final_path).map_err(|e| format!("保存更新包失败：{}", e))?;
            Ok((received, got))
        }.await;
        match res {
            Ok((bytes, sha)) => {
                let path_s = final_path.to_string_lossy().to_string();
                if let Ok(mut g) = LAST_VERIFIED.lock() { *g = Some((path_s.clone(), sha.clone(), bytes)); }
                return json!({ "ok": true, "zipPath": path_s, "bytes": bytes, "sha256": sha, "url": url });
            }
            Err(e) => {
                let _ = fs::remove_file(&part_path);
                errors.push(e);
            }
        }
    }
    json!({ "ok": false, "error": format!("下载更新失败：{}", if errors.is_empty() { "无效的下载地址".to_string() } else { errors.join("；") }) })
}

#[cfg(target_os = "macos")]
fn find_app_bundle(dir: &Path, depth: usize) -> Option<PathBuf> {
    if depth > 4 { return None; }
    let entries = fs::read_dir(dir).ok()?;
    for e in entries.flatten() {
        let p = e.path();
        if p.extension().and_then(|x| x.to_str()) == Some("app") { return Some(p); }
        if p.is_dir() {
            if let Some(found) = find_app_bundle(&p, depth + 1) { return Some(found); }
        }
    }
    None
}

#[cfg(target_os = "macos")]
fn current_app_bundle() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let mut cur = exe.parent()?.to_path_buf();
    for _ in 0..5 {
        if cur.extension().and_then(|x| x.to_str()) == Some("app") { return Some(cur); }
        cur = cur.parent()?.to_path_buf();
    }
    None
}

#[cfg(target_os = "macos")]
fn shell_single(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

#[cfg(windows)]
fn spawn_hidden(cmd: &mut std::process::Command) -> std::io::Result<()> {
    use std::os::windows::process::CommandExt;
    cmd.creation_flags(0x08000000).spawn().map(|_| ())
}

pub fn current_platform() -> (&'static str, &'static str) {
    let platform = if cfg!(target_os = "macos") { "darwin" } else if cfg!(windows) { "win32" } else { "linux" };
    let arch = if cfg!(target_arch = "aarch64") { "arm64" } else if cfg!(target_arch = "x86_64") { "x64" } else { "other" };
    (platform, arch)
}

pub(crate) fn ver_parts(v: &str) -> Vec<i64> {
    v.trim().trim_start_matches('v').trim_start_matches('V')
        .split(|c: char| !c.is_ascii_digit()).filter(|x| !x.is_empty())
        .filter_map(|x| x.parse::<i64>().ok()).collect()
}

pub fn ver_cmp(a: &str, b: &str) -> i32 {
    let (a, b) = (ver_parts(a), ver_parts(b));
    for i in 0..3 {
        let x = *a.get(i).unwrap_or(&0);
        let y = *b.get(i).unwrap_or(&0);
        if x > y { return 1; }
        if x < y { return -1; }
    }
    0
}

/// 从更新清单中挑选当前平台/架构对应的安装包。
pub fn select_asset(manifest: &Value, platform: &str, arch: &str) -> Option<Value> {
    let a = manifest.get("assets")?;
    if let Some(obj) = a.as_object() {
        obj.get(&format!("{}-{}", platform, arch)).or_else(|| obj.get(platform)).cloned()
    } else if let Some(arr) = a.as_array() {
        arr.iter().find(|x| {
            x.get("platform").and_then(|v| v.as_str()).map(|p| p == platform).unwrap_or(true)
                && x.get("arch").and_then(|v| v.as_str()).map(|p| p == arch).unwrap_or(true)
        }).cloned()
    } else { None }
}

fn valid_manifest(v: &Value) -> bool {
    v.get("version").and_then(|x| x.as_str()).map(|s| !s.is_empty()).unwrap_or(false)
        && v.get("assets").map(|x| x.is_object() || x.is_array()).unwrap_or(false)
}

/// 纯函数：根据当前版本与清单评估更新结果（供检查更新与单测共用）。
pub fn evaluate_manifest(m: &Value, current: &str, platform: &str, arch: &str, source: &str) -> Value {
    let latest = m.get("version").and_then(|v| v.as_str()).unwrap_or("0").to_string();
    let min_ver = m.get("minVersion").or_else(|| m.get("min_version")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let notes = m.get("notes").or_else(|| m.get("body")).and_then(|v| v.as_str()).unwrap_or("").to_string();
    let asset = select_asset(m, platform, arch);
    let has_update = ver_cmp(&latest, current) > 0;
    let required = !min_ver.is_empty() && ver_cmp(current, &min_ver) < 0;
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

/// 按顺序从多个源拉取更新清单，首个合法清单生效；全部失败时返回错误。
pub async fn check_for_update_from(current: &str, platform: &str, arch: &str, sources: &[(&str, &str)]) -> Value {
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
            Ok(v) if valid_manifest(&v) => {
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
    evaluate_manifest(&m, current, platform, arch, source)
}

/// 检查更新（正式源）→ 选中资产 → 下载 → 校验 → 安装前校验。
pub fn install_precheck(
    zip_path: &str,
    payload_sha: &str,
    payload_size: u64,
    remembered: Option<&(String, String, u64)>,
) -> Result<(String, u64), String> {
    if zip_path.trim().is_empty() || !Path::new(zip_path).is_file() {
        return Err("更新包不存在，请重新下载".into());
    }
    let (mem_sha, mem_size) = match remembered {
        Some((p, s, n)) if p == zip_path => (s.clone(), *n),
        _ => (String::new(), 0),
    };
    let expected_sha = if is_sha256(payload_sha) { payload_sha.trim().to_lowercase() } else { mem_sha };
    let expected_size = if payload_size > 0 { payload_size } else { mem_size };
    if !is_sha256(&expected_sha) {
        return Err("缺少更新包 SHA256 校验值，已拒绝安装".into());
    }
    verify_file(zip_path, &expected_sha, expected_size)
}

pub fn install(_app: &AppHandle, payload: &Value) -> Value {
    let zip_path = payload.get("zipPath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if zip_path.is_empty() || !Path::new(&zip_path).exists() {
        return json!({ "ok": false, "error": "更新包不存在，请重新下载" });
    }
    if cfg!(debug_assertions) {
        return json!({ "ok": false, "error": "开发模式不支持自动更新，请使用打包后的版本" });
    }
    let remembered = LAST_VERIFIED.lock().ok().and_then(|g| g.clone());
    let payload_sha = payload.get("sha256").and_then(|v| v.as_str()).unwrap_or("");
    let payload_size = payload.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
    if let Err(e) = install_precheck(&zip_path, payload_sha, payload_size, remembered.as_ref()) {
        return json!({ "ok": false, "error": e });
    }

    let dir = update_dir();
    let log_path = dir.join("apply-update.log");
    let _ = fs::remove_file(&log_path);
    let pid = std::process::id();
    let ext = Path::new(&zip_path).extension().and_then(|x| x.to_str()).unwrap_or("").to_lowercase();

    #[cfg(windows)]
    {
        let exe = match std::env::current_exe() { Ok(p) => p, Err(e) => return json!({ "ok": false, "error": format!("定位当前程序失败：{}", e) }) };
        let target_dir = exe.parent().map(|p| p.to_path_buf()).unwrap_or_default();
        let exe_name = exe.file_name().and_then(|s| s.to_str()).unwrap_or("映刻.exe").to_string();
        let script_path = dir.join(if ext == "exe" { "apply-installer.ps1" } else { "apply-update.ps1" });
        let script = if ext == "exe" {
            format!(r#"param([int]$WaitPid,[string]$Installer,[string]$ExePath,[string]$LogPath)
Start-Sleep -Milliseconds 1200
try {{ Wait-Process -Id $WaitPid -Timeout 60 -ErrorAction SilentlyContinue }} catch {{}}
Add-Content -LiteralPath $LogPath ("run installer " + $Installer)
try {{
  Start-Process -FilePath $Installer -ArgumentList '/S' -Wait -WindowStyle Hidden
}} catch {{ Add-Content -LiteralPath $LogPath ("installer error: " + $_.Exception.Message) }}
Start-Sleep -Seconds 2
if (Test-Path -LiteralPath $ExePath) {{
  Start-Process -FilePath $ExePath -ArgumentList '--updated'
  Add-Content -LiteralPath $LogPath ("relaunched " + $ExePath)
}} else {{
  Add-Content -LiteralPath $LogPath ("exe missing after install: " + $ExePath)
}}
"#)
        } else if ext == "zip" {
            format!(r#"param([int]$WaitPid,[string]$Zip,[string]$TargetDir,[string]$ExeName,[string]$LogPath)
Start-Sleep -Milliseconds 1200
try {{ Wait-Process -Id $WaitPid -Timeout 60 -ErrorAction SilentlyContinue }} catch {{}}
$stage = Join-Path (Split-Path -Parent $LogPath) ("stage-" + [DateTimeOffset]::Now.ToUnixTimeMilliseconds())
try {{
  Expand-Archive -LiteralPath $Zip -DestinationPath $stage -Force
  $hit = Get-ChildItem -LiteralPath $stage -Recurse -Filter $ExeName | Select-Object -First 1
  $src = if ($hit) {{ $hit.DirectoryName }} else {{ $stage }}
  Add-Content -LiteralPath $LogPath ("copy " + $src + " -> " + $TargetDir)
  robocopy $src $TargetDir /E /R:6 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  $exe = Join-Path $TargetDir $ExeName
  if (Test-Path -LiteralPath $exe) {{ Start-Process -FilePath $exe -ArgumentList '--updated' }}
}} catch {{ Add-Content -LiteralPath $LogPath ("update error: " + $_.Exception.Message) }}
"#)
        } else {
            return json!({ "ok": false, "error": "不支持的更新包格式" });
        };
        if let Err(e) = fs::write(&script_path, script) {
            return json!({ "ok": false, "error": format!("写入更新脚本失败：{}", e) });
        }
        let mut cmd = std::process::Command::new("powershell.exe");
        cmd.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-WindowStyle", "Hidden", "-File", &script_path.to_string_lossy()]);
        if ext == "exe" {
            cmd.args(["-WaitPid", &pid.to_string(), "-Installer", &zip_path, "-ExePath", &exe.to_string_lossy(), "-LogPath", &log_path.to_string_lossy()]);
        } else {
            cmd.args(["-WaitPid", &pid.to_string(), "-Zip", &zip_path, "-TargetDir", &target_dir.to_string_lossy(), "-ExeName", &exe_name, "-LogPath", &log_path.to_string_lossy()]);
        }
        return match spawn_hidden(&mut cmd) {
            Ok(_) => json!({ "ok": true, "installDir": target_dir.to_string_lossy(), "installerPath": zip_path, "logPath": log_path.to_string_lossy(), "scriptPath": script_path.to_string_lossy() }),
            Err(e) => json!({ "ok": false, "error": format!("启动更新安装程序失败：{}", e) }),
        };
    }

    #[cfg(target_os = "macos")]
    {
        if ext != "zip" {
            return json!({ "ok": false, "error": "macOS 应用内自动安装仅支持 zip 更新包" });
        }
        let target = match current_app_bundle() {
            Some(p) => p,
            None => return json!({ "ok": false, "error": "未找到当前应用包，请从发布页手动下载安装" }),
        };
        let stage = dir.join(format!("stage-{}", crate::store::now_ms()));
        let _ = fs::remove_dir_all(&stage);
        let status = std::process::Command::new("/usr/bin/ditto").args(["-x", "-k", &zip_path, &stage.to_string_lossy()]).status();
        match status {
            Ok(s) if s.success() => {}
            Ok(s) => return json!({ "ok": false, "error": format!("解压更新包失败（退出码 {}）", s.code().unwrap_or(-1)) }),
            Err(e) => return json!({ "ok": false, "error": format!("解压更新包失败：{}", e) }),
        }
        let src_app = match find_app_bundle(&stage, 0) {
            Some(p) => p,
            None => return json!({ "ok": false, "error": "更新包结构异常（未找到 .app 应用包）" }),
        };
        let script_path = dir.join("apply-update.sh");
        let script = format!(r#"#!/bin/bash
sleep 1.2
while kill -0 {pid} 2>/dev/null; do sleep 0.2; done
LOG={log}
echo "replace {src} -> {dst}" >> "$LOG"
rm -rf {dst}
/usr/bin/ditto {src} {dst} >> "$LOG" 2>&1
/usr/bin/xattr -dr com.apple.quarantine {dst} 2>/dev/null
/usr/bin/open {dst} >> "$LOG" 2>&1
"#,
            pid = pid,
            log = shell_single(&log_path.to_string_lossy()),
            src = shell_single(&src_app.to_string_lossy()),
            dst = shell_single(&target.to_string_lossy()),
        );
        if let Err(e) = fs::write(&script_path, script) {
            return json!({ "ok": false, "error": format!("写入更新脚本失败：{}", e) });
        }
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&script_path, fs::Permissions::from_mode(0o755));
        let child = std::process::Command::new("/bin/bash")
            .arg(&script_path)
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .spawn();
        return match child {
            Ok(_) => json!({ "ok": true, "installDir": target.to_string_lossy(), "installerPath": zip_path, "logPath": log_path.to_string_lossy(), "scriptPath": script_path.to_string_lossy() }),
            Err(e) => json!({ "ok": false, "error": format!("启动更新安装程序失败：{}", e) }),
        };
    }

    #[cfg(all(unix, not(target_os = "macos")))]
    {
        let _ = (app, log_path);
        json!({ "ok": false, "error": "当前系统暂不支持应用内自动安装，请从发布页手动下载更新" })
    }
}

/// 供下载测试或其它模块调用：校验任意文件 SHA256
#[allow(dead_code)]
pub fn sha256_of_file(path: &str) -> Result<String, String> {
    let mut f = fs::File::open(path).map_err(|e| e.to_string())?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1024 * 1024];
    loop {
        let n = f.read(&mut buf).map_err(|e| e.to_string())?;
        if n == 0 { break; }
        hasher.update(&buf[..n]);
    }
    Ok(hex(&hasher.finalize()))
}

#[allow(dead_code)]
pub fn _unused_http() -> &'static str { http::UA_PC }

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    #[test]
    fn sha_hex_and_verify_ok() {
        let dir = std::env::temp_dir().join("yingke-update-test");
        let _ = fs::create_dir_all(&dir);
        let p = dir.join("a.bin");
        fs::write(&p, b"yingke update payload").unwrap();
        let sha = sha256_of_file(&p.to_string_lossy()).unwrap();
        assert_eq!(sha.len(), 64);
        let n = b"yingke update payload".len() as u64;
        let (got, size) = verify_file(&p.to_string_lossy(), &sha.to_uppercase(), n).unwrap();
        assert_eq!(got, sha);
        assert_eq!(size, n);
        assert!(verify_file(&p.to_string_lossy(), &"0".repeat(64), n).is_err());
        assert!(verify_file(&p.to_string_lossy(), &sha, 9999).is_err());
        let _ = fs::remove_file(&p);
    }

    #[tokio::test]
    async fn download_falls_back_to_second_url_and_verifies_sha() {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move {
            for _ in 0..2 {
                let (mut sock, _) = match listener.accept().await { Ok(v) => v, Err(_) => break };
                let mut buf = [0u8; 4096];
                let _ = sock.read(&mut buf).await;
                let req = String::from_utf8_lossy(&buf);
                if req.contains("GET /bad") {
                    let _ = sock.write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n").await;
                } else if req.contains("GET /good") {
                    let body = b"fake-update-zip-bytes";
                    let head = format!("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", body.len());
                    let _ = sock.write_all(head.as_bytes()).await;
                    let _ = sock.write_all(body).await;
                }
                let _ = sock.shutdown().await;
            }
        });
        let body = b"fake-update-zip-bytes";
        let mut h = Sha256::new();
        h.update(body);
        let sha = hex(&h.finalize());
        let asset = json!({
            "file": "yingke-selftest-update.zip",
            "size": body.len(),
            "sha256": sha,
            "urls": [format!("http://127.0.0.1:{}/bad", port), format!("http://127.0.0.1:{}/good", port)]
        });
        let seen = std::sync::Arc::new(Mutex::new(Vec::<String>::new()));
        let seen2 = seen.clone();
        let res = download_inner(&asset, move |v| {
            if let Some(p) = v.get("phase").and_then(|x| x.as_str()) { seen2.lock().unwrap_or_else(|e| e.into_inner()).push(p.to_string()); }
        }).await;
        assert_eq!(res["ok"], true, "res={}", res);
        assert_eq!(res["bytes"], body.len() as u64);
        assert_eq!(res["sha256"], sha);
        let path = res["zipPath"].as_str().unwrap().to_string();
        assert!(Path::new(&path).exists());
        assert!(!seen.lock().unwrap_or_else(|e| e.into_inner()).is_empty());
        let _ = fs::remove_file(&path);

        // 校验值不对必须拒绝
        let mut bad = asset.clone();
        bad["file"] = json!("yingke-selftest-bad.zip");
        bad["sha256"] = json!("0".repeat(64));
        let res2 = download_inner(&bad, |_| {}).await;
        assert_eq!(res2["ok"], false);
    }

    #[tokio::test]
    async fn mock_update_flow_source_fallback_select_download_and_tamper_reject() {
        let body = b"mock-update-package-v2".to_vec();
        let mut h = Sha256::new();
        h.update(&body);
        let sha = hex(&h.finalize());

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let manifest = json!({
            "version": "9.9.9",
            "minVersion": "9.0.0",
            "notes": "本地模拟更新",
            "assets": {
                "win32-x64": {
                    "file": "yingke-selftest-mock.zip",
                    "size": body.len(),
                    "sha256": sha,
                    "urls": [format!("http://127.0.0.1:{}/missing.zip", port), format!("http://127.0.0.1:{}/package.zip", port)]
                },
                "darwin-arm64": {
                    "file": "yingke-mac.zip",
                    "size": body.len(),
                    "sha256": sha,
                    "urls": [format!("http://127.0.0.1:{}/package.zip", port)]
                }
            }
        });
        let manifest_text = manifest.to_string();
        let srv_body = body.clone();
        let server = tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else { break };
                let mut buf = [0u8; 8192];
                let mut req = Vec::new();
                loop {
                    let n = match sock.read(&mut buf).await { Ok(0) | Err(_) => break, Ok(n) => n };
                    req.extend_from_slice(&buf[..n]);
                    if req.windows(4).any(|w| w == b"\r\n\r\n") { break; }
                }
                let text = String::from_utf8_lossy(&req);
                let path = text.lines().next().and_then(|l| l.split_whitespace().nth(1)).unwrap_or("").to_string();
                let (status, ctype, payload): (&str, &str, Vec<u8>) = if path == "/latest.json" {
                    ("200 OK", "application/json", manifest_text.as_bytes().to_vec())
                } else if path == "/package.zip" {
                    ("200 OK", "application/octet-stream", srv_body.clone())
                } else {
                    ("404 Not Found", "text/plain", Vec::new())
                };
                let head = format!("HTTP/1.1 {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n", status, ctype, payload.len());
                let _ = sock.write_all(head.as_bytes()).await;
                let _ = sock.write_all(&payload).await;
                let _ = sock.shutdown().await;
            }
        });

        let bad_source = format!("http://127.0.0.1:{}/nope.json", port);
        let good_source = format!("http://127.0.0.1:{}/latest.json", port);
        // 第一源 404 时自动回退到第二源
        let checked = check_for_update_from("1.0.28", "win32", "x64", &[("Bad", bad_source.as_str()), ("Mock", good_source.as_str())]).await;
        assert_eq!(checked["ok"], true, "checked={}", checked);
        assert_eq!(checked["source"], "Mock");
        assert_eq!(checked["latest"], "9.9.9");
        assert_eq!(checked["hasUpdate"], true);
        assert_eq!(checked["required"], true);
        let asset = checked["asset"].clone();
        assert_eq!(asset["file"], "yingke-selftest-mock.zip");

        // 按清单下载：坏 URL 回退好 URL，SHA 校验通过
        let dl = download_inner(&asset, |_| {}).await;
        assert_eq!(dl["ok"], true, "dl={}", dl);
        let zip = dl["zipPath"].as_str().unwrap().to_string();
        assert_eq!(dl["sha256"], sha);

        // 安装前校验：命中 LAST_VERIFIED 记忆时通过（payload 不带 sha/size）
        let remembered = (zip.clone(), sha.clone(), body.len() as u64);
        assert!(install_precheck(&zip, "", 0, Some(&remembered)).is_ok());
        // payload 显式给出错误 SHA 必须拒绝
        assert!(install_precheck(&zip, &"0".repeat(64), body.len() as u64, None).is_err());
        // 安装包被篡改必须拒绝
        fs::write(&zip, b"tampered").unwrap();
        assert!(install_precheck(&zip, &sha, body.len() as u64, Some(&remembered)).is_err());
        let _ = fs::remove_file(&zip);

        // 缺少当前平台资产时返回明确错误；同版本无更新
        let missing = evaluate_manifest(&manifest, "1.0.28", "linux", "arm64", "Mock");
        assert_eq!(missing["ok"], false);
        assert!(missing["error"].as_str().unwrap().contains("linux-arm64"));
        let same = evaluate_manifest(&json!({"version": "1.0.28", "assets": {"win32-x64": {"urls": []}}}), "1.0.28", "win32", "x64", "Mock");
        assert_eq!(same["ok"], true);
        assert_eq!(same["hasUpdate"], false);
        assert_eq!(same["required"], false);
        server.abort();
    }
}