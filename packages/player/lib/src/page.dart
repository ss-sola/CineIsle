import 'dart:async';
import 'dart:math' as math;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:media_kit_video/media_kit_video.dart' as mk;

import 'backend.dart';
import 'line_strip.dart';
import 'media_gateway.dart' show MediaFetch;
import 'receive_rate.dart';
import 'request.dart';
import 'screen_mode.dart';
import 'session.dart';

part 'transport_controls.dart';
part 'floating_window.dart';

const _accent = Color(0xff7ae5ce);
const _panel = Color(0xff0f1927);
const _slate = Color(0xff1a293c);

class _PictureSwitch extends StatelessWidget {
  const _PictureSwitch({
    required this.expanded,
    required this.enabled,
    required this.onChanged,
  });

  final bool expanded, enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    const key = Key('picture-enhancement');
    if (!expanded || MediaQuery.textScalerOf(context).scale(13) > 16) {
      return MergeSemantics(
        child: Semantics(
          toggled: enabled,
          child: IconButton(
            key: key,
            tooltip: '画质增强',
            constraints: const BoxConstraints.tightFor(width: 40, height: 44),
            onPressed: onChanged == null ? null : () => onChanged!(!enabled),
            icon: Icon(
              enabled ? Icons.hd_rounded : Icons.hd_outlined,
              color: enabled ? _accent : Colors.white,
            ),
          ),
        ),
      );
    }
    return MergeSemantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '画质增强',
            style: TextStyle(
              fontSize: 13,
              color: enabled ? _accent : Colors.white,
            ),
          ),
          Switch(
            key: key,
            value: enabled,
            onChanged: onChanged,
            activeTrackColor: _accent,
            activeThumbColor: _panel,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ],
      ),
    );
  }
}

/// Retain the media subtree when the OS changes orientation. Only the HUD and
/// episode list move. Back closes the list, then fullscreen, then the route.
class CinePlayerPage extends StatefulWidget {
  const CinePlayerPage({
    super.key,
    required this.request,
    this.window,
    this.backendFactory,
    this.headphoneEvents,
    this.mediaFetch,
    this.mobile,
  });
  final PlayerRequest request;
  final CinePlayerWindow? window;
  @visibleForTesting
  final BackendFactory? backendFactory;
  @visibleForTesting
  final Stream<void>? headphoneEvents;
  @visibleForTesting
  final MediaFetch? mediaFetch;
  @visibleForTesting
  final bool? mobile;
  @override
  State<CinePlayerPage> createState() => _CinePlayerPageState();
}

class _CinePlayerPageState extends State<CinePlayerPage>
    with WidgetsBindingObserver {
  late final PlaybackSession _session;
  final _mode = MobileScreenMode();
  final _grid = ScrollController();
  final _focus = FocusNode();
  Timer? _hide;
  StreamSubscription<void>? _routeEvents;
  static final _losses = const EventChannel('cineisle/audio_route')
      .receiveBroadcastStream()
      .where((e) => e == 'disconnected')
      .map<void>((_) {});
  bool _full = false, _panelOpen = false, _controls = true, _locked = false;
  bool _reverse = false, _rangesOpen = false;
  bool _dragging = false;
  int _columns = 5;
  String? _menu;
  PlayLine? _browse;
  LineChoice? _confirmed;
  PlayLine get _shown => _browse ?? _session.pending?.line ?? _session.line;
  bool get _many => widget.request.detail.lines.length > 1;
  Object? _lastState;
  bool get _mobile =>
      widget.mobile ??
      (Theme.of(context).platform == TargetPlatform.android ||
          Theme.of(context).platform == TargetPlatform.iOS);

  @override
  void initState() {
    super.initState();
    _session =
        widget.window?.session ??
        PlaybackSession(
          widget.request,
          factory: widget.backendFactory,
          mediaFetch: widget.mediaFetch,
        );
    _session.addListener(_changed);
    if (widget.window == null &&
        widget.request.preferences.pauseOnHeadphoneLoss &&
        !widget.request.preview &&
        !widget.request.probe) {
      final events =
          widget.headphoneEvents ??
          (widget.backendFactory == null ? _losses : null);
      _routeEvents = events?.listen(
        (_) {
          if (mounted) unawaited(_session.headphonesDisconnected());
        },
        onError: (Object _) {
          // Missing route notifications must not affect playback.
        },
      );
    }
    _locate();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final window = widget.window;
      if (window == null) {
        unawaited(_session.start());
      } else {
        window._startOnce();
        _scheduleHide();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _hide?.cancel();
    unawaited(_routeEvents?.cancel());
    _session.removeListener(_changed);
    if (widget.window == null) _session.dispose();
    if (_locked) unawaited(_setMode(false));
    _grid.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _session.background(false);
      if (_locked) unawaited(_setMode(true));
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _session.background(true);
    }
  }

  void _changed() {
    final s = _session;
    final signature = (
      s.current.id,
      s.line.id,
      s.pending,
      s.switchReason,
      s.testing,
      s.notice,
      s.visible,
      s.preparing,
      s.loading,
      s.playing,
      s.completed,
      s.buffering,
      s.showsRate,
      s.seeking,
      s.error,
      s.rate,
      s.volume,
      s.autoNext,
      s.enhanced,
      s.advanceSeconds,
      s.subtitle,
    );
    if (signature == _lastState) return;
    _lastState = signature;
    if (!mounted) return;
    final moved = s.ready && !s.loading && s.selection != _confirmed;
    setState(() {
      _controls = true;
      if (moved) {
        _confirmed = s.selection;
        _rangesOpen = false;
        _browse = null;
      }
    });
    if (moved && (!_full || _panelOpen)) _locate();
    _scheduleHide();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!_full ||
        _panelOpen ||
        _menu != null ||
        _dragging ||
        !_session.playing ||
        _session.loading ||
        _session.error != null)
      return;
    _hide = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _controls = false);
    });
  }

  void _wake() {
    if (!_controls) setState(() => _controls = true);
    _scheduleHide();
  }

  Future<void> _setMode(bool full) async {
    try {
      if (widget.request.onScreenMode != null) {
        await widget.request.onScreenMode!(full);
      } else if (_desktop) {
        await (full
            ? mk.defaultEnterNativeFullscreen()
            : mk.defaultExitNativeFullscreen());
      } else {
        await _mode.set(full);
      }
    } catch (_) {
      /* Layout fallback below still exposes a landscape viewport. */
    }
  }

  bool _desktop = false;
  void _toggleFull() {
    if (!_full) _desktop = !_mobile;
    setState(() {
      _full = !_full;
      _controls = true;
      _panelOpen = false;
      _rangesOpen = false;
      _menu = null;
    });
    _session.browsing(false);
    if (_full) {
      _locked = true;
      unawaited(_setMode(true));
    } else if (!_full && _locked) {
      _locked = false;
      unawaited(_setMode(false));
    }
    if (!_full) _locate();
    _scheduleHide();
  }

  bool _minimizing = false;
  Future<void> _float() async {
    final window = widget.window;
    if (window == null ||
        _dragging ||
        _session.testing ||
        _minimizing ||
        _downloading)
      return;
    _minimizing = true;
    try {
      _hide?.cancel();
      if (_locked) {
        _locked = false;
        await _setMode(false);
      }
      if (!mounted) return;
      _focus.unfocus();
      window._minimize();
    } finally {
      _minimizing = false;
    }
  }

  void _back() {
    if (_rangesOpen) {
      setState(() => _rangesOpen = false);
    } else if (_menu != null) {
      _openMenu(null);
    } else if (_panelOpen) {
      _togglePanel();
    } else if (_full) {
      _toggleFull();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _locate() {
    if (_browse != null) setState(() => _browse = null);
    final index = _session.pending == null
        ? _session.index
        : _shown.episodes.indexWhere(
            (e) => e.id == _session.pending!.episode.id,
          );
    _jumpToEpisode(index, center: true);
  }

  void _chooseLine(PlayLine target) {
    final s = _session;
    final match = matchingEpisode(s.pending ?? s.selection, target);
    setState(() {
      _browse = match == null ? target : null;
      _rangesOpen = false;
    });
    if (match == null) {
      _jumpToEpisode(0);
      return;
    }
    if (s.line.id == target.id && !s.loading && s.error == null) {
      unawaited(s.selectLine(target));
      _locate();
      return;
    }
    if (_panelOpen) _togglePanel();
    _wake();
    unawaited(s.selectLine(target));
  }

  void _jumpToEpisode(int target, {bool center = false}) {
    if (_rangesOpen) setState(() => _rangesOpen = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_grid.hasClients) return;
      final index = _reverse ? _shown.episodes.length - 1 - target : target;
      final row = (index ~/ _columns) * 56.0;
      _grid.jumpTo(
        (row - (center ? 56 : 0))
            .clamp(0.0, _grid.position.maxScrollExtent)
            .toDouble(),
      );
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _togglePanel() {
    if (!_full) _toggleFull();
    setState(() {
      _panelOpen = !_panelOpen;
      _rangesOpen = false;
      _controls = true;
      _menu = null;
    });
    _session.browsing(_panelOpen || _menu != null);
    if (_panelOpen) _locate();
    _scheduleHide();
  }

  void _openMenu(String? value) {
    setState(() {
      _menu = _menu == value ? null : value;
      _controls = true;
    });
    _session.browsing(_panelOpen || _menu != null);
    _scheduleHide();
  }

  bool _downloading = false;
  Future<void> _chooseDownload() async {
    final request = widget.request;
    if (_downloading || _minimizing || _session.testing) return;
    final choice = _session.requestedChoice;
    _downloading = true;
    _session.browsing(true);
    try {
      if (request.onDownloadLine != null) {
        await request.onDownloadLine!(context, choice.line, choice.episode);
      } else {
        request.onDownload!(context, choice.episode);
      }
    } finally {
      _downloading = false;
      if (mounted) {
        _session.browsing(_panelOpen || _menu != null);
        _scheduleHide();
      }
    }
  }

  bool _verifying = false;
  Future<void> _retry() async {
    if (_verifying) return;
    final challenge = _session.challenge;
    final handler = widget.request.onChallenge;
    if (challenge != null && handler != null) {
      _verifying = true;
      final wasPlaying = _session.playing && !_session.completed;
      var retrying = false;
      try {
        if (wasPlaying) await _session.toggle();
        if (!mounted || !identical(_session.challenge, challenge)) return;
        final proceed = await handler(context, challenge);
        retrying = proceed;
        if (!mounted || !proceed || !identical(_session.challenge, challenge)) {
          return;
        }
      } catch (_) {
        if (mounted)
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(const SnackBar(content: Text('原站暂时无法打开，请重试')));
        return;
      } finally {
        _verifying = false;
        if (wasPlaying &&
            !retrying &&
            mounted &&
            identical(_session.challenge, challenge) &&
            !_session.playing) {
          await _session.toggle();
        }
      }
    }
    await _session.retry();
  }

  void _select(Episode episode) {
    final target = _shown;
    final manual = _browse != null;
    if (_browse != null) setState(() => _browse = null);
    if (_panelOpen) _togglePanel();
    _wake();
    unawaited(_session.selectFromLine(target, episode, manual: manual));
  }

  void _nudgeVolume(double step) {
    _wake();
    unawaited(_session.setVolume((_session.volume + step).clamp(0.0, 1.0)));
  }

  void _controlDrag(bool active) {
    if (!mounted) return;
    _dragging = active;
    _wake();
  }

  void _skip(int seconds) {
    _wake();
    unawaited(_session.seek(_session.position + Duration(seconds: seconds)));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_full && _menu == null && !_rangesOpen,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && (_full || _menu != null || _rangesOpen)) _back();
      },
      child: Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.dark(
            primary: _accent,
            surface: _panel,
          ),
          iconButtonTheme: const IconButtonThemeData(
            style: ButtonStyle(
              foregroundColor: WidgetStatePropertyAll(Colors.white),
            ),
          ),
        ),
        child: Scaffold(
          backgroundColor: const Color(0xff090e17),
          body: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.keyF): _toggleFull,
              const SingleActivator(LogicalKeyboardKey.keyE): _togglePanel,
              const SingleActivator(LogicalKeyboardKey.escape): _back,
              if (!_panelOpen && _menu == null) ...{
                const SingleActivator(LogicalKeyboardKey.space): () =>
                    unawaited(_session.toggle()),
                const SingleActivator(LogicalKeyboardKey.keyM): () =>
                    unawaited(_session.toggleMute()),
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    _nudgeVolume(.05),
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    _nudgeVolume(-.05),
                const SingleActivator(LogicalKeyboardKey.keyN): () =>
                    unawaited(_session.next()),
                const SingleActivator(LogicalKeyboardKey.keyP): () =>
                    unawaited(_session.previous()),
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                    _skip(-10),
                const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                    _skip(10),
              },
            },
            child: Focus(
              autofocus: true,
              focusNode: _focus,
              child: LayoutBuilder(builder: _viewport),
            ),
          ),
        ),
      ),
    );
  }

  Widget _viewport(BuildContext context, BoxConstraints bounds) {
    final padding = MediaQuery.paddingOf(context);
    final height = bounds.maxHeight - padding.vertical;
    final width = bounds.maxWidth - padding.horizontal;
    final rotated = _full && _mobile && height > width;
    final turns = rotated ? 1 : 0;
    return Stack(
      fit: StackFit.expand,
      children: [
        SafeArea(
          child: RotatedBox(
            key: const Key('orientation'),
            quarterTurns: turns,
            child: LayoutBuilder(builder: (_, size) => _layout(size)),
          ),
        ),
        // A passive indicator only. A tap at the edge reveals controls
        // without accidentally seeking to the start or end of the movie.
        if (_full &&
            !_controls &&
            !_panelOpen &&
            _menu == null &&
            _session.ready &&
            !_session.loading &&
            _session.error == null)
          IgnorePointer(
            child: RotatedBox(
              quarterTurns: turns,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: RepaintBoundary(
                  child: CustomPaint(
                    key: const Key('edge-progress'),
                    size: const Size(double.infinity, 6),
                    painter: _EdgeProgress(_session),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  bool _showTimeline(double height) => height >= 180 || _session.error == null;

  Widget _layout(BoxConstraints size) {
    final h = size.maxHeight, w = size.maxWidth;
    final side =
        _panelOpen ||
        (!_full &&
            (w >= 940 ||
                _many &&
                    w >= 560 &&
                    h < 495 &&
                    widget.request.captionWidth == 0));
    final panelWidth = side
        ? math.min(
            w,
            (w * (h < 530 ? 0.425 : 0.38)).clamp(264.0, 404.0).toDouble(),
          )
        : 0.0;
    final videoHeight = _full || side
        ? h
        : math
              .min(
                w * 9 / 16,
                math.max(115.0, math.min(h * .56, h - (_many ? 216 : 146))),
              )
              .clamp(0.0, h)
              .toDouble();
    return Stack(
      children: [
        Positioned(
          key: const Key('stable-video'),
          top: 0,
          left: 0,
          right: panelWidth,
          height: videoHeight,
          child: MouseRegion(
            onHover: (_) => _wake(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (_panelOpen) {
                  _togglePanel();
                } else if (_menu != null) {
                  _openMenu(null);
                } else if (_full && _controls && _session.playing) {
                  setState(() => _controls = false);
                } else {
                  _wake();
                }
              },
              onDoubleTapDown: (tap) {
                if (_panelOpen || _menu != null) return;
                _skip(tap.localPosition.dx < (w - panelWidth) / 2 ? -10 : 10);
              },
              child: _surface(),
            ),
          ),
        ),
        if (_controls && !_panelOpen)
          Positioned(
            top: 0,
            left: 0,
            right: panelWidth,
            height: videoHeight,
            child: MouseRegion(
              onHover: (_) => _wake(),
              hitTestBehavior: HitTestBehavior.deferToChild,
              child: _hud(videoHeight, w - panelWidth, side),
            ),
          ),
        if (_session.showsRate &&
            !_panelOpen &&
            _menu == null &&
            w - panelWidth >= 175)
          Positioned(
            top: _rateBelowTitle(w - panelWidth, side) ? 50 : 10,
            right:
                panelWidth +
                (_full || side ? 0 : widget.request.captionWidth) +
                10,
            child: IgnorePointer(
              child: _RateIndicator(session: _session, quiet: !_controls),
            ),
          ),
        if (_session.notice != null && !_session.loading)
          Positioned(
            left: 12,
            right: panelWidth + 12,
            top: videoHeight > 210 ? 62 : videoHeight * 0.35,
            child: IgnorePointer(
              child: Center(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xdf101d2c),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _session.notice!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, color: _accent),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        if ((_session.loading || _session.buffering || _session.seeking) &&
            _session.error == null &&
            !_session.testing)
          Positioned(
            top: 0,
            left: 6,
            right: panelWidth + 6,
            height: videoHeight,
            child: Center(
              child: _LoadingStatus(
                key: ValueKey((_session.pending, _session.loading)),
                session: _session,
                compact: videoHeight < 196 || w - panelWidth < 350,
              ),
            ),
          ),
        if (!_mobile && !_panelOpen && _menu == null)
          Positioned(
            left: 0,
            top: 0,
            right: panelWidth,
            height: videoHeight,
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerSignal: (event) {
                if (event is PointerScrollEvent && event.scrollDelta.dy != 0) {
                  _nudgeVolume(event.scrollDelta.dy < 0 ? 0.05 : -0.05);
                }
              },
              child: const SizedBox.expand(),
            ),
          ),
        if (_session.advanceSeconds != null && _menu == null && !_panelOpen)
          Positioned(
            left: 12,
            top: 0,
            right: panelWidth + 12,
            height: videoHeight,
            child: _NextCard(_session),
          ),
        if (_menu != null)
          Positioned(
            top: 0,
            left: 0,
            right: panelWidth,
            height: videoHeight,
            child: _options(w - panelWidth),
          ),
        if (!_full || _panelOpen)
          Positioned(
            top: side ? 0 : videoHeight,
            right: 0,
            width: side ? panelWidth : w,
            bottom: 0,
            child: _choices(side),
          ),
      ],
    );
  }

  Widget _surface() {
    final next = _session.preparing;
    final active = _session.visible;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Before promoting the new frame, keep the old view above it. The
          // pending texture participates in layout without replacing the route.
          if (next != null) _layer(next),
          if (active != null) _layer(active),
        ],
      ),
    );
  }

  Widget _layer(PlaybackBackend backend) => KeyedSubtree(
    key: ObjectKey(backend),
    child: IgnorePointer(child: backend.buildSurface()),
  );

  Widget _draggableTitle(Widget child) {
    final drag = widget.request.dragRegion;
    if (_full || drag == null) return child;
    return drag(
      SizedBox(
        height: 48,
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
  }

  bool _rateBelowTitle(double width, bool side) =>
      _controls &&
      _session.canEnhance &&
      width - (!_full && !side ? widget.request.captionWidth : 0) < 350;

  Widget _hud(double h, double w, bool side) {
    final s = _session;
    final compact = w < 530;
    final showDownload =
        widget.request.onDownload != null ||
        widget.request.onDownloadLine != null;
    final canChange = s.ready && !s.loading;
    final choice = s.requestedChoice;
    final endSpace =
        (s.showsRate && w >= 175 && !_rateBelowTitle(w, side) ? 106 : 6) +
        (!_full && !side ? widget.request.captionWidth : 0);
    final titleSpace =
        w -
        endSpace -
        48 -
        (widget.window == null ? 0 : 40) -
        (showDownload ? 48 : 0) -
        (s.subtitles.isEmpty ? 0 : 48);
    return Column(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xda00040a), Color(0x0000040a)],
            ),
          ),
          child: Row(
            children: [
              IconButton(
                key: const Key('back'),
                tooltip: _full ? '退出全屏' : '返回',
                onPressed: _back,
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child: _draggableTitle(
                  Text(
                    '${widget.request.detail.title} · ${choice.episode.title}'
                    '${_many ? ' · 线路 ${s.lineNumber(choice.line)}' : ''}',
                    key: const Key('playing-episode'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: compact ? 14 : 18,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (s.canEnhance && titleSpace >= 44)
                _PictureSwitch(
                  expanded: titleSpace >= 220,
                  enabled: s.enhanced,
                  onChanged: canChange && !s.testing ? s.setEnhanced : null,
                ),
              if (widget.window != null && !widget.request.probe)
                IconButton(
                  key: const Key('player-float'),
                  tooltip: '悬浮播放',
                  onPressed: s.testing ? null : _float,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 40,
                    height: 44,
                  ),
                  icon: const Icon(
                    Icons.picture_in_picture_alt_rounded,
                    size: 21,
                  ),
                ),
              if (showDownload)
                IconButton(
                  key: const Key('download'),
                  tooltip: '下载',
                  onPressed: s.testing ? null : _chooseDownload,
                  icon: const Icon(Icons.download_outlined),
                ),
              if (s.subtitles.isNotEmpty)
                IconButton(
                  tooltip: '字幕',
                  onPressed: () => _openMenu('subtitle'),
                  icon: const Icon(Icons.subtitles_outlined),
                ),
              SizedBox(width: endSpace.toDouble()),
            ],
          ),
        ),
        if (s.error != null)
          Flexible(
            child: _PlaybackError(
              code: s.error!,
              challenge:
                  s.challenge != null && widget.request.onChallenge != null,
              full: _full,
              onRetry: _retry,
              onBack: _back,
              onSwitch: widget.request.requestAnother == null
                  ? null
                  : () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      widget.request.requestAnother!(s.requestedNumber);
                      s.background(true);
                      Navigator.of(context).pop();
                    },
            ),
          ),
        DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x4400040a), Color(0xdd00040a)],
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_showTimeline(h)) _Timeline(session: s, onDrag: _controlDrag),
              Row(
                children: [
                  IconButton(
                    tooltip: s.completed
                        ? '重播'
                        : s.playing
                        ? '暂停'
                        : '播放',
                    key: const Key('play'),
                    iconSize: 26,
                    icon: Icon(
                      s.completed
                          ? Icons.replay
                          : s.playing
                          ? Icons.pause
                          : Icons.play_arrow,
                    ),
                    onPressed: canChange ? s.toggle : null,
                  ),
                  if (w >= 700)
                    IconButton(
                      key: const Key('previous'),
                      tooltip: '上一集 (P)',
                      onPressed: !s.loading && s.index > 0 ? s.previous : null,
                      icon: const Icon(Icons.skip_previous_rounded),
                    ),
                  IconButton(
                    key: const Key('next'),
                    tooltip: '下一集',
                    icon: const Icon(Icons.skip_next),
                    onPressed: !s.loading && s.hasNext ? s.next : null,
                  ),
                  if (w >= 750) ...[
                    IconButton(
                      key: const Key('rewind'),
                      tooltip: '后退 10 秒',
                      onPressed: canChange ? () => _skip(-10) : null,
                      icon: const Icon(Icons.replay_10),
                    ),
                    IconButton(
                      key: const Key('forward'),
                      tooltip: '前进 10 秒',
                      onPressed: canChange ? () => _skip(10) : null,
                      icon: const Icon(Icons.forward_10),
                    ),
                  ],
                  if (w >= (_full ? 312 : 250))
                    _SoundControl(
                      s: s,
                      inline: w >= 620,
                      onDrag: _controlDrag,
                      onOpen: () => _openMenu('sound'),
                    ),
                  const Spacer(),
                  if (w >= 470 && !widget.request.preview)
                    _AutoNextButton(s, dense: w < 600),
                  TextButton(
                    key: const Key('rate'),
                    onPressed: canChange ? () => _openMenu('rate') : null,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white,
                      minimumSize: const Size(40, 44),
                    ),
                    child: Text(
                      '${s.rate.toString().replaceFirst(RegExp(r"\.0$"), "")}×',
                    ),
                  ),
                  if (_full)
                    TextButton(
                      key: const Key('episodes'),
                      onPressed: _togglePanel,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                        minimumSize: const Size(48, 44),
                      ),
                      child: const Text('选集'),
                    ),
                  IconButton(
                    key: const Key('fullscreen'),
                    tooltip: _full ? '退出全屏' : '全屏',
                    onPressed: _toggleFull,
                    icon: Icon(
                      _full ? Icons.fullscreen_exit : Icons.fullscreen,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _options(double videoWidth) {
    final rate = _menu == 'rate';
    final sound = _menu == 'sound';
    const rates = PlaybackPreferences.rates;
    return ColoredBox(
      color: Colors.black87,
      child: Stack(
        children: [
          Positioned.fill(child: GestureDetector(onTap: () => _openMenu(null))),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 28),
              child: Wrap(
                alignment: WrapAlignment.center,
                spacing: 7,
                runSpacing: 6,
                children: [
                  if (sound)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              IconButton(
                                key: const Key('mute-toggle'),
                                tooltip: _session.muted ? '取消静音' : '静音',
                                onPressed: _session.toggleMute,
                                icon: Icon(
                                  _session.muted
                                      ? Icons.volume_off_rounded
                                      : Icons.volume_up_rounded,
                                ),
                              ),
                              Expanded(
                                child: _GainSlider(
                                  s: _session,
                                  onDrag: _controlDrag,
                                ),
                              ),
                              Text(
                                '${(_session.volume * 100).round()}%',
                                style: const TextStyle(color: Colors.white),
                              ),
                            ],
                          ),
                          if (!widget.request.preview && videoWidth < 470)
                            _AutoNextButton(_session),
                        ],
                      ),
                    )
                  else if (rate)
                    for (final value in rates)
                      ChoiceChip(
                        selected: _session.rate == value,
                        label: Text('$value×'),
                        onSelected: (_) {
                          unawaited(_session.setRate(value));
                          _openMenu(null);
                        },
                      )
                  else
                    for (int i = -1; i < _session.subtitles.length; i++)
                      ChoiceChip(
                        selected: (_session.subtitle ?? -1) == i,
                        label: Text(
                          i < 0 ? '关闭字幕' : _session.subtitles[i].name,
                        ),
                        onSelected: (_) {
                          unawaited(_session.setSubtitle(i < 0 ? null : i));
                          _openMenu(null);
                        },
                      ),
                ],
              ),
            ),
          ),
          Positioned(
            top: 0,
            right: 0,
            child: IconButton(
              tooltip: '关闭',
              onPressed: () => _openMenu(null),
              icon: const Icon(Icons.close),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _measureLines([String? single]) async {
    final test = widget.request.measureLines;
    if (test == null || _session.loading || _session.testing) return;
    final selected = _session.selection;
    await _session.withLineTest(() async {
      if (!mounted) return null;
      return test(context, selected, _full, single);
    });
    if (!mounted) return;
    setState(() {
      _browse = null;
      _controls = true;
    });
    _scheduleHide();
  }

  Widget _choices(bool side) {
    final s = _session;
    final line = _shown;
    final items = line.episodes;
    final wider = items.any(
      (e) => e.number == null && e.title.runes.length > 3,
    );
    final selected = s.pending ?? s.selection;
    final readings =
        widget.request.lineTimings?.call(selected) ??
        const <String, LineTiming>{};
    final canMeasure = widget.request.measureLines != null;
    final onlyTime = _many ? null : readings[line.id];
    final activeIndex = line.id == selected.line.id
        ? items.indexWhere((e) => e.id == selected.episode.id)
        : -1;
    final ranges = EpisodeRanges(items);
    return ColoredBox(
      color: _panel,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Column(
          children: [
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  const Text(
                    '选集',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _draggableTitle(
                      Text(
                        onlyTime != null
                            ? '${onlyTime.sameEpisode ? '首帧' : '上次'} ${onlyTime.duration}'
                            : widget.request.detail.complete
                            ? '共 ${items.length} 集'
                            : widget.request.source == null
                            ? '已下载 ${items.length} 集'
                            : '已收录 ${items.length} 集',
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xffa9b9cf),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                  if (canMeasure)
                    TextButton.icon(
                      key: const Key('player-line-tests'),
                      onPressed: s.loading || s.testing
                          ? null
                          : () => _measureLines(),
                      style: TextButton.styleFrom(
                        foregroundColor: _accent,
                        minimumSize: const Size(52, 40),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      icon: const Icon(Icons.speed_rounded, size: 18),
                      label: const Text('测速'),
                    ),
                  if (!_full && side && widget.request.captionWidth > 0)
                    SizedBox(width: widget.request.captionWidth),
                  if (_panelOpen)
                    IconButton(
                      key: const Key('close-panel'),
                      tooltip: '关闭选集',
                      onPressed: _togglePanel,
                      icon: const Icon(Icons.close),
                    ),
                ],
              ),
            ),
            if (_many)
              LineStrip(
                lines: widget.request.detail.lines,
                selected: line,
                onSelect: _chooseLine,
                timings: readings,
                onTest: !canMeasure || s.loading || s.testing
                    ? null
                    : (line) => _measureLines(line.id),
                loading: s.loading && _browse == null,
              ),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('locate'),
                      onPressed: _locate,
                      style: TextButton.styleFrom(foregroundColor: _accent),
                      child: Text(
                        _browse != null
                            ? '未匹配同集，请选集'
                            : s.loading && _many
                            ? '加载 ${selected.episode.title}'
                            : '当前 ${s.current.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
                ),
                if (ranges.enabled)
                  IconButton(
                    tooltip: '按集数跳转',
                    key: const Key('jump-to-range'),
                    onPressed: () => setState(() => _rangesOpen = !_rangesOpen),
                    icon: Icon(
                      _rangesOpen
                          ? Icons.grid_view_rounded
                          : Icons.format_list_numbered_rounded,
                      color: _rangesOpen ? _accent : const Color(0xffc9d7e8),
                      size: 21,
                    ),
                  ),
                TextButton.icon(
                  key: const Key('order'),
                  onPressed: () {
                    setState(() {
                      _reverse = !_reverse;
                      _rangesOpen = false;
                    });
                    if (_grid.hasClients) _grid.jumpTo(0);
                  },
                  icon: const Icon(Icons.sort, size: 18),
                  label: Text(_reverse ? '倒序' : '正序'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (_rangesOpen && ranges.enabled) {
                    // Keep the chooser in this panel so it rotates with the
                    // video even on devices where native rotation is locked.
                    return GridView.builder(
                      key: const Key('range-list'),
                      primary: false,
                      padding: const EdgeInsets.only(bottom: 14),
                      itemCount: ranges.count,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: (constraints.maxWidth / 130)
                            .floor()
                            .clamp(1, 5),
                        mainAxisExtent: 48,
                        crossAxisSpacing: 8,
                        mainAxisSpacing: 8,
                      ),
                      itemBuilder: (context, k) {
                        final g = _reverse ? ranges.count - 1 - k : k;
                        return FilledButton(
                          key: ValueKey('jump-range-$g'),
                          style: FilledButton.styleFrom(
                            backgroundColor: _slate,
                            foregroundColor:
                                activeIndex >= 0 &&
                                    g == ranges.groupOf(activeIndex)
                                ? _accent
                                : Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                          ),
                          onPressed: () => _jumpToEpisode(
                            _reverse ? ranges.end(g) - 1 : ranges.start(g),
                          ),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(ranges.label(g)),
                          ),
                        );
                      },
                    );
                  }
                  _columns = ((constraints.maxWidth + 8) / (wider ? 106 : 60))
                      .floor()
                      .clamp(1, 12)
                      .toInt();
                  return GridView.builder(
                    controller: _grid,
                    primary: false,
                    padding: const EdgeInsets.only(bottom: 14),
                    itemCount: items.length,
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: _columns,
                      mainAxisSpacing: 8,
                      crossAxisSpacing: 8,
                      mainAxisExtent: 48,
                    ),
                    itemBuilder: (context, k) {
                      final index = _reverse ? items.length - 1 - k : k;
                      final e = items[index];
                      final current = index == activeIndex;
                      final text = e.number != null
                          ? e.number.toString().padLeft(2, '0')
                          : e.title;
                      return Semantics(
                        selected: current,
                        label: e.title,
                        child: FilledButton(
                          key: ValueKey('episode-${e.id}'),
                          style: FilledButton.styleFrom(
                            textStyle: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(fontWeight: FontWeight.w600),
                            backgroundColor: current ? _accent : _slate,
                            foregroundColor: current
                                ? Colors.black
                                : Colors.white,
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => _select(e),
                          child: Text(
                            text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _failure(String code) => switch (code) {
  'LOGIN_REQUIRED' => '片源需要登录',
  'VERIFICATION_REQUIRED' => '片源需要验证',
  'DNS_FILTERED' => '虚拟地址受限，请检查片源页的本机代理',
  'POLICY_DENIED' => '无法安全访问该媒体地址，请更换线路',
  'UNSUPPORTED_MEDIA' => '不支持的媒体格式',
  'OFFLINE_KEY_STORAGE' => '请解锁设备后重试',
  'OFFLINE_KEY_EXPIRED' ||
  'OFFLINE_KEY_MISSING' ||
  'OFFLINE_KEY_INVALID' => '离线授权不可用，请联网后在下载页重试',
  'NOT_FOUND' => '剧集或离线文件不可用',
  'TIMEOUT' => '连接超时',
  'NO_MEDIA' => '未取得视频',
  'RATE_LIMITED' => '请求过于频繁，请稍后重试',
  'ACCESS_DENIED' => '播放授权不可用',
  'CANCELLED' => '播放已暂停',
  _ => '播放失败',
};

class _PlaybackError extends StatelessWidget {
  const _PlaybackError({
    required this.code,
    required this.challenge,
    required this.full,
    required this.onRetry,
    required this.onBack,
    this.onSwitch,
  });
  final VoidCallback? onSwitch;
  final String code;
  final bool challenge, full;
  final VoidCallback onRetry, onBack;

  @override
  Widget build(BuildContext context) {
    final label = challenge
        ? (code == 'LOGIN_REQUIRED' ? '去原站登录' : '去原站验证')
        : code == 'CANCELLED'
        ? '继续'
        : '重试';
    final reason = _failure(code);
    return LayoutBuilder(
      builder: (context, box) {
        final slim = box.maxHeight < 184 || box.maxWidth < 360;
        final retry = FilledButton.icon(
          key: const Key('retry'),
          style: FilledButton.styleFrom(
            minimumSize: Size(66, slim ? 36 : 42),
            padding: const EdgeInsets.symmetric(horizontal: 15),
            foregroundColor: const Color(0xff09282a),
            backgroundColor: _accent,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: Theme.of(context).textTheme.labelLarge
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          onPressed: onRetry,
          icon: Icon(
            challenge ? Icons.lock_open_rounded : Icons.refresh_rounded,
            size: 18,
          ),
          label: Text(label),
        );
        final alternative = TextButton(
          key: const Key('error-change-source'),
          onPressed: onSwitch,
          style: TextButton.styleFrom(
            foregroundColor: _accent,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            minimumSize: const Size(56, 38),
          ),
          child: const Text('换片源'),
        );
        final title = Text(
          reason,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: Colors.white,
            fontSize: slim ? 14 : 18,
            fontWeight: FontWeight.w600,
          ),
        );
        return Center(
          child: Semantics(
            liveRegion: true,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Container(
                padding: slim
                    ? const EdgeInsets.fromLTRB(15, 7, 7, 7)
                    : const EdgeInsets.symmetric(vertical: 22, horizontal: 32),
                decoration: BoxDecoration(
                  color: const Color(0xf0111c2a),
                  borderRadius: BorderRadius.circular(slim ? 14 : 20),
                  border: Border.all(color: const Color(0x30a9b9cf)),
                ),
                child: slim
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          title,
                          const SizedBox(width: 12),
                          if (onSwitch != null) alternative,
                          retry,
                        ],
                      )
                    : Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            challenge
                                ? Icons.lock_outline_rounded
                                : Icons.videocam_off_outlined,
                            size: 31,
                            color: const Color(0xffa9b9cf),
                          ),
                          const SizedBox(height: 12),
                          title,
                          const SizedBox(height: 18),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextButton(
                                onPressed: onBack,
                                style: TextButton.styleFrom(
                                  foregroundColor: const Color(0xffc7d4e4),
                                ),
                                child: Text(full ? '退出全屏' : '返回'),
                              ),
                              if (onSwitch != null) alternative,
                              const SizedBox(width: 12),
                              retry,
                            ],
                          ),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _LoadingStatus extends StatefulWidget {
  const _LoadingStatus({
    super.key,
    required this.session,
    required this.compact,
  });
  final PlaybackSession session;
  final bool compact;
  @override
  State<_LoadingStatus> createState() => _LoadingStatusState();
}

class _LoadingStatusState extends State<_LoadingStatus> {
  Timer? _refresh;
  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final seconds = s.waitMs ~/ 1000;
    final elapsed = s.totalWaitMs ~/ 1000;
    final continued = s.loading && s.switchReason != null && elapsed > seconds;
    final clock = continued ? '累计 $elapsed 秒' : '$seconds 秒';
    final showSkip = seconds >= 2 && s.canSkipLine;
    final showBack = seconds >= 2 && s.canCancelSwitch;
    final dest = s.pending;
    final multiple = s.request.detail.lines.length > 1;
    final progress = s.seeking
        ? '正在定位画面'
        : !s.loading
        ? '正在缓冲'
        : s.preparing == null && s.request.source != null && !s.request.preview
        ? '正在获取播放地址'
        : '正在加载画面';
    final line = dest == null ? s.line : dest.line;
    final number = s.lineNumber(line);
    final message = s.switchReason != null && s.loading
        ? '${s.switchReason}，切换至线路 $number'
        : multiple
        ? '线路 $number · $progress'
        : progress;
    final compact = widget.compact;
    return Material(
      borderRadius: BorderRadius.circular(14),
      color: const Color(0xe3101d2c),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 14,
          vertical: compact ? 3 : 6,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: compact ? 17 : 21,
              child: MediaQuery.disableAnimationsOf(context)
                  ? const Icon(
                      Icons.hourglass_empty_rounded,
                      size: 16,
                      color: _accent,
                    )
                  : const CircularProgressIndicator(
                      color: _accent,
                      strokeWidth: 2.5,
                    ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Semantics(
                label: message,
                liveRegion: true,
                child: ExcludeSemantics(
                  child: Text(
                    compact && (showSkip || showBack || continued)
                        ? '线路 $number · $clock'
                        : '$message${elapsed >= 1 ? ' · $clock' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: compact ? 12 : 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            if (showSkip)
              TextButton(
                key: const Key('try-next-line'),
                onPressed: s.skipLine,
                style: TextButton.styleFrom(
                  minimumSize: const Size(56, 38),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  foregroundColor: _accent,
                ),
                child: Text(compact ? '换线' : '立即换线'),
              ),
            if (showBack)
              IconButton(
                key: const Key('cancel-changing'),
                tooltip: '取消切换，回到原画面',
                onPressed: s.cancelSwitch,
                icon: const Icon(Icons.close_rounded, size: 18),
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                padding: EdgeInsets.zero,
              ),
            if (!showSkip && !showBack) const SizedBox(height: 34),
          ],
        ),
      ),
    );
  }
}

/// The hidden HUD leaves the upper half of a four-pixel track and
/// twelve-pixel thumb at the physical screen edge. No slider or focus node
/// is mounted here. Repainting follows the clock independently of the video.
class _EdgeProgress extends CustomPainter {
  _EdgeProgress(this.session) : super(repaint: session);
  final PlaybackSession session;
  @override
  void paint(Canvas canvas, Size size) {
    final total = session.duration.inMicroseconds;
    if (size.isEmpty || total <= 0) return;
    double x(Duration t) =>
        (t.inMicroseconds / total).clamp(0.0, 1.0) * size.width;
    final played = x(session.position);
    final buffered = x(session.bufferedPosition);
    final paint = Paint();
    void line(double start, double end, Color color) {
      if (end > start) {
        canvas.drawRect(
          Rect.fromLTRB(start, size.height - 2, end, size.height + 2),
          paint..color = color,
        );
      }
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);
    line(0, size.width, const Color(0x955b7187));
    line(played, buffered, const Color(0xbddcebfa));
    line(0, played, _accent);
    canvas.drawCircle(Offset(played, size.height), 6, paint..color = _accent);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_EdgeProgress oldDelegate) =>
      oldDelegate.session != session;
}

class _Timeline extends StatefulWidget {
  const _Timeline({required this.session, required this.onDrag});
  final PlaybackSession session;
  final ValueChanged<bool> onDrag;
  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  double? dragging;
  @override
  void dispose() {
    if (dragging != null) {
      final session = widget.session;
      final onDrag = widget.onDrag;
      scheduleMicrotask(() {
        session.endDrag();
        onDrag(false);
      });
    }
    super.dispose();
  }

  String _clock(Duration t) {
    String two(int n) => n.toString().padLeft(2, '0');
    final hours = t.inHours;
    return '${hours > 0 ? "$hours:" : ""}${two(t.inMinutes % 60)}:${two(t.inSeconds % 60)}';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.session,
    builder: (context, child) {
      final s = widget.session;
      final max = math.max(1, s.duration.inMilliseconds).toDouble();
      final value = (dragging ?? s.position.inMilliseconds.toDouble())
          .clamp(0.0, max)
          .toDouble();
      final buffered = s.bufferedPosition.inMilliseconds
          .toDouble()
          .clamp(0.0, max)
          .toDouble();
      final slider = SliderTheme(
        data: SliderTheme.of(context).copyWith(
          trackHeight: 4,
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
        ),
        child: Slider(
          key: const Key('timeline'),
          min: 0,
          max: max,
          value: value,
          secondaryTrackValue: buffered > value ? buffered : null,
          secondaryActiveColor: const Color(0xbddcebfa),
          inactiveColor: const Color(0x655b7187),
          activeColor: _accent,
          semanticFormatterCallback: (v) =>
              '${_clock(Duration(milliseconds: v.round()))}${buffered > v ? '，已缓冲至 ${_clock(Duration(milliseconds: buffered.round()))}' : ''}',
          onChangeStart: (_) {
            s.startDrag();
            widget.onDrag(true);
          },
          onChanged: s.loading || !s.ready || s.duration <= Duration.zero
              ? null
              : (v) => setState(() => dragging = v),
          onChangeEnd: (v) {
            setState(() => dragging = null);
            widget.onDrag(false);
            unawaited(s.seek(Duration(milliseconds: v.toInt())));
          },
        ),
      );
      final elapsed = _clock(Duration(milliseconds: value.toInt()));
      final duration = _clock(s.duration);
      final ahead =
          s.remote &&
              s.duration > Duration.zero &&
              buffered > value &&
              dragging == null
          ? Text(
              '缓冲 ${((buffered - value) / 1000).ceil()}s',
              key: const Key('buffer-ahead'),
              textScaler: TextScaler.noScaling,
              style: const TextStyle(
                fontSize: 10,
                height: 1.23,
                color: const Color(0xffc6dbea),
              ),
            )
          : null;
      return SizedBox(
        height: 32,
        child: Row(
          children: [
            const SizedBox(width: 12),
            Text(elapsed, style: const TextStyle(fontSize: 12)),
            Expanded(child: slider),
            if (s.remote && s.duration > Duration.zero) ...[
              SizedBox(
                width: s.duration.inHours > 0 ? 72 : 54,
                child: Tooltip(
                  message: buffered > value
                      ? '已缓冲至 ${_clock(s.bufferedPosition)}'
                      : '等待缓冲',
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          duration,
                          style: const TextStyle(fontSize: 12, height: 1.16),
                        ),
                        if (ahead != null) ahead,
                      ],
                    ),
                  ),
                ),
              ),
            ] else
              Text(duration, style: const TextStyle(fontSize: 12)),
            const SizedBox(width: 12),
          ],
        ),
      );
    },
  );
}
