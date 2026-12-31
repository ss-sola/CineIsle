part of 'shell.dart';

UiSource? _sourceOf(CineIsleController app, String id) {
  for (final s in app.sources) {
    if (s.id == id) return s;
  }
  return null;
}

String _sourceName(CineIsleController app, String id) =>
    _sourceOf(app, id)?.name ?? '片源已移除';

String _retryLabel(CineIsleController app, String id, SourceException? error) =>
    app.canVerify(id, error)
    ? (error!.code == 'LOGIN_REQUIRED' ? '去登录' : '去验证')
    : '重试';

String _errorCode(Object e) => e is SourceException
    ? e.code
    : e is TimeoutException
    ? 'TIMEOUT'
    : 'UNAVAILABLE';

String _message(String code) => switch (code) {
  'QUEUE_BUSY' => '正在更新下载队列，请稍后再试',
  'CHECKPOINT_FAILED' => '部分下载进度未保存，请检查存储空间后重试',
  'DOWNLOAD_DENIED' => '该片源或当前资源不允许下载',
  'PROTECTED_MEDIA' => '此线路使用暂不支持离线保存的加密方式或 DRM',
  'OFFLINE_ENCRYPTED_ONLY' => '原始加密数据已保存，播放仍需对应的授权和播放器',
  'OFFLINE_KEY_NOT_GRANTED' => '未授予密钥离线使用权限，已保留加密分片',
  'OFFLINE_KEY_INVALID' => '离线授权数据无效，请重试或换一条线路',
  'OFFLINE_KEY_STORAGE' => '系统安全存储不可用，请解锁设备后重试',
  'OFFLINE_KEY_NOT_CACHEABLE' => '片源要求不缓存授权，当前仅保留加密数据',
  'OFFLINE_MEDIA_NOT_CACHEABLE' => '此媒体响应不允许离线缓存',
  'OFFLINE_CACHE_UNSPECIFIED' => '片源未提供授权缓存期限，暂无法确认离线有效期',
  'OFFLINE_CACHE_INVALID' => '片源返回的授权期限格式有误，请重试或换线路',
  'OFFLINE_CACHE_EXPIRED' => '片源返回的离线授权已过期，请联网重试',
  'OFFLINE_REVALIDATION' => '此线路要求联网验证授权，无法离线播放',
  'OFFLINE_KEY_EXPIRED' || 'OFFLINE_KEY_MISSING' => '离线授权已到期或缺失，请联网重试，已保留本地文件',
  'LIVE_MEDIA' => '直播或尚未结束的播放列表不能离线保存',
  'INVALID_PLAYLIST' => '分片清单不完整，请尝试其他线路',
  'INVALID_FRAGMENT' => '分片内容无效，请更换线路',
  'TOO_LARGE' => '文件或分片过大，请更换线路',
  'RANGE_UNSUPPORTED' => '服务器不支持分段读取，请切换线路',
  'STALE_RANGE' => '服务器返回的文件区间已改变，请重试',
  'INCOMPLETE' => '下载中断，重试可复用已完成的分片',
  'FILE_DAMAGED' => '本地视频校验失败，请重新下载',
  'FILE_MISSING' => '本地文件已丢失，请重新下载',
  'EXPIRED' => '下载地址已过期，请重试',
  'INVALID_MP4' || 'LENGTH_MISMATCH' => '视频文件不完整，请重试',
  'PLUGIN_LIMIT' => '片源目录最多支持 64 个 JSON 文件，请减少本次选择或移除不用的片源。',
  'PLUGIN_ORIGIN_CHANGED' => '插件标识与原站地址不一致，本次未安装。',
  'PLUGIN_ROLLBACK_FAILED' => '安装未完成，请检查插件目录后重新启动。',
  'PLUGIN_FOLDER_UNWRITABLE' => '无法写入 plugins，请检查安装目录权限',
  'FILE_IO' || 'DOWNLOAD_FOLDER_UNWRITABLE' => '无法写入 download，请检查安装目录权限和可用空间',
  'LOGIN_REQUIRED' => '此片源需要登录',
  'VERIFICATION_REQUIRED' => '此片源需要验证',
  'RATE_LIMITED' => '请求频繁，请稍后重试',
  'NO_MEDIA' => '未找到可用的播放地址',
  'MEDIA_UNPLAYABLE' => '当前线路暂时无法播放',
  'INVALID_ARGUMENT' => '请检查输入内容',
  'NOT_FOUND' => '未找到对应内容',
  'EPISODE_CHANGED' => '剧集列表已变更，请打开片名重新选集',
  'ACCESS_DENIED' => '此片源暂时拒绝访问',
  'TIMEOUT' => '连接超时',
  'CANCELLED' => '操作已取消',
  'PAGE_CHANGED' => '片源页面已变更，请更新插件',
  'INVALID_RESPONSE' => '片源返回内容不完整',
  'POLICY_DENIED' => '该请求不在已授权范围内',
  'UNSUPPORTED_MEDIA' => '当前媒体格式不受支持',
  _ => '暂时无法使用，请稍后再试',
};

void _notice(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Never display raw exception text. It may contain URLs or session details.
Future<bool> _guard(BuildContext context, Future<void> Function() run) async {
  try {
    await run();
    return true;
  } catch (e) {
    final code = _errorCode(e);
    if (context.mounted && code != 'CANCELLED')
      _notice(context, _message(code));
    return false;
  }
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String message, {
  String accept = '移除',
}) async {
  return (await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(accept),
            ),
          ],
        ),
      )) ??
      false;
}

class _Choice extends StatelessWidget {
  const _Choice(this.label, this.active, this.onPressed, {this.controlKey});
  final Key? controlKey;
  final String label;
  final bool active;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: active,
      child: FilledButton(
        key: controlKey,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: active ? _tint : const Color(0xff142031),
          foregroundColor: active ? _accent : _secondary,
          side: BorderSide(color: active ? _glow : Colors.transparent),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(11),
          ),
          minimumSize: const Size(52, 38),
          padding: const EdgeInsets.symmetric(horizontal: 13),
          textStyle: Theme.of(context).textTheme.labelLarge
              ?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        child: Text(label, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: Material(
        color: _surface,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: _line),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Padding(
          padding: EdgeInsets.all(
            MediaQuery.sizeOf(context).width > 800 ? 22 : 14,
          ),
          child: child,
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(
    this.title, {
    this.action,
    this.onPressed,
    this.hint,
    this.icon = Icons.info_outline,
  });
  final String title;
  final String? action, hint;
  final IconData icon;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) {
    final tall = MediaQuery.sizeOf(context).height >= 620;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 20, vertical: tall ? 48 : 22),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _line),
        gradient: const RadialGradient(
          center: Alignment(0, -.55),
          radius: 1.48,
          colors: [Color(0xff193142), Color(0xff111d2e), Color(0xff0e1826)],
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: tall ? 72 : 56,
            height: tall ? 72 : 56,
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xff21484e), Color(0xff172e40)],
              ),
              borderRadius: BorderRadius.circular(tall ? 23 : 17),
              border: Border.all(color: _glow),
              boxShadow: const [
                BoxShadow(color: Color(0x221daf9d), blurRadius: 30),
              ],
            ),
            child: Icon(icon, color: _accent, size: tall ? 34 : 28),
          ),
          SizedBox(height: tall ? 20 : 12),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
          ),
          if (hint != null) ...[
            const SizedBox(height: 7),
            Text(
              hint!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: _secondary,
                fontSize: 14,
                height: 1.5,
              ),
            ),
          ],
          if (action != null) ...[
            const SizedBox(height: 20),
            FilledButton(onPressed: onPressed, child: Text(action!)),
          ],
        ],
      ),
    );
  }
}

class _DirectoryLine extends StatelessWidget {
  const _DirectoryLine({
    required this.title,
    required this.path,
    required this.pathKey,
  });
  final String title, path;
  final Key pathKey;

  String _fitPath(BuildContext context, double width, TextStyle style) {
    final measure = TextPainter(
      text: TextSpan(text: path, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final fits = measure.width <= width;
    measure.dispose();
    if (fits) return path;
    final separator = path.contains('\\') ? '\\' : '/';
    final parts = path.split(separator);
    if (parts.length < 3) return path;
    return '${parts.first}${separator}…$separator${parts.last}';
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.folder_open_rounded, size: 21, color: _cool),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 3),
              Tooltip(
                message: path,
                child: LayoutBuilder(
                  builder: (context, box) {
                    final style = DefaultTextStyle.of(context).style
                        .copyWith(color: _secondary, fontSize: 13);
                    return Text(
                      _fitPath(context, box.maxWidth, style),
                      key: pathKey,
                      semanticsLabel: path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: '复制$title',
          icon: const Icon(Icons.copy_rounded, size: 18),
          onPressed: () async {
            final ok = await _guard(
              context,
              () => Clipboard.setData(ClipboardData(text: path)),
            );
            if (ok && context.mounted) _notice(context, '已复制$title');
          },
        ),
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.end, this.first = false, this.tight = false});
  final String text;
  final Widget? end;
  final bool first, tight;
  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).width <= 800;
    return Padding(
      padding: EdgeInsets.only(
        top: tight
            ? (compact ? 5 : 12)
            : first
            ? 0
            : compact
            ? 17
            : 29,
        bottom: tight
            ? (compact ? 2 : 5)
            : compact
            ? 9
            : 14,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Row(
          children: [
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  fontSize: compact ? 20 : 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            if (end != null) end!,
          ],
        ),
      ),
    );
  }
}

class _Logo extends StatelessWidget {
  const _Logo({required this.compact});
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final size = compact ? 32.0 : 38.0;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomPaint(size: Size.square(size), painter: const _Mark()),
        const SizedBox(width: 9),
        Text(
          'CineIsle',
          style: TextStyle(
            color: _ink,
            fontWeight: FontWeight.w700,
            fontSize: compact ? 20 : 23,
            letterSpacing: -.8,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '映屿',
          style: TextStyle(
            color: const Color(0xffdde5ee),
            fontSize: compact ? 14 : 16,
            fontWeight: FontWeight.w600,
            letterSpacing: 1.5,
          ),
        ),
      ],
    );
  }
}

class _Mark extends CustomPainter {
  const _Mark();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 40);
    final p = Paint()..color = _accent;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(0, 0, 40, 40),
        const Radius.circular(12),
      ),
      p,
    );
    p.color = const Color(0xff10252b);
    canvas.drawCircle(const Offset(28, 11.7), 3.1, p);
    canvas.drawPath(
      Path()
        ..moveTo(4.5, 27)
        ..lineTo(14.9, 10)
        ..lineTo(22.6, 22.7)
        ..lineTo(17.7, 21.3)
        ..lineTo(13.7, 26.9)
        ..lineTo(9.7, 25.8)
        ..close()
        ..moveTo(18, 28)
        ..lineTo(27.2, 16)
        ..lineTo(35.9, 28.1)
        ..lineTo(26.1, 25.9)
        ..close(),
      p,
    );
    canvas.drawPath(
      Path()
        ..moveTo(7, 30)
        ..quadraticBezierTo(12, 28, 18, 29.7)
        ..quadraticBezierTo(24, 31.4, 32, 29.7),
      p
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 1.6,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _Mark oldDelegate) => false;
}

class _Header extends StatelessWidget {
  const _Header({
    required this.openSettings,
    required this.page,
    required this.select,
    required this.compact,
    required this.demo,
    required this.customFrame,
    required this.reserved,
  });
  final VoidCallback openSettings;
  final _Page page;
  final ValueChanged<_Page> select;
  final bool compact, demo, customFrame;
  final double reserved;
  @override
  Widget build(BuildContext context) {
    final expandedNav =
        MediaQuery.sizeOf(context).width >= 1090 &&
        MediaQuery.textScalerOf(context).scale(15) < 19;
    final actions = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (demo)
          const Text('演示', style: TextStyle(fontSize: 12, color: _accent)),
        IconButton(
          key: const Key('usage-guide'),
          tooltip: '使用说明',
          icon: const Icon(Icons.info_outline, size: 20, color: _secondary),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('映屿 CineIsle'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (heading, body) in [
                      ('添加片源', '在片源页导入可信的 JSON 或插件 ZIP。确认来源并安装，回到首页搜索片名。'),
                      (
                        '测速和选集',
                        '在搜索结果点「片源测速」，比较同名作品各片源的首帧。详情页点集数直接播放，点「线路测速」比较同一片源的线路。',
                      ),
                      (
                        '自动连播',
                        '默认开启，片尾倒计时 5 秒后播放下一集，可随时取消。在「设置」或播放器中可关闭，手机竖屏时在音量菜单中调整。',
                      ),
                      ('下载与续播', '在详情页或播放器中下载有权保存的点播内容。支持分片并发、暂停续传和离线播放。'),
                      if (!compact)
                        (
                          '桌面快捷键',
                          '/ 搜索　空格 暂停或继续　F 全屏　E 选集\nP / N 上一集或下一集　← / → 前后 10 秒\nM 静音　↑ / ↓ 或滚轮 调整音量　Esc 返回',
                        ),
                    ]) ...[
                      Text(
                        heading,
                        style: const TextStyle(
                          color: _accent,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        body,
                        style: const TextStyle(height: 1.6, fontSize: 14),
                      ),
                      const SizedBox(height: 14),
                    ],
                    if (demo)
                      const Padding(
                        padding: EdgeInsets.only(top: 15),
                        child: Text('当前使用演示数据。'),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ),
        ),

        IconButton(
          key: const Key('open-settings'),
          tooltip: '设置',
          icon: const Icon(
            Icons.settings_outlined,
            size: 21,
            color: _secondary,
          ),
          onPressed: openSettings,
        ),
        if (reserved > 0) SizedBox(width: reserved),
      ],
    );
    return Padding(
      padding: EdgeInsets.only(bottom: customFrame ? 14 : 0),
      child: SizedBox(
        height: customFrame
            ? 56
            : compact
            ? 70
            : MediaQuery.sizeOf(context).height <= 810
            ? 82
            : 98,
        child: Row(
          children: [
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(padding: EdgeInsets.zero),
                  onPressed: () => select(_Page.home),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: _Logo(compact: compact),
                  ),
                ),
              ),
            ),
            if (!compact) ...[
              for (final p in _Page.values)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Semantics(
                    selected: p == page,
                    child: TextButton(
                      key: ValueKey('nav-${p.name}'),
                      style: TextButton.styleFrom(
                        foregroundColor: p == page ? _accent : _secondary,
                        minimumSize: Size(expandedNav ? 82 : 56, 40),
                        padding: EdgeInsets.symmetric(
                          horizontal: expandedNav ? 14 : 8,
                        ),
                        backgroundColor: p == page
                            ? _accent.withAlpha(20)
                            : Colors.transparent,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        textStyle: Theme.of(context).textTheme.labelLarge
                            ?.copyWith(
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                      ),
                      onPressed: () => select(p),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (expandedNav) ...[
                            Icon(p.icon, size: 18),
                            const SizedBox(width: 8),
                          ],
                          Text(p.label),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
            if (!compact && !customFrame) const Spacer(),
            if (compact || !customFrame) actions else Expanded(child: actions),
          ],
        ),
      ),
    );
  }
}

class _BottomNav extends StatelessWidget {
  const _BottomNav({required this.page, required this.select});
  final _Page page;
  final ValueChanged<_Page> select;
  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: Color(0xff0c131f),
        border: Border(top: BorderSide(color: _line)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            for (final p in _Page.values)
              Expanded(
                child: Semantics(
                  selected: page == p,
                  child: TextButton(
                    key: ValueKey('nav-${p.name}'),
                    onPressed: () => select(p),
                    style: TextButton.styleFrom(
                      shape: const RoundedRectangleBorder(),
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      minimumSize: const Size(0, 62),
                      foregroundColor: page == p ? _accent : _secondary,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(p.icon, size: 21),
                        const SizedBox(height: 4),
                        Text(
                          p.label,
                          maxLines: 1,
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(vertical: 3, horizontal: 7),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(6),
      color: _raised,
    ),
    child: Text(label, style: const TextStyle(fontSize: 12, color: _accent)),
  );
}

class _Sources extends StatelessWidget {
  const _Sources({required this.app, required this.openCatalog});
  final ValueChanged<UiSource> openCatalog;
  final CineIsleController app;
  Future<void> _clearCookies(BuildContext context) async {
    if (!await _confirm(
          context,
          '清除网站 Cookie',
          '片源可能需要重新登录或验证。其他浏览器数据、观看记录和下载会保留。',
          accept: '清除',
        ) ||
        !context.mounted)
      return;
    final ok = await _guard(context, app.clearSiteCookies);
    if (ok && context.mounted) _notice(context, '网站 Cookie 已清除');
  }

  @override
  Widget build(BuildContext context) {
    final sources = app.sources;
    final scores = app.sourceScores;
    double? scoreOf(UiSource source) {
      final ms = scores[source.id];
      return source.enabled && ms != null && ms.isFinite && ms >= 0 ? ms : null;
    }

    // Keep the host's search order intact and break ties by original index.
    final ranked = sources.indexed.toList()
      ..sort((a, b) {
        if (a.$2.enabled != b.$2.enabled) return a.$2.enabled ? -1 : 1;
        final left = scoreOf(a.$2) ?? double.infinity;
        final right = scoreOf(b.$2) ?? double.infinity;
        return left == right ? a.$1.compareTo(b.$1) : left.compareTo(right);
      });
    final list = Column(
      children: [
        if (app.invalidPluginCount > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text('有 ${app.invalidPluginCount} 个插件未通过检查，其他片源仍可使用。'),
          ),
        if (sources.isEmpty)
          const _Empty(
            '暂未安装片源',
            icon: Icons.layers_outlined,
            hint: '添加插件后，就可以在首页搜索影片。',
          ),
        for (final (_, source) in ranked)
          Padding(
            key: ValueKey(source.id),
            padding: const EdgeInsets.only(bottom: 12),
            child: _SourceSwitch(
              scoreMs: scoreOf(source),
              openCatalog: () => openCatalog(source),
              app: app,
              source: source,
            ),
          ),
      ],
    );
    final settings = <Widget>[
      if (app.pluginPath != null)
        _DirectoryLine(
          title: '插件目录',
          path: app.pluginPath!,
          pathKey: const Key('plugin-location'),
        ),
      if (app.canClearMeasurements)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('clear-measurements'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            icon: const Icon(Icons.timer_outlined, size: 19),
            onPressed: () async {
              final confirmed = await _confirm(
                context,
                '清除测速记录',
                '将清除本机的线路耗时和播放速度评分，保留观看历史、收藏和下载。',
                accept: '清除记录',
              );
              if (!confirmed || !context.mounted) return;
              final ok = await _guard(context, app.clearMeasurements);
              if (ok && context.mounted) _notice(context, '已清除测速记录');
            },
            label: const Text('清除测速记录'),
          ),
        ),
      if (app.canClearSiteCookies)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const Key('clear-site-cookies'),
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 4),
            ),
            icon: const Icon(Icons.cookie_outlined, size: 18),
            label: const Text('清除网站 Cookie'),
            onPressed: () => _clearCookies(context),
          ),
        ),
    ];
    final panel = _Block(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (int i = 0; i < settings.length; ++i) ...[
            if (i > 0) const Divider(color: _line, height: 32),
            settings[i],
          ],
        ],
      ),
    );
    final actions = Wrap(
      spacing: 10,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (app.canTestAllSources)
          OutlinedButton.icon(
            key: const Key('test-all'),
            onPressed: sources.any((s) => s.enabled)
                ? () => _guard(context, () => app.testAllSources(context))
                : null,
            icon: const Icon(Icons.speed_rounded, size: 20),
            label: const Text('一键测速'),
          ),
        if (app.canInstall)
          FilledButton.icon(
            onPressed: () => _guard(context, () => app.installSource(context)),
            icon: const Icon(Icons.add, size: 20),
            label: const Text('添加片源'),
          ),
      ],
    );
    return Column(
      children: [
        LayoutBuilder(
          builder: (context, size) {
            if (actions.children.isNotEmpty &&
                (size.maxWidth < 440 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18)) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const _Heading('片源管理', first: true),
                  actions,
                  const SizedBox(height: 12),
                ],
              );
            }
            return _Heading('片源管理', first: true, end: actions);
          },
        ),
        LayoutBuilder(
          builder: (context, size) {
            if (settings.isEmpty) return list;
            if (size.maxWidth < 880 ||
                MediaQuery.textScalerOf(context).scale(14) > 19) {
              return Column(
                children: [
                  list,
                  if (sources.isEmpty) const SizedBox(height: 14),
                  panel,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 19, child: list),
                const SizedBox(width: 20),
                Expanded(flex: 10, child: panel),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Monogram extends StatelessWidget {
  const _Monogram(this.source);
  final UiSource source;

  @override
  Widget build(BuildContext context) {
    const colors = [
      _accent,
      Color(0xff91bcff),
      Color(0xfff4b994),
      Color(0xffc7b0ff),
      Color(0xfff19eb5),
      Color(0xff8cd5ea),
    ];
    final name = source.name.trim();
    final glyph =
        RegExp(r'^[0-9]{2}').firstMatch(name)?.group(0) ??
        (name.isEmpty ? '·' : String.fromCharCode(name.runes.first));
    final tone = source.enabled
        ? colors[source.id.runes.fold<int>(
            0,
            (a, b) => (a * 31 + b) % colors.length,
          )]
        : _secondary;
    return Container(
      alignment: Alignment.center,
      width: 46,
      height: 46,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [tone.withAlpha(49), tone.withAlpha(17)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tone.withAlpha(42)),
      ),
      child: ExcludeSemantics(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            glyph,
            style: TextStyle(
              color: tone,
              fontSize: 19,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }
}

class _SourceSwitch extends StatefulWidget {
  const _SourceSwitch({
    required this.app,
    required this.source,
    required this.scoreMs,
    required this.openCatalog,
  });
  final double? scoreMs;
  final VoidCallback openCatalog;
  final CineIsleController app;
  final UiSource source;
  @override
  State<_SourceSwitch> createState() => _SourceSwitchState();
}

class _SourceSwitchState extends State<_SourceSwitch> {
  bool _busy = false;
  Future<void> _toggle(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    await _guard(
      context,
      () => widget.app.setSourceEnabled(widget.source.id, value),
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _remove() async {
    if (!await _confirm(
          context,
          '移除片源',
          '移除“${widget.source.name}”？该插件会在 plugins 目录中改为停用文件，已完成的下载不受影响。',
        ) ||
        !mounted)
      return;
    await _guard(context, () => widget.app.removeSource(widget.source.id));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.source;
    final label = s.enabled ? widget.app.speedLabel(s.id) : null;
    final options = <Widget>[
      if (s.catalogSize != null && s.enabled)
        TextButton(
          key: ValueKey('open-catalog-${s.id}'),
          onPressed: _busy ? null : widget.openCatalog,
          child: const Text('查看片单'),
        ),
      if (s.canLogin && s.enabled)
        TextButton(
          key: ValueKey('site-login-${s.id}'),
          onPressed: _busy
              ? null
              : () => _guard(context, () => widget.app.login(context, s.id)),
          child: const Text('原站登录'),
        ),
    ];
    final warning = !s.enabled
        ? '已停用'
        : !s.autoSearch
        ? '按需搜索'
        : null;
    return _Block(
      child: LayoutBuilder(
        builder: (context, box) {
          final narrow =
              box.maxWidth < 480 ||
              MediaQuery.textScalerOf(context).scale(14) > 18;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (box.maxWidth >= 258) ...[
                    _Monogram(s),
                    const SizedBox(width: 13),
                  ],
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 9,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              s.name,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                              style: TextStyle(
                                color: s.enabled ? _ink : _secondary,
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            if (warning != null)
                              Tooltip(
                                message: !s.enabled
                                    ? '启用后可搜索'
                                    : '需手动选择该片源，原站可能要求验证',
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _raised,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    warning,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      color: _secondary,
                                    ),
                                  ),
                                ),
                              ),
                            if (widget.scoreMs case final ms?)
                              _Badge(
                                '综合 ${(ms / 1000).toStringAsFixed(ms % 1 == 0 ? 3 : 4)} 秒',
                              ),
                            if (label != null && label.isNotEmpty)
                              _Badge(label),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          s.catalogSize == null
                              ? s.domain
                              : '${s.catalogSize} 部 · ${s.domain}',
                          overflow: TextOverflow.ellipsis,
                          maxLines: 1,
                          style: const TextStyle(
                            color: _secondary,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!narrow) ...options,
                  if (widget.app.canRemoveSource && s.removable)
                    IconButton(
                      tooltip: '移除片源',
                      onPressed: _busy ? null : _remove,
                      icon: const Icon(Icons.delete_outline, size: 20),
                    ),
                  Semantics(
                    label: '启用${s.name}',
                    child: Switch(
                      key: ValueKey('source-${s.id}'),
                      value: s.enabled,
                      onChanged: _busy ? null : _toggle,
                    ),
                  ),
                ],
              ),
              if (narrow && options.isNotEmpty)
                Wrap(alignment: WrapAlignment.end, children: options),
            ],
          );
        },
      ),
    );
  }
}
