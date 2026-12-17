# 映刻 · 鸿蒙视频解析下载与影音工具箱

HarmonyOS NEXT（API 26 / HarmonyOS 26.0.0）手机端应用。粘贴抖音、小红书、快手、B站等平台的分享链接，解析出无水印直链并下载；本地视频可做**无损剪辑、压缩、转封装**，音视频处理全部在设备端完成。

- bundleName：`com.zmc.shiyi`
- 开发语言：ArkTS（业务/UI） + C++ / NDK（媒体处理）
- 原生依赖：`libavtranscoder.so`、`libnative_media_avsource/avdemuxer/avmuxer`（系统内置，**不含 ffmpeg**，未签名 HAP 约 1.9 MB）

## 功能

| 模块 | 能力 | 实现方式 |
|---|---|---|
| 解析 | 抖音 / 小红书 / 快手 / B站 / YouTube / 微博 / 西瓜 / 通用网页 | `service/Parser.ets`，正则提取页面内直链 + 平台 API 兜底 |
| 去水印 | 抖音 `playwm → play`；小红书取 `masterUrl` 主源；快手取 `srcNoMark` / 主播放地址 | 解析阶段直接取无水印源，不二次压制 |
| 下载 | 队列 + 断点暂停/继续 + 并发控制 + 后台执行 | `@ohos.request` downloadFile |
| 剪辑 | 起始/结束无损剪切，按关键帧对齐 | AVDemuxer + AVMuxer 转封装，**不重编码，画质零损失** |
| 压缩 | 720P / 540P / 480P 三档，可调码率 | AVTranscoder 重编码（默认 H.264 + AAC） |
| 转换 | MP4 / FLV / M4A（提取音轨） | 转封装（MP4、FLV）、音频轨独占（M4A） |
| 导出 | 保存到用户选择的位置 | 系统文件保存对话框，无需额外权限 |
| 交互 | 四 Tab（解析 / 任务 / 工具 / 我的）+ 剪贴板一键粘贴 | 首次点「粘贴」会申请剪贴板读取权限 |

## 工程结构

```
tvjiexi/
├── build-profile.json5          # 产品配置（SDK 26.0.0）
├── hvigorfile.ts / oh-package.json5 / hvigor/
├── build.sh                     # 命令行一键构建
├── AppScope/app.json5           # 应用级配置
└── entry/
    ├── build-profile.json5      # 含 externalNativeOptions（CMake）
    └── src/main/
        ├── cpp/
        │   ├── CMakeLists.txt
        │   ├── napi_init.cpp    # NAPI 异步桥（Promise + 进度回调）
        │   ├── media_tool.h
        │   └── media_tool.cpp   # 探测 / 转封装剪切 / 转码
        ├── ets/
        │   ├── entryability/    # UIAbility 入口
        │   ├── pages/Index.ets  # 四 Tab 主界面
        │   ├── view/            # ParseView / TaskView / ToolView / MineView
        │   ├── service/         # Parser / HttpClient / Downloader / NativeTool / Exporter
        │   ├── model/Types.ets  # 数据模型
        │   ├── common/Theme.ets # 主题与格式化
        │   └── store/AppStore.ets# 设置与任务持久化（preferences）
        └── resources/
```

## 构建

**方式一：DevEco Studio（推荐，可自动签名装真机）**

1. 用 DevEco Studio 打开 `tvjiexi` 目录
2. File → Project Structure → Signing Configs 勾选「Automatically generate signature」
3. 连接手机（开发者模式 + USB 调试），点 Run

**方式二：命令行**

```bash
./build.sh                # 产出未签名 HAP：build-outputs/entry-default-unsigned.hap
./build.sh --sign         # 借用本机调试证书签名（临时改 bundleName，仅自测用）
```

命令行构建依赖已安装的 DevEco Studio（脚本默认指向 `/Volumes/SSD/Applications/DevEco-Studio.app`，可用 `DEVECO_HOME` 环境变量覆盖）。构建链路：`hvigor`（ArkTS）→ `CMake 3.28 + ninja`（NDK，aarch64-ohos）→ 打包签名。

## 解析实现说明

1. **平台识别**：按域名判断（`v.douyin.com`、`xhslink.com`、`v.kuaishou.com`、`b23.tv` 等）。
2. **短链处理**：`http` 模块会自动跟随 302，因此直接抓取最终页面的 HTML/JSON 即可，无需手工处理跳转。
3. **正则提取**（`TextKit.grab` / `grabAll`）：把 `\u002F`、`\/` 反转义后，提取 `play_addr`、`masterUrl`、`photoUrl`、`baseUrl`、任意 `.mp4` 直链等。
4. **兜底策略**：抖音旧版 `iteminfo` 接口 → B站 `view` + `player/playurl` → 通用 mp4 扫描。
5. **自建接口**：官方接口随平台改版失效时，可在「我的」里填自己的解析服务。
6. **多档画质探测（`ParseView.probeGears`）**：抖音直链里的 `video_id` 拿到后，按 `ratio=720p/1080p/2k/4k` 逐档探一次，用 `Range: bytes=0-0` 的 `Content-Range` 读总字节数（`Http.probeSize`），**体积相同视为“该档不存在”**（4K 请求在非 4K 稿件上会被服务端静默降级成 1080P，体积一模一样），去重后按高→低排在结果卡上，默认选最高档。
7. **抖音全档画质通道（`ParseView.runDiag` + `DIAG_JS`）**：真机实测走通了 detail 接口，这是目前唯一能拿到 2K/4K 档的路子。
   - 步骤：先把分享短链换成 `aweme_id`（跟随 302 抓 `aweme_id` / `/video/{id}`），再用内置 `Web` 加载 `https://www.douyin.com/` 首页（**不要加载 `/video/{id}` 作品页，会弹登录墙＋滑块验证**），在页面上下文里用 `XMLHttpRequest` 请求 `/aweme/v1/web/aweme/detail/?...aweme_id=...`。
   - 签名：`window.byted_acrawler.frontierSign({url})` 拿 16 位 `X-Bogus`；**必须同时把它以同名 `a_bogus` 参数再带一份**，否则请求挂起超时；两份都齐才返回 200。
   - 门槛：`www.douyin.com` 的 detail 需要 secsdk 产出的 `UIFID`。`UIFID` 只在真机 WebView 里生成（真机已确认 Cookie 含 `UIFID`/`UIFID_TEMP`/`s_v_web_id`/`__ac_signature`），headless Chromium 拿不到，所以这条路只能在应用内跑。
   - 结果：返回的 `aweme_detail.video.bit_rate` 是完整码率表（实测单条 25 项），按 `width/height` 归并成 4K 2160P / 2K 1440P / 1080P / 720P / 540P 等档位，同分辨率只留码率最高的一条，默认选最高。
   - 缓存：detail 结果按 `aweme_id` 缓存 30 分钟，短链 → aweme_id 也缓存 30 分钟，所以同一条视频二次解析不再起 WebView，实测从 13 秒降到 1 秒。
   - 失败自动重试：detail 空结果会自动再跑一次（最多 2 次），两次都空才回落 play/探档通道。
   - 另注：`/aweme/v1/play/?video_id=..&ratio=xxx` 这个公开通道**封顶 1080P**，`ratio` 换成 2k/4k 服务端也只回 1080P 的文件（体积一模一样），所以 4K 只能靠上面的 detail 通道。
8. **浏览器内核兜底（`ParseView` 里的 `Web` + `EXTRACT_JS`）**：内置接口失败时，用 ArkWeb 真正加载分享页（iPhone Safari UA），在页面自己的上下文里跑一遍脚本，从三个来源抓直链——页面源码里的 `.mp4/.m3u8`、`performance.getEntriesByType('resource')` 的资源列表、`<video>` 的 `currentSrc`；顺手取 `document.title` 与 `og:image` 当标题/封面。抖音会往 `snssdk1128://` 深链跳，`onLoadIntercept` 直接拦掉，页面就能留在网页播放器上继续加载，直链才抓得到。抓到的 `.../aweme/v1/playwm/` 通道会替换成 `.../play/`，即无水印源。

9. **小红书：HTTP 直接读笔记页（`Parser.parseXhs` + `Parser.xhsNote`）**，不需要 WebView。
   - 链路：短链 `xhslink.com` → 跟随 302 到 `/discovery/item/{id}?xsec_token=...` → 用 iPhone Safari UA 拉 HTML，取 `window.__INITIAL_STATE__` 那段 JSON（里面 `undefined` 先替换成 `null` 才合法）→ `noteData.data.noteData`（旧版是 `note.noteDetailMap[*].note`）。
   - **链接必须带 `xsec_token`**：裸链（`/explore/{id}`、`/discovery/item/{id}` 不带 token）一律被甩到 `/404/sec_*`，页面显示“页面不见了”。App「分享 → 复制链接」拿到的 `xhslink` 短链自带 token，是唯一可靠来源。
   - **画质**：网页流 `media.stream` 只有 720×1280 带角标版；真正原片在 `video.consumer.originVideoKey`，拼 `https://sns-video-hw.xhscdn.com/{key}` 就是作者上传的母版——同一条笔记实测 720×1280 h264 3.4MB（画面带“小红书”+作者角标）vs 1080×1920 h265 19.1MB（全无角标）。
   - 因此策略是**原画优先**：`originVideoKey` 存在就用 `probeSize` 探体积，成功则只给一档“原画 · 无水印 · xx MB”；拿不到才回落网页流，并在标签后注明“· 带角标”。
   - 各档命名按**短边**算（竖屏 720×1280 是 720P，不是 1080P），并附真实像素与体积。


10. **B站：WebView 顶层导航取 DASH 全档（`ParseView.runBili`）**，原生 HTTP 直连被拦，页面内 XHR 也不行，最后落在“顶层导航读页面正文”这条路上。
    - 为什么不用 API 直连：Mac 上 `curl` 全 200，真机上同样的头一律失败（TLS/UA 指纹 + 跨域），页面内 `XMLHttpRequest` 带 `withCredentials` 全部 `onerror`。
    - 三步状态机：① 内置 `Web` 加载 `https://www.bilibili.com/video/{BV}`，`onPageEnd` 里跑脚本读 `__INITIAL_STATE__` 拿标题/时长；② `loadUrl` 顶层导航 `x/web-interface/view?bvid=...`（自动带 WebView 自己的 Cookie，无 CORS），读 `document.body.innerText` 取 `data.cid`/`aid`/`duration`（`cid` 取不到时再从原文正则兜一次）；③ 顶层导航 `x/player/playurl?avid=..&cid=..&qn=..&fnval=4048&fnver=0&fourk=1`，`qn` 按 `[120,116,112,80,74,64,32]` 逐档降级，`code===0` 且有 `dash`/`durl` 即成功。
    - **登录态**：未登录只给 480P/360P，1080P 要登录，4K 要大会员。登录入口是视频页右上角圆形头像，登录后 cookie 存到设置项 `cookieBilibili`；判断是否已登录**不能读页面里的 `isLogin`**（`__INITIAL_STATE__` 是服务端渲染快照，登录后不刷新，会一直误判未登录），要用 `webview.WebCookieManager.fetchCookieSync` 直接读 `SESSDATA`（HttpOnly，页面脚本读不到，原生接口不受限）。冷启动时若本地存过 cookie，用 `configCookieSync` 写回再重载一次。
    - **画质命名**：按短边算档位，4K 竖屏是 `2160×3840`；每条都带真实码率，标签后标「音画分离」。
    - **音画分离**：B站 DASH 的视频轨和音频轨是两个 m4s，必须合流才能得到一个能正常播放的 MP4。
11. **DASH 音画合流下载（`Downloader.startDash` + 原生 `merge`）**
    - 下载：视频轨 → `{file}.v.mp4`，音频轨 → `{file}.a.m4a`，都用 `Http.downloadResume` 流式落盘（`requestInStream` + `dataReceive` 写 fd），支持 `Range: bytes=已下载-` 断点续传，中断后点「继续」从断点接着拉，不会从头重下。
    - 合流：原生 `merge(video, audio, dst)` 开两个 `OH_AVDemuxer`，各取一条轨（`MEDIA_TYPE_VID` / `MEDIA_TYPE_AUD`），`OH_AVMuxer_AddTrack` 后按 pts 大小交替写 sample（谁时间早写谁），以两路首帧 pts 的较小值做基准归零，输出 MP4 后删掉两个临时轨。
    - **B站 CDN 的签名绑定 UA**：直链必须用与 WebView 一致的 PC UA 请求，用 iOS UA 会 403（表现为进度一直 0 B）。
    - 实测：2 分钟 1080P 稿 → 45.2MB 单文件，h264 1920×1080 25fps 3.0Mbps + aac 172kbps，两轨都是 119.04s；30 秒 4K 竖屏稿 → 48.2MB，h264 2160×3840 30fps 12.7Mbps + aac 175kbps，两轨 30.00s。

12. **微博：m 站页面通道（`ParseView.runWeibo` + `WEIBO_JS`）**，原生 HTTP 直连 `m.weibo.cn/statuses/show` 会被 302 到游客授权页（无 `SUB` 访客 Cookie 拿不到 JSON），与 B站同类问题，所以走内置 WebView。
    - 链路：`Parser.weiboBid` 先从链接提取正文 id（`m.weibo.cn/status|detail/{id}`、`weibo.com/{uid}/{bid}`），有 id 就直载 `https://m.weibo.cn/status/{id}`；`t.cn` 短链等提取不到的，直接加载原链让 WebView 自己跟随 302。
    - 页面就绪后注入 `WEIBO_JS`：优先读 `window.$render_data`（m 站状态页自带完整 status JSON），没有再在页面上下文同源 `fetch('/statuses/show?id=')`（页面 JS 已自动办好访客 Cookie，`credentials: 'include'`），回传精简字段。
    - 视频源：新版 `page_info.media_info.playback_list`（`meta_quality` 720/1080，`play_info.url` 常被 JSON 双重转义，注入脚本里剥干净）+ 旧版 `stream_url`/`stream_url_hd` 兜底；多图笔记读 `pic_infos` 的 `large.url`。档位按 1080 > hd > 720 降序展示。
    - `weibo.com/tv/show/1034:{fid}` 这类纯视频深链提不到正文 id，跳过专用通道回落通用浏览器兜底。

13. **西瓜视频：m 站 SSR + 原生 AES 解密通道（`XiguaParser.parse`）**，PC 页有 `_$jsvmprt` VM 反爬挑战、水合数据不稳定，改走 m 站：
    - m 站 `https://m.ixigua.com/video/{gid}/` 匿名可读（约 51KB SSR，需带 Accept/Accept-Language 头），`window._SSR_DATA.data.storeState.detail.videoData.result` 自带 title/作者/封面/时长/清晰度全量元数据。
    - `result.url` 是加密 blob：字符串反转 → base64 解码得 `Salted__` + 8 字节盐 + 密文（OpenSSL 格式），口令 `xigua.fe.web_mobile` 走 `EVP_BytesToKey(MD5)` 派生 key/iv，`AES-256-CBC` 解出带签名 mp4 直链（`cryptoFramework` 原生实现，零页面执行，秒级返回）。
    - 解密失败 / 无 gid 时回落 `ParseView.runXigua` WebView 通道（m 站页面 `_SSR_DATA` 元数据 + 播放器解密后的 `<video>` src + document-start 钩子记录的媒体请求），最后由通用浏览器兜底。
    - **清晰度：m 站只给一条直链**。`result.definition` 数组是元数据（实测一条视频标 `360p~1080p` 四档），但 SSR 只内嵌一条加密 `url`，多档视频给的是最低档（实测 `br=546` ≈ 360p）；更高档位被关在西瓜 App 里（网页上点高清提示「打开App观看」），换 UA、加 `?definition=` 参数都不变。变体标签取 `definition[0]`，与实际直链码率一致，不会虚标。
    - **按请求头投毒**：站点会识别抓取客户端——用简版 `Accept: text/html` 头请求时返回首块损坏的假 blob（密文尾部正常、解密出乱码头），带完整浏览器 Accept/Accept-Language 头才返回真 blob。App 的 `Http.getText` 自带完整头未受影响，且解密结果有「以 `http` 开头」校验（`XiguaParser`），命中投毒时判失败自动回落 WebView 通道。

14. **YouTube：页面变量 + InnerTube 双通道（`ParseView.runYoutube`）**
    - 第一通道：内置 `Web` 以 iPhone Safari UA 打开 `youtube.com/watch?v=...`，`onPageEnd` 后在页面上下文读 `window.ytInitialPlayerResponse`（`YT_JS` 只回传 title/author/duration/thumbnail 与 adaptiveFormats 的精简字段，避免 runJavaScript 回传超长串）。移动页面一般只给 360P 的“单流含音轨”一档，作兜底。
    - 第二通道：页面 `streamingData` 为空或没有 mp4 时，用同源 `fetch` 打 `/youtubei/v1/player`，`YT_INNER_JS` 依次试 `IOS` / `ANDROID_VR` / `TVHTML5_SIMPLY_EMBEDDED_PLAYER` / `WEB_EMBEDDED_PLAYER` 四个客户端，带 `X-Youtube-Client-Name` / `X-Youtube-Client-Version` / `X-Goog-Visitor-Id` 头；每个客户端的状态（HTTP 码、playabilityStatus、格式条数）回传到 `dbg` 字段，直接打在 hilog 里方便排查。
    - 编码：Web 端高清多为 `av01`（mp4 容器的 AV1）与 `vp9`；原生合流端只能吃 h264/hevc + aac，所以过滤只保留 `video/mp4` 容器，AV1 档位在标签后标 `· AV1`。同一高度同时有 avc1 与 av01 时 avc1 排前面。
    - 现状（真机实测）：`ANDROID_VR` 返回 `LOGIN_REQUIRED: Sign in to confirm you're not a bot`，`WEB_EMBEDDED_PLAYER` 返回 `ERROR: This video is unavailable`。匿名 IP 被判定为机器人时拿不到高清 DASH，需在内置页面里登录 / 完成人机验证后再解析。
    - 下载：`googlevideo.com` 直链和 B站 CDN 一样绑定 UA，`Downloader` 里按域名切 PC UA。

自定义接口契约（GET，支持 `{url}` 占位或自动追加 `?url=`）：

```json
{
  "title": "作品标题",
  "author": "作者昵称",
  "cover": "https://...jpg",
  "video_url": "https://...mp4",
  "images": ["https://...jpg"]
}
```

返回体允许包一层 `data`；字段 `videoUrl` / `play_url` / `url` 也兼容。

## 下载任务与删除

- 任务卡：平台色标签 + 标题 + 进度条 + 「已完成 45.7 MB / 45.7 MB」+ 「导出 / 删除」。下载中、已暂停、已完成三态在 `statusText` 里各给一句文案，DASH 任务还会显示「下载视频轨 / 下载音频轨 / 合流中 xx%」。
- **删除要确认**：单条点「删除」先弹 `AlertDialog`——「删掉本机已下载的文件（尺寸），删除后无法恢复」；未下完的任务改写文案为「会丢掉已下的部分」。确认后才走 `Downloader.remove()`，它按顺序清任务记录、清临时轨（`{file}` / `{file}.v.mp4` / `{file}.a.m4a`）。
- **清理已完成**同样先确认：一次算清条数与合计体积（如「清理 6 条已完成任务？会连同本地文件一起删除，合计 205.4 MB」），无已完成任务时直接 toast 提示而不弹框。
- `clearFinished()` 现在会真的把已完成任务的本地文件删掉（以前只清列表，沙箱里会留下看不见的孤儿文件）；下载中/等待中/暂停中的任务不受影响。

## 剪辑页（实时预览 / 帧条 / 双把手时间轴）

剪辑页已按设计稿落地为「预览置顶 + 帧条 + 时间轴」三段式，不再是两个 Slider 的表单：

- **预览 240**：`Video` 组件 + `VideoController` 播同一份本地文件，不另起解码器。`objectFit(Contain)` 自动 letterbox，竖屏稿两侧留黑；左上时间码、右上画幅与比例角标，底部 2px 进度细线。
- **控制条 38**：播放/暂停、当前时间 / 总时长、「循环选中段 ⇄ 整片播放」开关。
- **帧条 46**：选中视频后 `media.createAVImageGenerator()` 按 8 等分各抽一帧（`AV_IMAGE_QUERY_CLOSEST_SYNC`，120×120）缓存到内存；点击帧条任意位置直接 seek 到对应时间，选中段有描边高亮。
- **时间轴 40**：轨道 4 高、选段着色、双把手（视觉 14 圆点，热区 56×40）+ 绿色游标。把手用 `PanGesture().parallelGesture`（`GestureMask` 默认，避免被外层 Scroll 吞掉），拖动时 `setCurrentTime` 做 60ms 节流，松手再精确落帧；两个把手不得交叉，到 1 秒处吸附。
- **只播 [起点, 终点]**：`Video.onUpdate` 回调里判断 `t >= 终点 - 0.05` 就 seek 回起点，形成选段循环；seek 后有 600ms 保护窗口，忽略旧位置上报，避免时间码闪 `00:00.0`。
- **导出**：复用同一份时间参数走原生 `remux` 无损剪切；完成后自动滚到结果卡，显示体积与「按关键帧对齐」，并给「预览 / 导出到文件」。
- 空态：未选视频时预览区即入口（「＋ 选择视频开始剪辑」），另有「选择本地视频」按钮；此时不显示帧条与时间轴。
- 已知取舍：`probe` 返回的 duration 单位是**微秒**，页面统一用 `/1e6` 换算；无损剪切受关键帧限制，实长可能短于选区，这一点在界面上直接写出来了。

## 原生媒体引擎

- `probe(path)`：`OH_AVSource` + 轨道 format，输出时长/分辨率/码率/旋转/编码（JSON）。
- `remux(src, dst, startMs, endMs, outFormat, trackMode)`：解封装 → 按时间窗写包 → 重新封装。
  `trackMode`：0 全部轨道、1 仅视频、2 仅音频（提取 M4A 用）。
  起点用 `SEEK_MODE_NEXT_SYNC` 对齐到之后第一个关键帧，保证首帧能独立解码、不花屏。
- `transcode(src, dst, opts)`：`OH_AVTranscoder`（API 20+），可设目标分辨率、视频/音频码率、目标编码与封装格式。
- `merge(video, audio, dst)`：双输入音画合流，两个 `OH_AVDemuxer` 各取一条轨，按 pts 交错写入 `OH_AVMuxer`，用于 B站 DASH 的音画分离稿件。
- 三个接口均为 NAPI **异步任务 + Promise**，进度通过线程安全函数回调到 ArkTS，UI 不阻塞；支持中途 `cancel()`。

## 已知限制

1. **画幅裁切式去水印未实现**：鸿蒙 `AVTranscoder` 不支持 crop，本应用的去水印依赖「取无水印源直链」，这也是主流工具的做法。若某平台只能给出带水印的流，会照原样下载并提示。
2. **未登录/风控场景**：小红书、B站高清源经常需要 Cookie，可在设置里粘贴；否则可能只解析出低清或失败。B站登录态在 App 内登录一次即可自动保存复用；4K 档还需要大会员账号。抖音走 detail 通道**不必登录**（真机首页 + secsdk 即可），单条约 10~15 秒；若同一条视频反复解析过密，PC 侧风控会弹滑块验证，稍等一两分钟再解析即可。
3. **平台接口会变**：抖音、小红书反爬频繁调整，建议长期使用时部署自建解析接口。
4. **压缩需硬件编码支持**：`AVTranscoder` 依赖设备编码器，极老机型可能不支持 H.264 编码输出。
5. 仅适配 API 26（本机只装了 HarmonyOS 26.0.0 SDK）；如需兼容旧机型，装回对应 SDK 后把 `compatibleSdkVersion` 改为 `'5.0.5(17)'` 一类字符串即可，但 `AVTranscoder` 需要 API 20+。
6. **B站 4K 体积很大**：15 分钟以上的 4K 稿动辄 10GB+，合流还要再读写一遍；建议先试短稿，长稿注意剩余存储。
7. **剪辑按关键帧对齐**：无损剪切起点用 `SEEK_MODE_NEXT_SYNC` 吸到之后第一个关键帧，所以实际片段可能比选区短（关键帧间隔越大越明显）；要精确到帧只能用 `AVTranscoder` 重编码，画质会变，因此不做。
8. **抖音水印只去了一层**：`play` 通道去掉了抖音的角标/昵称水印，但作品本身如果作者把「抖音号」烧在画面里（部分账号默认开启），那串号会跟着原片留下；要彻底清掉得做画幅裁切，而 `AVTranscoder` 不支持 crop，暂不处理。

## 合规

本工具只做链接解析与本地处理，不缓存、不上传任何作品内容。请仅用于个人备份/学习，遵守各平台服务条款与著作权规定，不得用于二次分发或商业用途。

---

## Windows 桌面版

本仓库同时维护 Windows 桌面端（Electron + ffmpeg 内核），源码位于 [`windows/`](windows/README.md)，与鸿蒙版共享版本号和 Release。

- GitHub Releases：<https://github.com/meng587/yingke/releases>
- AtomGit Releases：<https://atomgit.com/ZhangMC666/yingke/releases>
- Windows 安装程序：`yingke-<版本>-win32-x64-setup.exe`，双击运行按向导安装（Windows 10 / 11 64 位，安装到当前用户目录，无需管理员权限，自动创建桌面 / 开始菜单快捷方式与卸载入口）
- Windows 应用内自动更新清单：仓库根目录 [`latest.json`](latest.json)，更新时自动下载安装程序并静默安装重启；便携 zip 保留用于兼容旧版
