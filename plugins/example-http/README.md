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
| GET /v1/manifest.json | 无 | 片源描述、接口地址和能力声明 |
| POST /v1/search | keyword、page | 标题和影片 ID，单页最多 25 项 |
| POST /v1/detail | videoId | 线路、剧集元数据，不泄露媒体地址 |
| POST /v1/play | videoId、lineId、episodeId | 会话使用的 HTTPS MP4 或 HLS 地址 |

## 接入应用

1. 复制 manifest.json，修改 `id`、`name` 和 `baseUrl`，保留 `search`、`detail`、`play` 三项核心能力。复制 catalog.example.json 并填入自己获准使用的媒体。每集的 id 需要稳定，不能使用链接代替。
2. 在受信任的公开 HTTPS 域名提供上述清单和接口。接口请求使用 `baseUrl` 所在站点，媒体、封面和字幕可使用其他公网 HTTPS 域名。示例的回环服务只供本地接口验证，不能作为客户端安装地址。
3. 在「片源 → 添加片源」粘贴新清单或其 HTTPS URL，也可本地选择 JSON 文件。确认来源后安装。安装时只校验接口声明和规则，首次搜索与播放时再访问接口。
4. 播放器复用 `play` 返回的媒体地址保存可离线的 MP4 和 HLS 点播内容，无需单独实现下载接口。`downloadAllowed: false` 会禁用旧版独立授权及加密密钥的离线存储。若服务需要控制媒体访问，应在服务端执行授权策略。受保护的点播可保存原始密文，播放仍需对应授权。直播不支持整集下载。支持正确的 `Range`、长度和强 `ETag` 有助于 MP4 断点续传。

示例还演示了旧版 MP4 显式授权。只有声明 `download` 能力的 HTTP 插件可以为 MP4 返回 `downloadAllowed: true`。HLS 播放结果请省略此项或使用 `false`。协议字段见 [Source API v1](../../docs/source-api-v1.ts)。

