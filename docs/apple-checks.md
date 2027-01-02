# Apple 平台验证

iOS 设备版、iOS 模拟器和 macOS 分别使用独立的 GitHub Actions 作业，每个作业最多运行 60 分钟。项目部署目标为 iOS 15、macOS 12，实际构建环境需要兼容 Flutter 及 Xcode。

## 运行

在 [Apple](https://github.com/ss-sola/CineIsle/actions/workflows/apple.yml) 中选择 Run workflow 可按需复测。`Platform to check` 默认选 `Both`，运行全部三个作业。也可以选择 `macOS`、`iOS`、`iOS device` 或 `iOS simulator`。选择 `iOS` 时，模拟器和设备版并行验证。默认的 `Auto` 使用 `macos-26` 构建 macOS，使用 `macos-26-intel` 运行两个 iOS 作业。某类机器排队超时后，可手动指定其他架构重试受影响的平台。

[PR verification](https://github.com/ss-sola/CineIsle/actions/workflows/verify.yml) 运行全部三个作业。Flutter 下载与 SHA-256 校验、解压与工具链检查分步计时。模拟器在应用编译完成后启动，避免与 Xcode 争用资源。合入 `dev/master` 后不再额外构建。发布时始终重新制作并验证带版本号的 DMG 和 IPA。若发布提交的文件树与已通过检查的 PR 完全一致，复用该 PR 的模拟器和 macOS Flutter 测试结果，否则重新执行。

## 安装与验证

在运行详情页的 Artifacts 下载对应文件，解压外层 ZIP。合入 `master` 自动打标签或从 `dev/master` 推送补丁标签时，Apple 构建由 [Release 工作流](https://github.com/ss-sola/CineIsle/actions/workflows/release.yml) 调用。发布构建的测试包在对应的 Release 运行中下载。测试包保留 14 天，包内附 SHA-256 校验清单。

### Mac

`CineIsle-macOS` 中的 `CineIsle-macOS.dmg` 是临时签名、未经公证的测试包。打开镜像，将 CineIsle 拖入 Applications 后启动。README.txt 列出镜像中的 CPU 架构。若系统阻止运行，请先确认来源与校验值。有关系统提示和允许打开可信应用的条件，参见 [Apple 官方说明](https://support.apple.com/102445)。不需要关闭系统安全保护。面向公众的标准分发需要 Developer ID 签名和公证。

工作流验证镜像、挂载、复制应用、复核代码签名，并从副本启动应用。云主机启动验证不覆盖下载后 Gatekeeper 在用户设备上的全部检查。

### iPhone 和 iPad

`CineIsle-iOS-unsigned` 中的 `CineIsle-iOS-unsigned.ipa` 含 iOS 设备版 ARM64 应用，不能直接点击安装。设备持有人需要在自己的设备上取得有效的 Apple 开发签名和描述文件。使用 Windows 的个人开发者可以参考 [AltStore Classic 的 Windows 安装指南](https://faq.altstore.io/altstore-classic/how-to-install-altstore-windows)，用自己控制的 Apple 账号在本机完成签名。免费个人签名通常需每 7 天刷新。请勿把密码或验证码发给项目维护者。

模拟器作业独立编译、安装、启动应用并上传 `iphone-startup` 截图。工作流核对启动进程，并等待屏幕内容区出现非空白画面。该检查不能代替功能测试或播放首帧验证。模拟器结果无法证明用户设备已经签名或可以直接安装。若要免去个人重签，需要开发者账号和适用的 Apple 分发渠道。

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
