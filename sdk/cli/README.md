# 片源开发验证

从 CineIsle 仓库根目录运行。Node 运行时需支持 ESM，实测使用 Node 26。

```sh
node sdk/cli/site.mjs search cycani 葬送的芙莉莲
node sdk/cli/site.mjs search yhdmtv 黑色五叶草
node sdk/cli/site.mjs detail cycani 2964
node sdk/cli/site.mjs detail yhdmtv 3959/153
node sdk/cli/site.mjs detail mutedm 2383
```

命令使用本机 gstack /browse 和单独的临时浏览器会话，不接入日常浏览器。默认工具位于用户目录下的 .agents/skills/browse/dist，可通过 CINE_BROWSE 指定该目录里的可执行文件。需要同目录的 server-node.mjs 和已安装 Chromium 的 Playwright 环境。每次只读一个公开页面，标准输出为一条 Source API JSON 响应，失败返回非零退出码。遇到登录或验证码时停止并返回状态。请勿把包含搜索词的原始响应写入诊断日志。只有主页明确提供的搜索和详情路由可用，未确认的翻页和媒体直链不通过本工具导出。

## 保持 WebView 与 CLI 一致

只修改 sdk/javascript/site-extractor.mjs 中的 inspectSite，使用以下命令更新内置 Dart 脚本并验证。插件清单无法注入额外脚本。

```sh
node sdk/cli/build-site-script.mjs
node sdk/cli/build-site-script.mjs --check
node --test sdk/javascript/site-extractor.test.mjs
cd packages/plugin_engine
dart analyze
dart test
dart --packages=tool/registry-smoke-packages.json tool/source_smoke.dart
```

离线回归使用实测页面结构和项目内三份样本。覆盖 112 条分集页面引用、线路分组、非连续 ID、缓存、门禁、超时和并发取消。成功读取详情不等于真实视频达到首帧，媒体验证与速度判定由播放器宿主负责。

