# CineIsle 播放器

在应用启动时先调用 `WidgetsFlutterBinding.ensureInitialized()`、`initializeCinePlayer()`。用 `Navigator.of(context).push(buildPlayerRoute(request))` 打开播放页。桌面宿主可以把窗口管理器的全屏切换方法传给 `PlayerRequest.onScreenMode`。

- 远程播放必须提供 `source` 及受信的清单。解析回调 `resolve` 可接入注册表的取消和缓存策略。只接受媒体目标，拒绝网页与浏览器内存资源。
- 媒体网关只监听 IPv4 回环地址。每个候选会话有独立随机路径。上游由 `PublicHttp` 检查主机和重定向。HLS 根清单、子清单、分片和字幕各自校验。移动端应仅允许本应用访问回环 HTTP，不要全局关闭 HTTPS 策略。
- `localFile` 只由宿主查询可信的完成记录，不接受插件提供的任意文件路径。当前支持本地 MP4。预览模式独立计时，不发出网络请求，也不写入真实速度事件。
- Android 的在线 HLS 在没有额外挂载字幕时使用 Media3。宿主的 HlsOutputs 绑定本机随机路径以及每个播放器独立的纹理，只有 onRenderedFirstFrame 和有效尺寸才能报告首帧。其他媒体、外部字幕、离线文件和桌面继续使用 media_kit。验收还会单独检查时钟推进。
- 切集时保留暂停的原画面，候选解码器先静音，确认可用后才交接。这样可以回退到原集，切换时也会短暂持有两份播放器资源。低内存机型需实测。
- 系统允许时请求横向显示，否则在竖向视口内整体旋转播放器。退出全屏释放方向锁。若应用默认限制竖屏，请通过 `MobileScreenMode(restoreOrientations: ...).set` 传入应用原策略。
- F 切换全屏，E 打开选集，Esc 先关闭浮层再退出全屏，空格播放或暂停，左右方向键跳转 10 秒。鼠标和触摸均可操作控制栏。

## 启动和重试

网关会合并同一集的并发清单请求，先完成完整的 URL 和重定向校验，再缓存改写后的点播清单。切集后优先新集。对短分片顺序请求最多提前准备一个响应。尚未验证的 HTTP 状态、偏移和内容不会直接交给播放器。收到 4xx 时 Android 内核停止对同一资源反复重试，交由播放会话处理。

## 原站验证与流媒体

`PlayerRequest.onChallenge` 只响应用户点按。验证取消时保留原线路和剧集，验证结束后使用新的播放尝试重新解析。登录与验证码未完成时不产生速度样本。`builtIn` 和 `replicaFor` 由宿主注入，外部清单没有控制权。

仅支持 [协议 3.4](../../docs/source-api.md) 的静态 DASH 子集。首播不传零秒起点，避免解码器对开头的重复定位。断点续播仍传递实际起点。脚本 `apps/player/tool/open_frame_check.dart` 是独立 Windows 诊断入口，不在用户应用启动链路内。

## 验证

在包目录执行 `flutter test --no-pub` 和 `dart analyze`。另可用 `dart run tool/verify_media.dart <ffmpeg 路径>` 本地生成纯色无声视频并独立解码 MP4、本地文件、两层 HLS 和 TS 分片。该检查不访问真实站点。

组件测试使用隔离控制器，离线网关检查使用 FFmpeg。Android、iOS、Windows、macOS 仍需分别验证真实播放器首帧、音频焦点、系统方向锁、窗口全屏与弱网恢复。
