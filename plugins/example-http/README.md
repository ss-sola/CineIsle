# 自建 HTTP 片源示例

每个插件是一个清单文件。界面只导入 HTTP 适配器的清单，适配器代码运行在内容提供者自己的服务上。示例里的 example.org 为占位域名，不提供真实节目。

## 运行接口示例

在仓库根目录使用 Node.js 22 或更高版本。

```powershell
node --test scripts/qa/source-example.test.mjs
node plugins/example-http/server.mjs plugins/example-http/manifest.json plugins/example-http/catalog.example.json
```

本地联调服务只监听 127.0.0.1:8175，没有访问控制。仅可提供你有权向所有使用者提供的内容。请勿暴露私人文件、长期令牌或私有内容。线上服务需自行处理访问控制和授权，示例不自动部署。

| 路由 | 输入 | 内容 |
|---|---|---|
| GET /v1/manifest.json | 无 | 片源描述和域名权限 |
| POST /v1/search | keyword、page | 标题和影片 ID，单页最多 25 项 |
| POST /v1/detail | videoId | 线路、剧集元数据，不泄露媒体地址 |
| POST /v1/play | videoId、lineId、episodeId | 会话使用的 HTTPS MP4 或 HLS 地址 |

## 接入应用

1. 复制 manifest.json，修改 id、name、baseUrl 和精确域名列表。复制 catalog.example.json 并填入自己获准使用的媒体。每集的 id 需要稳定，不能使用链接代替。
2. 在受信任的公开 HTTPS 域名提供上述清单和接口。客户端拒绝纯 HTTP、内网和未声明域名。示例的回环服务只供本地接口验证，不能作为客户端安装地址。
3. 在「片源 → 添加片源」粘贴新清单或其 HTTPS URL，也可本地选择 JSON 文件。检查域名和权限后确认安装，再到首页搜索。
4. MP4 的离线保存需要清单 capabilities 包含 download，且该集的播放结果 downloadAllowed 为 true。续传需要强 ETag、正确的 Content-Length 与 Range 支持。HLS 当前支持播放，暂不下载。

