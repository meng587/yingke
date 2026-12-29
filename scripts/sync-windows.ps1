# 映刻桌面端：Windows 编译机拉取 Mac 源仓库同步包并覆盖当前仓库。
# 用法：powershell -ExecutionPolicy Bypass -File scripts\sync-windows.ps1 [-Source http://<MacIP>:8901] [-Dest D:\yingke-tauri-win\repo]
param(
  [string]$Source = "http://192.168.3.191:8901",
  [string]$Dest = "D:\yingke-tauri-win\repo"
)
$ErrorActionPreference = "Stop"
$url = $Source.TrimEnd("/") + "/yingke-sync.tar.gz"
$tmp = Join-Path $env:TEMP ("yingke-sync-" + [guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tmp -Force | Out-Null
try {
  $tar = Join-Path $tmp "yingke-sync.tar.gz"
  Write-Host "下载同步包：$url"
  Invoke-WebRequest -Uri $url -OutFile $tar -UseBasicParsing
  New-Item -ItemType Directory -Path $Dest -Force | Out-Null
  tar.exe -xzf $tar -C $Dest
  if ($LASTEXITCODE -ne 0) { throw "tar 解压失败，退出码 $LASTEXITCODE" }
  Write-Host "同步完成：$Dest"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
