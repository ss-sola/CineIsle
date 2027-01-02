# 映屿开发与发布指南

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

在已安装 FFmpeg 的 Windows 开发机，可执行 `./scripts/qa/native-frame.ps1 -VerifyHeadphones`、`./scripts/qa/offline-hls.ps1`、`./scripts/qa/native-frame.ps1 -VerifyFloating` 和 `./scripts/qa/progressive.ps1`。脚本使用临时生成的无声视频检查真实首帧、模拟断开后的停帧和手动恢复，不操作本机音频设备。

CI 使用本地测试数据，不依赖第三方站点在线。真实设备还需检查音频路由、旋转、解码、缓冲和离线回放。

开发测试包可从 [PR verification](https://github.com/ss-sola/CineIsle/actions/workflows/verify.yml) 对应运行的 Artifacts 下载。需要重建时可以手动运行 [Android and Windows](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml) 或 [Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml)。只需插件时运行 `python scripts/package_plugins.py --output out`。macOS 和 iOS 构建与签名见 [Apple 验证流程](docs/apple-checks.md)。

## 分支与合并

默认分支是 `dev/master`。新功能使用 `feature/*`，修复使用常驻分支 `feature/test`。两个长期分支均禁止直接推送、强制推送和删除。仓库的 [GitHub 规则集](https://github.com/ss-sola/CineIsle/settings/rules) 要求通过以下检查。

| PR 目标 | 要求 | 合并方式 |
| --- | --- | --- |
| `dev/master` | `CineIsle / lint, test, types and build`，一次审批，新提交使旧审批失效 | 建议 Merge commit，也允许 Squash 和 Rebase |
| `master` | 同一项 CI 检查，加上 `release-source` 确认来自本仓库的 `dev/master` | 仅 Squash and merge |

[PR verification](.github/workflows/verify.yml) 汇总 Dart 静态分析、TypeScript 契约检查、测试、发布计划及 Android、Windows、macOS、iOS 构建。文档 PR 也会运行。管理员仅可在开发 PR 中豁免审批，仍需通过 CI。仓库允许按 PR 启用自动合并，保持全局自动删除分支关闭。

PR 创建、推送新提交、重新打开或更改目标分支时执行全套检查。草稿创建时已经检查，转为待审或只改标题、描述不会重建，也不会替代原有的必需检查。合入 `dev/master` 后不再自动重复构建五个平台作业。

公开仓库需要一条 [Actions 事件策略](https://docs.github.com/en/actions/reference/security/securely-using-pull_request_target#default-policy-for-pull_request_target)。`Master source verification event` 仅允许 [release-source.yml](.github/workflows/release-source.yml) 使用 `pull_request_target`。该工作流从默认分支读取，仅检查 GitHub 提供的 PR 信息，不检出提交者的代码。规则集要求的作业名是 `release-source`，它还会向预合并提交报告 `CineIsle / master source` 状态。

[分支清理](.github/workflows/branch-hygiene.yml) 只删除本仓库已合入 `dev/master` 的普通 `feature/*` 远端分支。分支头必须与合入时一致，且原提交已包含在远端 `dev/master` 中。若分支有新提交，或 Squash、Rebase 后无法确认祖先关系，保留分支供人工核对。始终保留本地和远端的 `feature/test`。

自动清理由 `pull_request.closed` 触发。如果合并时未能执行，在 [Branch hygiene](https://github.com/ss-sola/CineIsle/actions/workflows/branch-hygiene.yml) 选择 Run workflow，指定 `dev/master` 并填写已合入的 PR 编号。补跑从 GitHub 重新读取 PR，执行相同的删除前检查。

本地清理时，先切回 `dev/master`，运行 `git fetch origin --prune` 和 `git merge --ff-only origin/dev/master`。用 `git branch --merged origin/dev/master --list 'feature/*'` 确认本次 PR 的分支在列表中，再用 `git branch -d feature/分支名` 删除该分支。

## 发布版本

版本号为 `X.Y.Z`。按远端标签所指提交判断所属分支。首次启用时，`master` 上已有的稳定版 `v0.9.7` 是起点。新流程合入 `dev/master` 后可按需发布补丁。首次向 `master` 发布时，合入后的 [Release 工作流](https://github.com/ss-sola/CineIsle/actions/workflows/release.yml) 会自动创建新版本。标签推送执行的是标签所指提交中的工作流，不要在早期提交上新建发布标签。

| 目标 | 允许的版本变化 | 触发方式 |
| --- | --- | --- |
| `master` | 提高主版本或次版本，补丁号归零 | 本仓库 `dev/master → master` 的 PR 通过检查并 Squash 合并后自动打标签 |
| `dev/master` | 保持当前主版本、次版本，仅提高补丁号 | 按需推送标签。普通开发合并不创建标签，也不发布 |

### 发布主版本或次版本

1. 维护 [更新记录](CHANGELOG.md)，用一到三条短句概括本次用户能感知的变化。已知版本号时将「未发布」改为对应的版本标题，例如 `## 0.10.0`。发布后归档该节，下一个版本再写新的「未发布」。
2. 从本仓库的 `dev/master` 向 `master` 发起 PR。默认将上一条 `master` 稳定标签的次版本加一，例如 `0.9.7 → 0.10.0`。也可在发起发布 PR 前将 `apps/player/pubspec.yaml` 设成更高的次版本 `X.Y.0` 或主版本 `X.0.0`，如 `1.0.0+19`。构建号不参与版本线比较。
3. 检查通过后使用 **Squash and merge**。工作流在新的 `master` 提交上创建 `vX.Y.0`，在同一轮运行里完成构建和发布。每次合并都会发版，无需再手推标签。若失败，重跑原工作流。已存在且属于同一提交的同名标签会复用，冲突标签不会被移动。
4. 必要时通过 Merge commit PR 将 `master` 合回 `dev/master`，同步共同祖先。这个操作不会自动发补丁版。

### 按需发布补丁

以当前版本线为 `0.9`、上一版为 `0.9.7` 为例，确认 `origin/dev/master` 仍是要发布的提交，再执行以下命令。若 `master` 已发布 `0.10.0`，则从 `0.10.1` 开始。

```sh
git fetch origin --tags
git log -1 --oneline origin/dev/master
git tag -a v0.9.8 origin/dev/master -m "CineIsle 0.9.8"
git push origin refs/tags/v0.9.8
```

### 构建与发布检查

- 版本标签兼容带或不带 `v` 的写法，同一版本只能使用一种。预发布后缀（如 `-rc.1`）不改变分支归属，也不能代替 `master` 合并后的稳定标签。
- 发布计划要求标签指向对应分支的最新提交。通过后，补丁构建期间允许 `dev/master` 正常合入新提交。签名前和发布时仍核对原提交在开发分支历史中、版本线有效且标签没有移动。`master` 仍须保持在原发布提交。不要强推或移动版本标签。
- 发布时只复用本仓库已合并 PR 的检查结果。[核对脚本](scripts/qa/verified_pr.py) 检查合并提交、目标分支、PR 头提交及最近一次对应的成功运行，要求必需检查记录的预合并 Git 文件树与发布提交完全一致。匹配后跳过重复的 Dart 分析、工作区测试和 iOS 模拟器验证。无法核实、记录过期或手动演练时执行完整的相应检查。
- 所有版本包都从发布提交重新构建，写入发布版本。保留依赖锁检查、插件包测试、Windows 增量更新测试、安装包验证、签名和发布前复核。发布流程不下载 PR 产物。Apple 测试包独立生成，不阻塞 Android 和 Windows 的公开发布。
- 标签确定应用版本名。Android Release 的基础 `versionCode` 采用 `10000 + Release 工作流的运行序号`，由 Flutter 加上架构偏移。同一次作业重跑保留序号，新发布序号递增。请勿重置该工作流计数器。Windows 保留 `pubspec.yaml` 中的构建号。
- Android 和 Windows 分别构建并测试。两端插件内容一致，Android 签名、Windows 更新清单签名、版本和附件校验都通过后，上传到草稿。复核远端 SHA-256 与标签提交后再公开。重复执行不会替换已公开版本。
- 签名完成后，[补丁生成脚本](scripts/release_patches.py) 从本仓库最近的 100 个发布记录中选择低于目标版本的最新稳定版。它按平台、Android 系统代际和 ABI 分别下载并校验对应旧包，只附加比完整包小的补丁，如 `CineIsle-Windows-x64-from-0.9.7.patch`。旧版不可用时仍发布完整包。所有附件列入 `SHA256SUMS.txt`，发布作业独立核对构建作业传入的清单摘要。
- 在 Actions 的 Release 页面选择 Run workflow 默认为普通演练。需要验证固定签名时，只能在 `master` 分支上留空 `preview_tag` 并勾选 `verify_signing`。检查 `CineIsle-Release` 产物即可。两类手动运行都不创建标签或 Release。

### 验证增量更新

增量回归测试可在 Windows 工作区完成依赖解析后执行 `python -m unittest scripts.qa.test_release_patches`，需要 Dart、OpenSSL 和 .NET Framework 编译器。用 `dart apps/player/tool/verify_apk_patch.dart 旧版.apk 更新.patch 新版.apk` 可在临时目录独立验证还原结果，不会执行安装。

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

## 许可与内容来源

项目自有代码采用 [Apache License 2.0](LICENSE)。依赖及第三方素材的权利由各自的许可和权利人保留。插件接口与测试示例不授予对第三方网站、影视作品或其他内容的使用或分发权。请仅连接可信、授权的来源，并遵守适用的服务条款。
