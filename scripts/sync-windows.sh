#!/usr/bin/env bash
# 映刻桌面端：在 Mac 源仓库生成同步包并启动一次性 HTTP 服务，
# 由 Windows 编译机执行 scripts/sync-windows.ps1 拉取。
# 用法：bash scripts/sync-windows.sh [端口，默认 8901]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${1:-8901}"
OUT="$ROOT/dist/sync"
mkdir -p "$OUT"

ITEMS=(
  renderer
  src-tauri/src
  src-tauri/Cargo.toml
  src-tauri/Cargo.lock
  src-tauri/build.rs
  src-tauri/tauri.conf.json
  src-tauri/capabilities
  src-tauri/icons
  parser-rules.json
  scripts/audit-ui
  scripts/sync-windows.ps1
  package.json
  README.md
)

EXISTING=()
for p in "${ITEMS[@]}"; do
  [ -e "$ROOT/$p" ] && EXISTING+=("$p")
done

COPYFILE_DISABLE=1 tar -czf "$OUT/yingke-sync.tar.gz" \
  --exclude 'scripts/audit-ui/report.json' \
  -C "$ROOT" "${EXISTING[@]}"
(cd "$OUT" && shasum -a 256 yingke-sync.tar.gz > yingke-sync.tar.gz.sha256)

IP="$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || echo 127.0.0.1)"
echo "同步包已生成：$OUT/yingke-sync.tar.gz"
echo "Mac 地址：$IP 端口：$PORT"
echo "在 Windows 编译机执行： powershell -ExecutionPolicy Bypass -File scripts\\sync-windows.ps1 -Source http://$IP:$PORT"
echo "按 Ctrl+C 结束同步服务。"
cd "$OUT"
exec python3 -m http.server "$PORT" --bind 0.0.0.0
