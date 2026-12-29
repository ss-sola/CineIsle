# Apple 平台验证

iOS 与 macOS 使用独立的 GitHub Actions 作业。项目部署目标为 iOS 15、macOS 12，实际构建环境需要兼容 Flutter 及 Xcode。

## 运行

在 [Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml) 中选择 Run workflow 可按需复测。涉及应用、共享模块或 Apple 流程的变更会在主分支与拉取请求中触发验证。

- macOS 构建 Release 应用，启动并检查进程，运行 Flutter 测试。
- iOS 构建模拟器应用，安装到临时 iPhone 模拟器，启动并捕获画面。另做不签名的设备版编译检查。
- 日志中的编译、启动、测试结果分别记录。无签名产物不能直接安装到真机。

## 本地开发

在 Mac 上按 [Flutter iOS 指南](https://docs.flutter.dev/platform-integration/ios/setup) 和 [macOS 指南](https://docs.flutter.dev/platform-integration/macos/setup) 配置开发环境。在 `apps/player` 中运行以下命令。

```sh
flutter doctor -v
flutter pub get --enforce-lockfile
flutter build macos --release --no-pub
flutter build ios --simulator --debug --no-pub
flutter build ios --release --no-codesign --no-pub
```

在 Xcode 打开 `ios/Runner.xcworkspace`，选择团队和测试设备后运行。使用自己的 Bundle ID 和签名配置。不要提交私钥、证书或签名描述文件。

## 真机检查

使用有权播放的媒体检查首帧和持续播放、全屏切集与旋转、后台恢复、耳机拔出与蓝牙断连、拖动恢复、下载及离线回放。记录操作时的系统版本、设备型号、构建版本和结果。请勿上传登录数据、带令牌的 URL 或个人观看记录。
