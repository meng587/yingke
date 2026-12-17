# 映刻 · Windows 桌面版

映刻（YINGKE）Windows 桌面端：视频链接解析下载 + 影音工具箱，基于 Electron 33、Node.js 与随包 ffmpeg。

- 支持 30+ 平台链接解析下载（抖音 / 快手 / 小红书 / B站 / 微博 / 西瓜 / YouTube / CSDN / X（推特）/ Tumblr / Instagram / TikTok / 腾讯视频 / Vimeo / AcFun / 好看 / 头条 等）
- 批量解析、清晰度与大小探测、图集多选、合集下载、HLS / DASH 下载与合流
- 本地影音工具：视频剪辑、去水印、拼接、裁剪、封面、压缩、转封装、提取音频
- 安装版：提供 Windows 安装程序 Setup.exe，自动创建桌面 / 开始菜单快捷方式与卸载入口
- 应用内检查更新与一键更新：支持从 GitHub / AtomGit 双通道自动检测、下载校验并静默安装重启

## 下载

- GitHub Releases：<https://github.com/meng587/yingke/releases>
- AtomGit Releases：<https://atomgit.com/ZhangMC666/yingke/releases>

下载 `yingke-<版本>-win32-x64-setup.exe` 运行安装即可使用（Windows 10 / 11 64 位，安装到当前用户目录，无需管理员权限）。

## 应用内更新机制

1. 应用启动后静默检查、也可在「我的 → 检查更新」手动触发。
2. 更新清单 `latest.json` 托管在仓库（与鸿蒙版同一仓库）main 分支根目录，按 AtomGit → GitHub 顺序回退读取。
3. 新版本安装包同时上传到两个平台的 Release，下载时同样按 AtomGit → GitHub 回退，并校验大小与 SHA256。
4. 下载完成后由独立 PowerShell 脚本在当前进程退出后静默运行安装程序（`/S`），安装到 `%LOCALAPPDATA%\Programs\映刻` 并自动重新启动应用；用户数据（下载/导出目录、设置、Cookie、任务）保存在 `%APPDATA%\映刻`，升级与卸载默认保留。
5. 便携版 `yingke-<版本>-win32-x64.zip` 继续保留用于兼容旧版 zip 更新。

## 开发与打包

```bash
npm install
npm start                 # 开发运行（macOS / Windows）
npm run pack:win          # 打包 Windows x64：应用目录、Setup 安装程序与便携 zip（需安装 NSIS / makensis）
```

打包前需在 `bin/` 放置 `ffmpeg.exe` 与 `ffprobe.exe`（目录不入库）；macOS 可用 `brew install makensis` 提供 NSIS 编译器，Windows 安装官方 NSIS 3.x。

自检（排查环境问题）：

```bash
# 开发环境
./node_modules/.bin/electron . --self-test /tmp/yk-st
# 打包后的 Windows 版
映刻.exe --self-test
```

## 发布新版本

1. 修改 `package.json` 版本号、`renderer/index.html` 侧边栏版本号与 `README-Windows.txt` 更新说明。
2. `npm run pack:win` 生成 `dist/yingke-<版本>-win32-x64-setup.exe` 安装程序与便携 zip。
3. 提交并推送代码与根目录 `latest.json`（同时同步 `windows/latest.json`），在共享仓库的 `v<版本>` Release 上传 Windows 安装程序（`*setup.exe`）与 `latest.json` 到 GitHub、AtomGit。

## 目录结构

- `main.js`：Electron 主进程、IPC 与解析调度
- `src/main/`：解析器（parsers/twitter/tumblr/webparse）、下载器、ffmpeg、存储、策略评分、自动清理、应用更新（updater）
- `renderer/`：桌面界面（解析下载 / 下载任务 / 影音工具 / 我的）
- `scripts/`：Windows 打包、后端测试、UI 冒烟测试

## 说明

- 请仅下载/编辑您有权使用的内容，尊重平台规则与版权。
- 鸿蒙版与 Windows 版在同一个仓库维护：仓库根目录为鸿蒙端工程，`windows/` 目录为 Windows 端工程；两端共享版本号与 Release，功能保持同步，但代码与数据互不通用。
