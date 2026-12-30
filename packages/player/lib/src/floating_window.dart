part of 'page.dart';

/// Own the playback session independently of the full player route. A mini
/// window is a non-modal entry in this app's navigator, never a system overlay.
final class CinePlayerWindow with WidgetsBindingObserver {
  CinePlayerWindow(
    this.request, {
    required this.onClose,
    @visibleForTesting BackendFactory? factory,
    @visibleForTesting Stream<void>? headphoneEvents,
  }) : session = PlaybackSession(request, factory: factory) {
    WidgetsBinding.instance.addObserver(this);
    _events =
        headphoneEvents ??
        (factory == null ? _CinePlayerPageState._losses : null);
  }

  late final Stream<void>? _events;
  final PlayerRequest request;
  final VoidCallback onClose;
  final PlaybackSession session;
  StreamSubscription<void>? _headphones;
  NavigatorState? _navigator;
  Route<void>? _route;
  OverlayEntry? _entry;
  bool _closed = false;
  bool _started = false;
  bool get floating => !_closed && _entry != null;
  bool get closed => _closed;
  double _x = 1, _y = 1;

  void _startOnce() {
    if (_closed || _started) return;
    _started = true;
    if (!request.preview &&
        !request.probe &&
        request.preferences.pauseOnHeadphoneLoss) {
      _headphones = _events?.listen((_) {
        if (!_closed) unawaited(session.headphonesDisconnected());
      }, onError: (Object _) {});
    }
    unawaited(session.start());
  }

  Future<void> open(BuildContext context) {
    _navigator = Navigator.of(context);
    return _present();
  }

  Future<void> _present() async {
    final nav = _navigator;
    if (_closed || _route != null || nav == null || !nav.mounted) return;
    final route = _WindowRoute(
      settings: const RouteSettings(name: '/player'),
      builder: (_) => CinePlayerPage(request: request, window: this),
    );
    _route = route;
    try {
      await nav.push<void>(route);
    } finally {
      if (identical(_route, route)) {
        _route = null;
        close();
      }
    }
  }

  void _minimize() {
    final nav = _navigator;
    final route = _route;
    if (_closed ||
        floating ||
        nav == null ||
        !nav.mounted ||
        route == null ||
        !route.isCurrent ||
        nav.overlay == null)
      return;
    session.browsing(false);
    _route = null;
    final entry = _entry = OverlayEntry(
      builder: (_) => _FloatingVideo(window: this),
    );
    nav.removeRoute(route);
    nav.overlay!.insert(entry);
    request.onSignal?.call(PlayerSignal.minimized, null, null);
  }

  void _removeOverlay() {
    final entry = _entry;
    _entry = null;
    if (entry == null) return;
    entry.remove();
    entry.dispose();
  }

  Future<void> restore() async {
    if (!floating) return;
    _removeOverlay();
    request.onSignal?.call(PlayerSignal.restored, null, null);
    await _present();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!floating) return;
    if (state == AppLifecycleState.resumed) {
      session.background(false);
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      session.background(true);
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_headphones?.cancel());
    _removeOverlay();
    final route = _route;
    _route = null;
    if (route != null && route.isActive && _navigator?.mounted == true) {
      _navigator!.removeRoute(route);
    }
    session.dispose();
    onClose();
  }
}

class _WindowRoute extends MaterialPageRoute<void> {
  _WindowRoute({required super.builder, required super.settings});
  @override
  Duration get transitionDuration => Duration.zero;
  @override
  Duration get reverseTransitionDuration => Duration.zero;
}

class _FloatingVideo extends StatefulWidget {
  const _FloatingVideo({required this.window});
  final CinePlayerWindow window;
  @override
  State<_FloatingVideo> createState() => _FloatingVideoState();
}

class _FloatingVideoState extends State<_FloatingVideo> {
  bool _dragging = false;

  void _snap() {
    if (!mounted) return;
    setState(() {
      _dragging = false;
      widget.window._x = widget.window._x < .5 ? 0 : 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final window = widget.window;
    final s = window.session;
    final padding = MediaQuery.viewPaddingOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (context, box) {
        const margin = 12.0;
        final left = padding.left + margin;
        final top =
            padding.top + margin + (window.request.captionWidth > 0 ? 44 : 0);
        final usableWidth = math.max(
          0.0,
          box.maxWidth - left - padding.right - margin,
        );
        final clearNavigation =
            keyboard.bottom == 0 && box.maxWidth < 850 && box.maxHeight > 380;
        final usableHeight = math.max(
          0.0,
          box.maxHeight -
              top -
              margin -
              math.max(padding.bottom, keyboard.bottom) -
              (clearNavigation ? 74 : 0),
        );
        final width = math.min(
          math.min(usableWidth, usableHeight * 16 / 9),
          (box.maxWidth * .53).clamp(214.0, 352.0).toDouble(),
        );
        if (width < 80) return const SizedBox.shrink();
        final height = width * 9 / 16;
        final roomX = math.max(0.0, usableWidth - width),
            roomY = math.max(0.0, usableHeight - height);
        return Stack(
          children: [
            AnimatedPositioned(
              duration: _dragging || reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 210),
              curve: Curves.easeOutCubic,
              left: left + roomX * window._x,
              top: top + roomY * window._y,
              width: width,
              height: height,
              child: Material(
                key: const Key('floating-player'),
                color: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: Color(0x495c8197)),
                ),
                clipBehavior: Clip.antiAlias,
                shadowColor: Colors.black54,
                elevation: 8,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: window.restore,
                  onPanStart: (_) => setState(() => _dragging = true),
                  onPanUpdate: (d) => setState(() {
                    if (roomX > 0)
                      window._x = (window._x + d.delta.dx / roomX).clamp(
                        0.0,
                        1.0,
                      );
                    if (roomY > 0)
                      window._y = (window._y + d.delta.dy / roomY).clamp(
                        0.0,
                        1.0,
                      );
                  }),
                  onPanEnd: (_) => _snap(),
                  onPanCancel: _snap,
                  child: ListenableBuilder(
                    listenable: s,
                    builder: (context, _) {
                      final progress = s.duration.inMilliseconds <= 0
                          ? 0.0
                          : (s.position.inMilliseconds /
                                    s.duration.inMilliseconds)
                                .clamp(0.0, 1.0);
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          for (final backend in [
                            s.preparing,
                            s.visible,
                          ].whereType<PlaybackBackend>())
                            KeyedSubtree(
                              key: ObjectKey(backend),
                              child: IgnorePointer(
                                child: backend.buildSurface(),
                              ),
                            ),
                          const IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Color(0xb5000000),
                                    Color(0x00000000),
                                    Color(0x15000000),
                                    Color(0xca000000),
                                  ],
                                  stops: [0, .37, .56, 1],
                                ),
                              ),
                            ),
                          ),
                          if ((s.buffering || s.loading) && s.error == null)
                            const Center(
                              child: SizedBox.square(
                                dimension: 20,
                                child: CircularProgressIndicator(
                                  color: _accent,
                                  strokeWidth: 2,
                                ),
                              ),
                            ),
                          if (s.error != null)
                            const Center(
                              child: Text(
                                '轻点还原并重试',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                          Positioned(
                            top: 0,
                            left: 10,
                            right: 0,
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${window.request.detail.title} · ${s.requestedChoice.episode.title}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                                _button(
                                  'floating-close',
                                  '关闭悬浮窗',
                                  Icons.close_rounded,
                                  window.close,
                                ),
                              ],
                            ),
                          ),
                          if (height >= 84)
                            Positioned(
                              left: 1,
                              right: 1,
                              bottom: 3,
                              child: Row(
                                children: [
                                  _button(
                                    'floating-toggle',
                                    s.playing ? '暂停' : '继续播放',
                                    s.playing
                                        ? Icons.pause_rounded
                                        : Icons.play_arrow_rounded,
                                    s.ready && !s.loading && s.error == null
                                        ? s.toggle
                                        : null,
                                  ),
                                  if (width >= 200 && s.hasNext)
                                    _button(
                                      'floating-next',
                                      '下一集',
                                      Icons.skip_next_rounded,
                                      s.loading ? null : s.next,
                                    ),
                                  const Spacer(),
                                  _button(
                                    'floating-restore',
                                    '还原播放页',
                                    Icons.open_in_full_rounded,
                                    window.restore,
                                  ),
                                ],
                              ),
                            ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: LinearProgressIndicator(
                              value: progress,
                              color: _accent,
                              backgroundColor: Colors.white24,
                              minHeight: 3,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _button(
    String key,
    String label,
    IconData icon,
    VoidCallback? action,
  ) => IconButton(
    key: Key(key),
    tooltip: label,
    icon: Icon(icon, size: 21),
    color: Colors.white,
    disabledColor: Colors.white38,
    constraints: const BoxConstraints.tightFor(width: 40, height: 40),
    padding: EdgeInsets.zero,
    onPressed: action,
  );
}
