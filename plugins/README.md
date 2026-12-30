# 网站片源插件

一个网站对应一个 JSON 文件。播放器不携带网站地址表、示例影片或影片索引。`plugins/distribution.json` 只用于生成单独的插件包，不进入客户端编译产物。

### 最低要求

新清单只声明接口和站点规则，不再填写 `permissions`。`capabilities` 必须按顺序声明 `search`、`detail` 和 `play`。网站插件须提供搜索路径、详情和播放前缀以及提取作品、分集与媒体所需的规则。播放结果须给出真实媒体地址。参考 [樱花动漫插件](yhdmtv/plugin.json) 和 [HTTP 接口清单](example-http/manifest.json)。

安装时本地检查接口和规则，不试播。使用 HTTPS 地址导入时只下载清单。搜索、详情、播放分别在用户发起对应操作时校验。站内请求以 `baseUrl` 为准，媒体、封面和字幕可以使用公网 HTTPS CDN。旧版可播放插件可以读取，新版导出不带旧权限表。

### 安装

- 0.7 起在「片源 → 添加片源 → 选择 JSON 或 ZIP」选一个发布包或多个本地 JSON。点插件名核对来源和功能，只勾选信任的项目，再点「安装并启用」。取消不会写入插件。
- 主程序只读取 ZIP 中的 JSON，不按包内路径解压。单次最多 64 个文件、64 份清单、128 个归档条目。输入和展开的清单总量各上限 4 MiB。单份清单上限 256 KiB。不支持加密、分卷、嵌套和带链接的 ZIP。已安装的插件保留原文件。相同 ID 的不同内容发生冲突时不自动选用任何一份。
- Windows 也可把单独的 JSON 放入 `cineisle.exe` 同级的 `plugins` 后重启。不要把多份相同 ID 的文件放在同一目录。
- 应用内移除后，插件文件增加 .disabled 后缀，恢复前确认同一 ID 没有其他安装。停用只修改应用设置。
- 每份插件不大于 256 KiB。扫描时只认顶层普通 JSON 文件。非法文件独立跳过。HTTP 接口清单仍可直接安装，详见 [接口示例](example-http/README.md)。

### 当前网站插件

| 文件 | 可用范围 |
|---|---|
| [yhdmtv/plugin.json](yhdmtv/plugin.json) | 搜索、详情、选集、HLS。重复的搜索标题保留不同版本 |
| [dm27/plugin.json](dm27/plugin.json) | 1.1.0，路径式检索、分线路选集和公开 HLS 播放字段 |
| [fcdm/plugin.json](fcdm/plugin.json) | 风车动漫 P，www.fcdmcb.top，标题检索、多线路选集、公开 HLS 播放字段 |
| [dm530/plugin.json](dm530/plugin.json) | 风车动漫 530，dm530.in，保留原站单一集单中每集不同的线路编号，读取同站播放框指向的公开 HLS |

`cycani`、`mutedm`、`tvtfun` 和 `wydm` 保留为开发样本。前两者受登录或验证流程影响，未随包分发。WY 测试中出现访问受限，未列入发行清单。旧的 manifest.json 文件、开放目录数据和 docs 里的标准化片段仅用于协议回归，不会由播放器自动载入。

### 网站插件格式

最外层只接受 `manifest` 和 `rules`。完整可运行的例子见 [27 动漫](dm27/plugin.json)。不支持 JavaScript、原生二进制模块和可执行表达式。

| 字段 | 作用 |
|---|---|
| manifest | v1 的 web 清单，包含单一 HTTPS 站点、版本、必需能力和三种路由 |
| card / link / name / cover / remark | 搜索结果链接、所属卡片、标题、封面和状态的 CSS 选择器 |
| heading / poster / description | 详情标题、海报和可选简介 |
| videoParts / detailSuffix / searchSuffix | 数字 ID 的路径段数，以及可选的详情和检索路径后缀 |
| episode / episodePath | 分集链接选择器及受限路径模板。只支持 {video}、{line}、{episode} 三个变量。必须与实际页面链接逐一相符 |
| preferredLine / skipEpisode / lineParam | 插件指定的默认线路、排除占位集、原站线路查询参数 |
| documentPlayback | 可选。playerJson 只识别与当前剧集匹配的未加密、零费用、非试看播放字段。frameUrl 只接受本页唯一匹配的同源播放框公开地址。两者均需声明可播放 |
| framePath / singleList | frameUrl 模式的同源路径和分集组织方式。singleList 显式开启时，保留每集的线路标识和分集标识，按原站统一列表展示 |
| firstPartyFrames | 是否观察同源嵌入播放器。跨站内嵌页不读取 |
| segmentOrigins | 声明 HTTPS 65 端口供分片使用，分片主机可切换。不影响接口、清单、密钥或图片请求 |
| autoSearch / loginPath / captchaPaths | 是否参与自动搜索，同源登录与验证路径。只允许在用户主动操作时打开原站 |

0.5.0 起支持 `/{video}-{line}-{episode}.html` 形式的数字路径。启用 documentPlayback 的页面由宿主用只读 HTTPS 请求解析，仅读取已公开的结构化内容，无需启动网页播放器。拒绝未获授权的域名、收费、试看、加密配置、身份验证或跳转。插件不得下发可执行代码。跨站媒体始终由宿主校验。

### 验证和发布

在仓库根目录运行 `node scripts/qa/offline.mjs --types`、`node scripts/qa/parity.mjs` 及 `.\scripts\qa\workspace.ps1 -Preview`。每个发布插件至少核对实际页面、分集 ID 和访问限制。只有原生播放器报告有效画面且进度前进才算播出。禁止把登录表单、播放器外壳、blob、跳转或网络状态码当成成功。

应用不接收插件指定的 Cookie、脚本、私有请求头或播放器命令。播放地址只保存在会话中。播放器从 0.8 开始使用插件已有的 `play` 接口保存点播内容。无需在网页插件中添加 `download`，也不接受新的执行脚本。不再接受仅检索插件。`downloadAllowed` 保留为旧版独立授权接口的声明。宿主普通点播的媒体保存与密钥授权分开，`false` 不授予加密密钥离线使用权。直播不支持整集下载。受保护的点播可按支持的清单格式保存服务器提供的原始密文，不请求 DRM 许可。标准 HLS AES-128 点播不需要新增插件字段。宿主只在用户发起下载时读取被选中轨道的授权，密钥服务需要用 HTTP max-age 或 Expires 明确有效期。密文和授权分开保存。缺少可缓存的授权时，可保留原始密文，标注未验证离线播放。插件不得携带密钥、Cookie 或自行指定本地路径。请遵守服务条款和内容许可。
