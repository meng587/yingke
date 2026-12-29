# 解析规则热更新（parser-rules.json）

映刻四端（Windows/macOS、Android、鸿蒙）启动时自动拉取规则包，无需发版即可调整解析行为；网络失败时继续使用本机缓存或内置规则。

## 托管地址

- AtomGit：`https://api.atomgit.com/api/v5/repos/ZhangMC666/yingke/raw/parser-rules.json?ref=main`（优先）
- GitHub：`https://raw.githubusercontent.com/meng587/yingke/main/parser-rules.json`（兜底）

两端响应需一致；发布时直接更新仓库 main 分支根目录的 `parser-rules.json`，应用下次启动（或「我的」页的「更新解析规则 / 更新规则」按钮）生效。

## 规则包格式

```json
{
  "schema": 1,
  "version": "2026.12.23.1",
  "updatedAt": "2026-12-23T15:30:00+08:00",
  "notes": "本次调整说明",
  "platforms": {
    "example": {
      "name": "短视频",
      "zh": "示例站",
      "hosts": ["example.com"],
      "title": ["\"title\"\\s*:\\s*\"([^\"]+)\""],
      "author": ["\"author\"\\s*:\\s*\"([^\"]+)\""],
      "cover": ["\"cover\"\\s*:\\s*\"(https?://[^\"]+)\""],
      "video": ["\"video_url\"\\s*:\\s*\"(https?://[^\"]+)\""],
      "images": ["\"img\"\\s*:\\s*\"(https?://[^\"]+)\""],
      "excludeVideo": ["/ad/", "preview\\.mp4"],
      "excludeImage": ["avatar", "\\.ico"]
    }
  }
}
```

- `hosts`：主机名后缀（`example.com` 同时匹配 `www.example.com`）；已存在平台可借此补充新域名，新平台键可直接获得解析支持。
- `title` / `author` / `cover` / `video` / `images`：正则字符串，取第 1 个捕获组（无捕获组取整个匹配）。命中规则优先于内置提取。
- `excludeVideo` / `excludeImage`：命中的候选 URL 直接丢弃（规则 `video` 命中排除规则也会失效）。
- 单字段最多 100 条、单条正则最长 500 字符；非法正则自动忽略。`schema` 必须为 `1`。
