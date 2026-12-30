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
- 授权的点播内容支持分片下载、暂停、校验和续传。受保护、禁止保存或不支持的内容不会作为离线任务合并。

## 下载

在 [GitHub Releases](https://github.com/ss-sola/CineIsle/releases/latest) 下载安装包和独立插件包。首次使用时，打开「片源 → 添加片源」，直接选择 `CineIsle-plugins.zip` 导入。请勿将 GitHub 的 Source code 压缩包作为插件导入。

| 文件 | 用途 |
| --- | --- |
| [Windows x64 便携版](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Windows-x64.zip) | 完整解压到可写目录，运行 `CineIsle/cineisle.exe` |
| [Android ARM64](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Android-arm64-v8a.apk) | 大多数 Android 手机和平板 |
| [Android x86_64](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-Android-x86_64.apk) | x86_64 设备或模拟器 |
| [独立插件包](https://github.com/ss-sola/CineIsle/releases/latest/download/CineIsle-plugins.zip) | 两个平台共用，按需安装 |
| [SHA256SUMS.txt](https://github.com/ss-sola/CineIsle/releases/latest/download/SHA256SUMS.txt) | 核对以上四个文件 |

0.9.2 使用开发签名。未配置固定签名时，Actions 构建使用临时密钥，跨版本可能无法覆盖安装。请先备份数据再处理签名冲突。iOS 与 macOS 的构建和启动验证见 [Apple 检查](docs/apple-checks.md)。

开发中的测试包可从 [Android 和 Windows 构建记录](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml) 下载，保留 7 天。只需插件时也可以运行 `python scripts/package_plugins.py --output out`。

## 发布版本

将版本标签推送到包含 [Release 工作流](https://github.com/ss-sola/CineIsle/actions/workflows/release.yml) 的提交。以发布 0.9.3 为例，在目标提交上运行以下命令。

```sh
git tag -a v0.9.3 -m "CineIsle 0.9.3"
git push origin v0.9.3
```

- 支持 `v0.9.3` 或 `0.9.3`。同一版本只推送其中一种。`v0.9.3-rc.1` 等带预发布后缀的标签会发布为 Pre-release，不替换最新正式版。
- 工作流在临时检出目录中用标签设置应用版本和便携版说明，保留 `apps/player/pubspec.yaml` 中 `+` 后的构建号。如需递增构建号，请在打标签前提交修改。
- Android 和 Windows 分别构建并测试。两端插件内容一致、附件校验通过后，工作流上传到草稿，复核远端 SHA-256 与标签提交后再公开。重复执行不会替换已公开版本。上传中断后可重跑失败的作业，仅补传同一草稿中尚缺的文件。
- 在 Actions 的 Release 页面选择 Run workflow 可演练整个打包流程。手动运行仅生成 `CineIsle-Release` 测试产物，不创建标签，也不发布或修改 Release。

### 固定 Android 签名（可选）

希望后续 APK 能覆盖安装时，可在仓库的 Settings → Secrets and variables → Actions 设置下列 Repository secrets。仅标签触发的发布作业使用这些值，手动演练不读取密钥。

| Secret | 内容 |
| --- | --- |
| `CINEISLE_ANDROID_KEYSTORE_BASE64` | 项目专用 keystore 的 Base64 内容 |
| `CINEISLE_ANDROID_KEY_ALIAS` | 签名密钥别名 |
| `CINEISLE_ANDROID_STORE_PASSWORD` | keystore 密码 |
| `CINEISLE_ANDROID_KEY_PASSWORD` | 密钥密码。与 keystore 密码相同时可省略 |

没有配置时保留开发签名。部分配置、签名或验签失败时停止发布。首次改用新密钥时，既有安装仍可能无法覆盖更新。请妥善保管原始密钥、限制发布标签的创建权限，勿提交 keystore、Base64 内容或密码。参考 [Android 签名说明](https://developer.android.com/studio/publish/app-signing) 和 [GitHub Secrets 指南](https://docs.github.com/en/actions/how-tos/write-workflows/choose-what-workflows-do/use-secrets)。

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
