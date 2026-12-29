// 映刻 · 应用内更新（对应 Electron 版 src/main/updater.js）
// 下载更新包到临时目录，流式 SHA256 校验；Windows / macOS 打包版支持退出后替换安装并重启。
use std::fs;
use std::io::{Read, Write};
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

fn current_app_bundle() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let mut cur = exe.parent()?.to_path_buf();
    for _ in 0..5 {
        if cur.extension().and_then(|x| x.to_str()) == Some("app") { return Some(cur); }
        cur = cur.parent()?.to_path_buf();
    }
    None
}

fn shell_single(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}

#[cfg(windows)]
fn spawn_hidden(cmd: &mut std::process::Command) -> std::io::Result<()> {
    use std::os::windows::process::CommandExt;
    cmd.creation_flags(0x08000000).spawn().map(|_| ())
}

pub fn install(app: &AppHandle, payload: &Value) -> Value {
    let zip_path = payload.get("zipPath").and_then(|v| v.as_str()).unwrap_or("").to_string();
    if zip_path.is_empty() || !Path::new(&zip_path).exists() {
        return json!({ "ok": false, "error": "更新包不存在，请重新下载" });
    }
    if cfg!(debug_assertions) {
        return json!({ "ok": false, "error": "开发模式不支持自动更新，请使用打包后的版本" });
    }
    let remembered = LAST_VERIFIED.lock().ok().and_then(|g| g.clone());
    let (mem_sha, mem_size) = match remembered {
        Some((p, s, n)) if p == zip_path => (s, n),
        _ => (String::new(), 0),
    };
    let expected_sha = payload.get("sha256").and_then(|v| v.as_str()).map(|s| s.to_string())
        .filter(|s| is_sha256(s)).unwrap_or(mem_sha);
    let expected_size = payload.get("size").and_then(|v| v.as_u64()).unwrap_or(0);
    let expected_size = if expected_size > 0 { expected_size } else { mem_size };
    if !is_sha256(&expected_sha) {
        return json!({ "ok": false, "error": "缺少更新包 SHA256 校验值，已拒绝安装" });
    }
    if let Err(e) = verify_file(&zip_path, &expected_sha, expected_size) {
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
            if let Some(p) = v.get("phase").and_then(|x| x.as_str()) { seen2.lock().unwrap().push(p.to_string()); }
        }).await;
        assert_eq!(res["ok"], true, "res={}", res);
        assert_eq!(res["bytes"], body.len() as u64);
        assert_eq!(res["sha256"], sha);
        let path = res["zipPath"].as_str().unwrap().to_string();
        assert!(Path::new(&path).exists());
        assert!(!seen.lock().unwrap().is_empty());
        let _ = fs::remove_file(&path);

        // 校验值不对必须拒绝
        let mut bad = asset.clone();
        bad["file"] = json!("yingke-selftest-bad.zip");
        bad["sha256"] = json!("0".repeat(64));
        let res2 = download_inner(&bad, |_| {}).await;
        assert_eq!(res2["ok"], false);
    }
}