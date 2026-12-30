# 映刻 · 桌面端（Tauri 2）

映刻桌面端源码，macOS / Windows 共用同一套 `renderer/` 前端与 `src-tauri/` Rust 后端。
视频链接解析下载 + 本地影音工具箱（剪辑、压缩、转码、裁剪、封面、拼接、水印、字幕、音频增强等）。

## 目录结构

- `renderer/`：前端页面、样式与业务脚本（`index.html` 加载 `renderer/js/*.js`）；剪辑器拆为 `editor.js`（主流程/时间轴/草稿/导出）、`editor-panel.js`（右侧面板渲染与事件绑定）、`editor-overlay.js`（预览文字/画中画叠层）与 `editor-kit.js`（纯计算与滤镜规则）
- `src-tauri/`：Tauri 2 Rust 后端与 `Cargo.toml`、`tauri.conf.json`、权限与图标；`ffmpeg/` 拆为入口与帧参数（`ffmpeg.rs`）、任务执行/进度/公共参数（`process.rs`）、HDR 滤镜（`filter.rs`）、字幕解析生成（`subtitle.rs`）；`store/` 拆为设置、历史/任务、解析统计、导出记录、存储管理与文件命名子模块
- `src-tauri/src/ipc/`：按领域拆分的类型化 IPC 命令（应用/更新、设置与导出、解析与规则、任务与下载、媒体与字幕）；前端仍通过 `renderer/js/tauri-bridge.js` 的 `window.api.invoke(channel, ...args)` 兼容调用
- `parser-rules.json`：随包内置解析规则（`src-tauri/src/rules.rs` 通过 `include_str!` 编译进程序，并支持在线热更新）
- `scripts/audit-ui/`：Electron 桌面端交互回归测试（右键菜单、键盘列表操作、剪辑器面板与预览叠层等）、IPC 通道映射测试（`test-bridge.js`）、剪辑器纯计算单测（`test-editor-kit.js`）与 Windows 真机 WebView2 CDP 回归（`webview2-cdp.js`）
- `scripts/sync-windows.sh` / `scripts/sync-windows.ps1`：Mac 源仓库 → Windows 编译机的同步脚本
- `legacy/electron/`：已停用的 Electron 旧实现归档，仅作历史参考，不参与当前构建
- `bin/`、`dist/`、`node_modules/`、`src-tauri/target/`：构建产物与依赖，不入库

## 开发与构建

需要 Rust（`rustc` / `cargo`）及 Tauri 2 依赖；本仓库直接使用 Cargo 构建，不依赖 Tauri CLI 的 npm 包。

```bash
# macOS 调试构建
cargo build --manifest-path src-tauri/Cargo.toml --bin yingke

# Windows（x64 MSVC）调试构建
cargo build --manifest-path src-tauri/Cargo.toml --target x86_64-pc-windows-msvc
```

运行前请确保 `bin/` 下存在对应平台的 `ffmpeg` / `ffprobe`（Windows 为 `.exe`，目录不入库）。

## 回归测试

```bash
npm run test          # Rust 单测 + IPC 桥接测试 + 剪辑器纯计算单测 + 桌面 UI 交互回归
npm run test:rust     # 仅 Rust 单测（cargo test）
npm run test:bridge   # 仅 IPC 通道路由与参数映射测试（纯 Node，无需 Electron）
npm run test:kit      # 仅剪辑器公共纯计算模块测试（纯 Node，无需 Electron）
npm run test:ui       # 仅 Electron UI 交互回归（需要本地已安装 devDependencies）
npm run test:webview2 # Windows 真机 WebView2 CDP 回归（需先开 --remote-debugging-port=9333 启动映刻，Node 22+；9222 可能被其他 WebView2 应用占用）
```

说明：

- `cargo test` 中 `media/editor_e2e_tests.rs` 的 `editor_full_export_real_sample` 使用本机 ffmpeg 生成 1280×720 样本，走真实 `do_editor` 导出并校验：多段剪切 + 留缝 + 变速、画幅裁剪 + 旋转 + 镜像、滤镜 + 调色、普通/旋转文字与时间段、画中画、BGM 淡入淡出 + 自动闪避/关闭闪避、静音仅配乐，以及输出分辨率/帧率/时长/音轨/留缝黑场与解码完整性。
- `cargo test` 中 `media.rs` 的 `smoke_all_media_tools` 会调用本机 ffmpeg 实际编码，耗时较长；其余为纯逻辑单测。
- `scripts/audit-ui/test-bridge.js` 校验 60 个旧 channel 均唯一映射到 `invoke_handler` 注册的类型化命令，并验证关键参数构造。
- Rust 单测包含抖音/快手/小红书/B站/百度文库解析器的离线样本回归（纯页面/JSON 解析，不依赖网络）；全局互斥锁中毒时自动恢复内层数据，不再连锁 panic。
- `scripts/audit-ui/` 通过 Electron 加载真实 `renderer/index.html`，在 mock API 下验证右键菜单、键盘操作、输入框边界以及剪辑器面板标签切换/文字图层/预览叠层，报告写入 `scripts/audit-ui/report.json`。
- Windows 真机 WebView2 的 CDP 回归脚本（`scripts/audit-ui/webview2-cdp.js`）在 Windows 环境执行，验证页面启动、真实 IPC、路径/URL 参数校验、主导航与全部工具二级页（含批量/音频/字幕拆分模块）、公共前端层，报告写入 `scripts/audit-ui/report-webview2.json`。用法：
  ```powershell
  $env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS='--remote-debugging-port=9333'
  .\target\debug\yingke.exe   # 或打包后的 映刻.exe
  # 另开终端
  npm run test:webview2
  ```

## 旧版说明

Electron 旧实现（`main.js`、`preload.js`、`src/main/` 等）已移至 `legacy/electron/`，保留历史归档，不再作为发布来源。
