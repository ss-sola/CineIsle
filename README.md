# CineIsle · 映屿

[![Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml/badge.svg)](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml)
[![Android and Windows](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml/badge.svg)](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

映屿是一款用 Flutter 开发的跨平台播放器。片源以独立插件安装，播放器管理播放会话、历史、收藏、离线任务和全屏交互。主程序没有预装网站或片库。

## 使用

- 在「片源 → 添加片源」中选择可信的本地 JSON 或插件 ZIP。安装阶段检查接口和规则。主动搜索和播放时才访问对应服务。
- 同名结果支持并行测速，按实际首帧及播放进度判断是否可用。点击集数直接播放。支持在全屏中选集、换线、调节音量和倍速。
- 控制栏显示时可拖动进度条。隐藏后，屏幕底边保留已播放与已缓冲进度。识别条件充分时可跳过 HLS 点播中的插播片段。
- 播放时拔出有线耳机或断开蓝牙耳机会自动暂停。重新连接后点播放继续，可在「设置 → 播放偏好」中关闭。识别取决于系统和音频驱动报告的输出类型。
- 播放页点「悬浮播放」即可回到应用内浏览。拖动视频后松手会吸附到近侧边缘。可暂停、切到下一集、关闭或还原，继续使用同一个播放会话。切到其他应用时遵守系统后台暂停规则。
- 播放器顶部的「画质增强」开关（窄屏为 HD 图标）默认关闭。支持的设备可在播放或暂停时切换，选择保存在本机，不修改片源和下载文件。
- 最多同时下载 3 集，每集最多 4 路分片。播放起步和拖动恢复优先。任务完成或暂停后，排队的下一集自动补位。
- 从 0.9.5 起，打开播放器后就能点「悬浮播放」或「下载」，无需等待首帧。换集和换线时，下载面板默认选中正在加载的目标。
- 在「下载 → 进行中」点「边下边播」，也可以在播放页把当前集加入队列。右上角显示下载百分比。播放优先读取同一线路的已就绪数据。拖动时优先补相应分片，暂时读不到时继续尝试在线播放。暂停的任务点「继续并播放」会恢复下载。
- 「设置 → 下载设置 → Wi-Fi 下自动续传」默认开启。应用重启、恢复前台或网络重新连上 Wi-Fi 后，继续此前中断的任务。手动暂停、已停用片源和非网络类错误需要用户处理。Wi-Fi 切到移动网络时自动暂停，仍可手动继续。
- 「设置 → 运行日志 → 查看日志」可查看最近 500 条本机诊断。关闭记录后停止新增，已有记录可清空。

## 排查运行问题

打开「运行日志」，按错误或警告级别筛选，也可搜索 `HTTP 403`、`TIMEOUT`、片源标识或关联号。点一条记录再选「查看关联」，可以按一次播放或下载查看前后发生的请求、重试及恢复。界面按最新记录优先显示，复制和导出按时间正序排列。

- 记录毫秒时间、模块、请求状态、耗时、片源标识、线路编号、解码器、分片序号、重试次数、文件校验结果、错误码和可用的程序栈位置。正常媒体响应只采集首个同类请求，另记录缓慢请求和失败。HTTP 耗时表示等待响应头的时间，首帧与拖动恢复另行计时。
- 可复制当前筛选结果和单条详情。Windows 和 macOS 支持将结果导出到自己选择的文本文件。导出的副本由用户保管，清空应用日志不会删除已导出的文件。
- 不保存片名、搜索内容、请求头、账号、完整地址、Cookie、授权数据、原始异常消息或绝对文件路径。日志不上传。发布模式的异常有时只能显示类型或错误码，程序位置取决于运行时提供的栈信息。

## 下载保存和离线播放

在详情页或播放器中点「下载」。0.9.4 将媒体数据保存和断网播放状态分开显示。服务器正常提供的普通点播不要求插件实现额外下载接口。旧版独立授权接口保留原有校验。请仅保存有权下载和使用的内容。

- 有效授权允许本机缓存的 HLS AES-128 点播会显示「加密离线 · 仅限本机」和有效期。在「下载 → 已完成」播放。密钥存放在设备安全存储中，下载目录的 `.hlsenc` 和 `.ci-index` 需一起保留。
- 如果没有有效离线授权，仍会保存服务器正常返回的原始加密分片。下载页显示「已保存」和「离线播放未验证」。点「校验文件」可在断网时核对数据和索引。标准 HLS AES-128 还可手动更新授权。密钥不会写入下载目录。
- 支持 HLS 换密钥、独立音轨、加密初始化段及明文与密文混排。带 SAMPLE-AES 或 DRM 声明的 HLS 以及符合固定分片模板的静态 DASH 只按原顺序保存媒体数据和索引，不向许可服务器发请求，不解密，不加入离线播放列表。直播、不支持的清单和服务器拒绝的媒体请求仍会显示具体失败原因。
- Windows 本机测试可运行 `./scripts/qa/offline-hls.ps1`、`./scripts/qa/native-frame.ps1 -VerifyFloating` 和 `./scripts/qa/progressive.ps1`。测试使用 FFmpeg 生成无声样片，不依赖第三方站点。

## 下载

在 [GitHub Releases](https://github.com/ss-sola/CineIsle/releases/latest) 下载安装包和独立插件包。首次使用时，打开「片源 → 添加片源」，直接选择 `CineIsle-plugins.zip` 导入。请勿将 GitHub 的 Source code 压缩包作为插件导入。

| 文件 | 用途 |
| --- | --- |
| [Windows x64 便携版](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Windows-x64.zip) | 完整解压到可写目录，运行 `CineIsle/cineisle.exe` |
| [Android ARM64](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Android-arm64-v8a.apk) | 大多数 Android 手机和平板 |
| [Android x86_64](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Android-x86_64.apk) | x86_64 设备或模拟器 |
| [独立插件包](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-plugins.zip) | 两个平台共用，按需安装 |
| [SHA256SUMS.txt](https://github.com/ss-sola/CineIsle/releases/latest/download/SHA256SUMS.txt) | 核对该版下载文件 |

### Android 升级

- 官方 Release 的 `v0.9.2` 使用旧签名。后续版本的普通 APK 面向 Android 9 及以上，使用项目专用固定证书，携带从原证书迁移的签名轮换证明。使用相同架构的普通 APK 覆盖安装即可，无需先卸载。
- Android 7 和 8 请选文件名含 `7-8` 的兼容包。旧系统不支持证书轮换，首次从 `0.9.2` 换到新签名时需要先备份数据、再卸载旧版。以后的兼容包沿用同一固定证书。
- 普通 Actions 测试构建、第三方改签的 APK 可能使用其他证书。请从 Releases 获取日常使用的正式包，发生签名冲突时不要直接卸载。

### Apple 测试包

在 [Apple Actions](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml) 中下载 `CineIsle-macOS` 或 `CineIsle-iOS-unsigned`。Mac 的 DMG 使用临时签名，未公证。iPhone 的 IPA 需要设备持有人另行签名才能安装。详见 [Apple 使用说明](docs/apple-checks.md)。

开发中的测试包可从 [Android 和 Windows 构建记录](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml) 下载，保留 7 天。只需插件时也可以运行 `python scripts/package_plugins.py --output out`。

## 分支与合并

默认分支是 `dev/master`。新功能使用 `feature/*`，修复使用常驻分支 `feature/test`。两个长期分支均禁止直接推送、强制推送和删除。仓库的 [GitHub 规则集](https://github.com/ss-sola/CineIsle/settings/rules) 要求通过以下检查。

| PR 目标 | 要求 | 合并方式 |
| --- | --- | --- |
| `dev/master` | `CineIsle / lint, test, types and build`，一次审批，新提交使旧审批失效 | 建议 Merge commit，也允许 Squash 和 Rebase |
| `master` | 同一项 CI 检查，加上 `release-source` 确认来自本仓库的 `dev/master` | 仅 Squash and merge |

[PR verification](.github/workflows/verify.yml) 汇总 Dart 静态分析、TypeScript 契约检查、测试、发布计划及 Android、Windows、macOS、iOS 构建。文档 PR 也会运行。管理员仅可在开发 PR 中豁免审批，仍需通过 CI。仓库允许按 PR 启用自动合并，保持全局自动删除分支关闭。

公开仓库需要一条 [Actions 事件策略](https://docs.github.com/en/actions/reference/security/securely-using-pull_request_target#default-policy-for-pull_request_target)。`Master source verification event` 仅允许 [release-source.yml](.github/workflows/release-source.yml) 使用 `pull_request_target`。该工作流从默认分支读取，仅检查 GitHub 提供的 PR 信息，不检出提交者的代码。规则集要求的作业名是 `release-source`，它还会向预合并提交报告 `CineIsle / master source` 状态。

[分支清理](.github/workflows/branch-hygiene.yml) 只删除本仓库已合入 `dev/master` 的普通 `feature/*` 远端分支。分支头必须与合入时一致，且原提交已包含在远端 `dev/master` 中。若分支有新提交，或 Squash、Rebase 后无法确认祖先关系，保留分支供人工核对。始终保留本地和远端的 `feature/test`。

自动清理由 `pull_request.closed` 触发。如果合并时未能执行，在 [Branch hygiene](https://github.com/ss-sola/CineIsle/actions/workflows/branch-hygiene.yml) 选择 Run workflow，指定 `dev/master` 并填写已合入的 PR 编号。补跑从 GitHub 重新读取 PR，执行相同的删除前检查。

本地清理时，先切回 `dev/master`，运行 `git fetch origin --prune` 和 `git merge --ff-only origin/dev/master`。用 `git branch --merged origin/dev/master --list 'feature/*'` 确认本次 PR 的分支在列表中，再用 `git branch -d feature/分支名` 删除该分支。

## 发布版本

从本仓库的 `dev/master` 向 `master` 发起发布 PR。检查通过后用 **Squash and merge** 合并，每次发布只在 `master` 上增加一条提交。合并不会自动打标签。后续发布如需同步共同祖先，可通过 Merge commit PR 将发布提交合回 `dev/master`。

标签推送会执行其所指提交中的工作流。早期版本没有新的分支校验，切勿在旧提交上新建发布标签。以下命令以新版本 0.9.8 为例，确认 `origin/master` 指向刚合入的发布提交后再推送标签。

```sh
git fetch origin master
git log -1 --oneline origin/master
git tag -a v0.9.8 origin/master -m "CineIsle 0.9.8"
git push origin refs/tags/v0.9.8
```

- [Release 工作流](https://github.com/ss-sola/CineIsle/actions/workflows/release.yml) 要求标签指向当前 `master` 顶端。支持 `v0.9.8` 或 `0.9.8`。同一版本只推送其中一种。`v0.9.8-rc.1` 等带预发布后缀的标签会发布为 Pre-release，不替换最新正式版。
- 标签确定应用版本名。Android Release 的基础 `versionCode` 采用 `10000 + Release 工作流的运行序号`，由 Flutter 加上架构偏移。同一次作业重跑保留序号，新发布序号递增。请勿重置该工作流计数器。Windows 保留 `pubspec.yaml` 中的构建号。
- Android 和 Windows 分别构建并测试。两端插件内容一致，Android 签名、Windows 更新清单签名、版本和附件校验都通过后，上传到草稿。复核远端 SHA-256 与标签提交后再公开。重复执行不会替换已公开版本。
- 在 Actions 的 Release 页面选择 Run workflow 默认为普通演练。需要验证固定签名时，只能在 `master` 分支上留空 `preview_tag` 并勾选 `verify_signing`。检查 `CineIsle-Release` 产物即可。两类手动运行都不创建标签或 Release。

### 应用更新与卸载

Windows 和 Android 的「设置 → 应用更新」可检查新版、查看近期 GitHub 发布记录和选择是否接收预发布版本。启动检查默认开启，自动下载默认关闭，安装需要确认。旧版没有此入口时，需先手动安装一次包含该功能的正式版。更新记录和新版本弹窗按 Markdown 排版 Release 正文，不自动加载图片或跳转链接，不从插件获取安装地址。

- Windows：保留完整便携目录。通过设置或双击 `CineIsleMaintenance.exe` 卸载当前副本；插件、下载、应用支持目录、未知和修改过的文件保留。安装时退出播放器，替换失败时尝试回滚，不要手动删除残留备份。开发目录没有维护程序时不能自动维护。无发布公钥的本地 ZIP 支持卸载，不接受站内安装。
- Android：按系统和处理器自动选择 APK，首次安装可能需要在系统设置允许此来源，返回后再次点安装。签名不兼容时停止；系统卸载会移除应用私有数据，请先备份。

### Windows 发布签名

从 v0.9.7 开始，官方 Windows 便携包中的 `maintenance.sig` 为 `maintenance.txt` 提供 RSA-3072 / SHA-256 签名。维护程序在更新前核对清单、公钥和各文件摘要。首次安装或从旧预览版迁移时，请从官方 Release 手动下载、核对 SHA256SUMS.txt 并完整解压。此机制用于应用内更新，不提供 Windows Authenticode 证书。

使用独立 RSA-3072 密钥（公钥指数 65537）。在受控的离线环境保管 PEM 私钥，勿提交仓库。把 `openssl rsa -in <私钥文件> -modulus -noout` 输出中 `Modulus=` 后的 768 位十六进制值放入 Actions **Variable** `CINEISLE_WINDOWS_RSA_MODULUS`，把未加密 PEM 文件的单行 Base64 放入 Actions **Secret** `CINEISLE_WINDOWS_KEY_BASE64`。限制发布标签和主分支写权限，先执行 `verify_signing` 演练。维护程序内置公钥，仅接受同一发布密钥签名的更高版本，换钥需要手动迁移。正式签名时缺少配置或密钥不匹配会停止发布。`scripts/package_windows.py` 通过 Windows .NET Framework 编译维护工具；CI 在完成 Android 验签后签署 ZIP 内的 `maintenance.txt` 并刷新附件校验和。

官方 Windows 更新公钥的 SHA-256 指纹（以 DER 格式的 SubjectPublicKeyInfo 计算）为 `55f312818e2f3213dd55b6954ce74d51b21a54102f4a54c3734971bcd08d1022`。正式上传前，发布作业还会把收到的 Windows ZIP 与签名作业单独传递的 SHA-256 进行比对。

### 固定 Android 签名

签名步骤从当前仓库的 Actions Secrets 读取下列配置。缺失配置、证书不匹配、轮换记录异常或签名失败时，正式发布立即停止。普通构建、拉取请求和未勾选签名的演练不调用此步骤。

| Secret | 用途 |
| --- | --- |
| `CINEISLE_ANDROID_KEYSTORE_BASE64` | 项目专用 PKCS#12 签名库 |
| `CINEISLE_ANDROID_KEY_ALIAS` | 专用密钥别名 |
| `CINEISLE_ANDROID_STORE_PASSWORD` | 签名库密码 |
| `CINEISLE_ANDROID_KEY_PASSWORD` | 私钥密码 |
| `CINEISLE_ANDROID_LINEAGE_BASE64` | Android 官方轮换证明，只包含公钥证书及证明信息 |

[签名脚本](scripts/sign_android.py) 固定校验当前证书、旧证书及轮换证明的 SHA-256。Android 9 以上的普通包使用 v3 签名，Android 7/8 的兼容包使用新密钥提供 v2 签名。旧调试私钥只在本地生成轮换证明时使用，CI 不需要旧私钥。请保留离线备份，限制发布标签创建权限。不要把签名库或密码提交到 Git。参考 [Android apksigner](https://developer.android.com/tools/apksigner)、[应用签名](https://developer.android.com/studio/publish/app-signing) 和 [GitHub Secrets](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets)。

## 开发

在项目根目录运行以下命令。当前锁文件使用 Flutter 3.50.4 与 Dart 3.14.4 生成。

```sh
cd apps/player
flutter pub get --enforce-lockfile
flutter devices
flutter run
```

Windows 需要 Visual Studio 的桌面 C++ 工具链。Android 需要 Android SDK 与 JDK 21。iOS 和 macOS 原生构建需要 Mac 与 Xcode。详见 [Apple 验证流程](docs/apple-checks.md)。

| 目录 | 内容 |
| --- | --- |
| `apps/player` | 应用、平台工程与业务入口 |
| `packages/core`、`packages/plugin_engine` | 数据模型、清单校验、请求与解析 |
| `packages/player`、`packages/downloads` | 播放器、媒体网关和离线队列 |
| `packages/database`、`packages/ui` | 本机资料库与界面 |
| `plugins`、`sdk` | [插件说明](plugins/README.md)、[接口类型](docs/source-api-v1.ts) 与示例 |
| `scripts/qa` | 离线验收脚本与协议一致性测试 |

## 测试

```sh
node scripts/qa/offline.mjs
node scripts/qa/parity.mjs
dart analyze
(cd packages/player && flutter test --no-pub)
(cd packages/ui && flutter test --no-pub)
(cd apps/player && flutter test --no-pub)
```

在已安装 FFmpeg 的 Windows 开发机，可执行 `./scripts/qa/native-frame.ps1 -VerifyHeadphones`。脚本使用临时生成的无声视频检查真实首帧、模拟断开后的停帧和手动恢复，不操作本机音频设备。

CI 使用本地测试数据，不依赖第三方站点在线。真实设备还需检查音频路由、旋转、解码、缓冲和离线回放。

## 许可与内容来源

项目自有代码采用 [Apache License 2.0](LICENSE)。依赖及第三方素材的权利由各自的许可和权利人保留。插件接口与测试示例不授予对第三方网站、影视作品或其他内容的使用或分发权。请仅连接可信、授权的来源，并遵守适用的服务条款。
