映刻 macOS 版使用说明
=====================

当前为 Apple Silicon（M 系列芯片）测试版，采用 ad-hoc 签名，未使用 Apple 开发者证书公证。
首次打开会被 macOS Gatekeeper 拦截，属于正常现象，按下面任一方式放行即可：

方式一（推荐）
1. 将「映刻.app」拖入「应用程序」文件夹。
2. 双击打开，出现“无法验证开发者 / 已损坏”提示后，打开：
   系统设置 → 隐私与安全性 → 拉到底部点击“仍要打开”。
3. 再次确认打开即可。

方式二（终端命令）
把映刻拖入「应用程序」后，在终端执行：
  xattr -dr com.apple.quarantine "/Applications/映刻.app"

说明
- 首次解析需要重新登录各站点账号（Cookie 使用 macOS Keychain 加密保存）。
- 内置 ffmpeg / ffprobe 位于 映刻.app/Contents/Resources/bin/，无需另外安装。
- 当前仅提供 Apple Silicon（arm64）版本；Intel Mac 需要另行构建 x64 版本。