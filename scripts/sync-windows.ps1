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
  $hashUrl = $url + ".sha256"
  Write-Host "下载同步包：$url"
  $downloaded = $false
  for ($i = 1; $i -le 3; $i++) {
    try {
      $hashContent = (Invoke-WebRequest -Uri $hashUrl -UseBasicParsing).Content
      if ($hashContent -is [byte[]]) {
        $hashText = [System.Text.Encoding]::UTF8.GetString($hashContent)
      } else {
        $hashText = [string]$hashContent
      }
      $expected = (($hashText -split '\s+')[0]).Trim().ToLowerInvariant()
      if ($expected -notmatch '^[0-9a-f]{64}$') { throw "校验文件无效" }
      Invoke-WebRequest -Uri $url -OutFile $tar -UseBasicParsing
      $actual = (Get-FileHash -Path $tar -Algorithm SHA256).Hash.ToLowerInvariant()
      if ($actual -ne $expected) { throw "同步包 SHA256 校验失败" }
      $downloaded = $true
      break
    } catch {
      if ($i -ge 3) { throw }
      Write-Host "下载或校验失败，重试中：$($_.Exception.Message)"
      Start-Sleep -Seconds 1
    }
  }
  if (-not $downloaded) { throw "同步包下载失败" }
  New-Item -ItemType Directory -Path $Dest -Force | Out-Null
  tar.exe -xzf $tar -C $Dest
  if ($LASTEXITCODE -ne 0) { throw "tar 解压失败，退出码 $LASTEXITCODE" }
  Write-Host "同步完成：$Dest"
} finally {
  Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
