# CineIsle · 映屿

[![Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml/badge.svg)](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml)
[![Android and Windows](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml/badge.svg)](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

映屿是一款用 Flutter 开发的跨平台播放器。片源以独立插件安装，播放器管理播放会话、历史、收藏、离线任务和全屏交互。主程序没有预装网站或片库。

## 使用

- 在「片源 → 添加片源」中选择可信的本地 JSON 或插件 ZIP。安装阶段检查接口和规则。主动搜索和播放时才访问对应服务。
- 同名结果支持并行测速，按实际首帧及播放进度判断是否可用。点击集数直接播放。支持在全屏中选集、换线、调节音量和倍速。
- 控制栏显示时可拖动进度条。隐藏后，屏幕底边保留已播放与已缓冲进度。识别条件充分时可跳过 HLS 点播中的插播片段。
- 授权的点播内容支持分片下载、暂停、校验和续传。受保护、禁止保存或不支持的内容不会作为离线任务合并。

## 获取测试包

打开 [Android 与 Windows 构建](https://github.com/ss-sola/CineIsle/actions/workflows/android-windows.yml)，选择最近一次成功的任务，在 Artifacts 中下载对应平台的压缩包。Android 构建仅用于测试，不使用个人签名密钥。Windows 主程序和插件分别打包。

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

CI 使用本地测试数据，不依赖第三方站点在线。真实设备还需检查音频路由、旋转、解码、缓冲和离线回放。

## 许可与内容来源

项目自有代码采用 [Apache License 2.0](LICENSE)。依赖及第三方素材的权利由各自的许可和权利人保留。插件接口与测试示例不授予对第三方网站、影视作品或其他内容的使用或分发权。请仅连接可信、授权的来源，并遵守适用的服务条款。
