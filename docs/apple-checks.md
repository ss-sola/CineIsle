# Apple 平台验证

iOS 设备版、iOS 模拟器和 macOS 分别使用独立的 GitHub Actions 作业，每个作业最多运行 60 分钟。项目部署目标为 iOS 15、macOS 12，实际构建环境需要兼容 Flutter 及 Xcode。

## 运行

在 [Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml) 中选择 Run workflow 可按需复测。`Platform to check` 默认选 `Both`，运行全部三个作业。也可以选择 `macOS`、`iOS`、`iOS device` 或 `iOS simulator`。选择 `iOS` 时，模拟器和设备版并行验证。默认使用 `macos-26-intel`，也可选择 `macos-26` 在 Apple 芯片上运行。某类机器排队超时后，可单独重试受影响的平台。涉及应用、共享模块或 Apple 流程的变更会在主分支与拉取请求中触发验证。

- macOS 构建 Release 应用，启动并检查进程，运行 Flutter 测试。
- iOS 构建模拟器应用，安装到临时 iPhone 模拟器，启动并捕获画面。设备版作业从干净目录单独编译无签名 Release 应用，并核对实际可执行文件包含 arm64 架构。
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

## 耳机断开时暂停

1. 打开「设置 → 播放偏好」，确认「耳机断开时暂停」默认开启。
2. 分别用有线耳机和蓝牙耳机播放，断开当前输出，确认视频暂停、进度停止且音量设置未变。接回后应保持暂停，点播放才继续。
3. 在首帧等待、换线、拖动定位、测速和下一集倒计时中分别断开。不得在加载结束时或倒计时后自动外放。
4. 暂停时重复插拔、仅插入耳机、移除未在使用的音频输出，不应触发恢复播放。关闭开关并重启后，确认偏好持久化。
5. 记录系统和驱动是否能区分耳机与扬声器。模拟器与持续集成测试无法替代实体设备的拔插和蓝牙验证。
