# 映刻发版前回归（桌面端）

两条闸门：

1. `npm run test:backend`：用内置 ffmpeg 实际编码，覆盖剪辑、压缩、转格式、裁剪、封面、拼接、水印，以及编辑器全量导出（多段/倍速/裁切/镜像/滤镜/文字/画中画/BGM、旋转、480p 缩放、留缝黑场、多路画中画、旋转文字、16:9 裁切）。
2. `npm run test:parsers`：34 源站路由识别全量校验 + `live:true` 用例联网解析回归（`scripts/parser-fixtures.json` 维护固定测试链接；`--offline` 仅跑路由，`--only bilibili,youtube` 可单测）。

一条命令：`npm run preflight`。联网用例受当前网络影响（如无法直连 YouTube/Tumblr 会报对应错误），发版机需具备对应网络/代理条件。
