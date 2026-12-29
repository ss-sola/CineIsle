# CineIsle · Windows 直放验证

本机开发用，依赖现有 Node 26、gstack /browse、Playwright 浏览器、Windows PowerShell x86 和 D:\desk\vlc 中的 32 位 VLC 3。仅供目前三份受信任的固定清单，不能加载任意第三方清单。临时媒体地址可能随时间失效。

在该目录的 PowerShell 中运行以下命令，使用 MuteFun 的 M2 第 1 集。输入参数为样本集数，由适配器查询对应分集 ID。

```powershell
.\start.ps1 -Source mutedm -Line 2 -Episode 1
```

F 切换全屏，E 打开或收起右侧选集面板。选择其他剧集后原窗口保持全屏，选中当前集不重复请求。Space 暂停或恢复，左右键跳转，Esc 依次收起面板、退出全屏、关闭窗口。加 -Probe 静音、无窗口，检测到视频输出和时钟推进后退出。Source 可选 mutedm、yhdmtv、cycani，后两者只支持 Line 1。次元城当前需要登录。样本为同一作品第一季，共 28 集。不同网络和网站状态会影响结果。

此前通过 -Probe 模式验证过部分远端样本。新版本使用自制的无声测试片，在隐藏窗口中用 VLC 验证了第 3、9、28 集切换流程，未对远端片源做完整可见窗口的连续播放验证。开发工具按次启动本机浏览器获取会话地址，存在冷启动延迟。仅在宿主内存和进程标准输入传递地址，不要将访问日志、签名地址或调试目录公开。浏览器自身可能写入临时日志。不要将数据样本中的网页地址直接传入播放器。

执行 node --test ../../sdk/javascript/direct-play.test.mjs ../../sdk/javascript/playback-speed.test.mjs session.test.mjs 可离线检查接口和速度规则。探测、模拟和网页访问不计入评分。本机测试入口不采集生产用户观看数据。

