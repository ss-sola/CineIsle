import 'dart:async';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:media_kit_video/media_kit_video.dart' as mk;

import 'media_gateway.dart' show VodView;
import 'picture.dart';

/// Instances are bound to one decoded item. Do not reuse the one-shot first
/// frame signal to mark subsequent episodes as ready.
abstract class PlaybackBackend extends ChangeNotifier {
  Duration position = Duration.zero;
  Duration buffered = Duration.zero;
  Duration duration = Duration.zero;
  bool playing = false;
  bool buffering = false;
  bool completed = false;
  String? failure;
  bool get hasVisualFrame;
  PictureOutput? get picture => null;
  bool get hasPresentationClock => false;

  /// A timestamp for a presented video frame, never the requested playhead.
  /// Not all engines can provide it.
  Future<Duration?> presentedPosition() async => null;
  Widget buildSurface();
  Future<void> open(Uri location, Duration start, double rate);

  /// Activation is the first permitted audible output. Initial gain must
  /// be applied atomically to avoid a loud frame on line or episode changes.
  Future<void> activate({double volume = 1}) async {}
  Future<void> setVolume(double volume) async {}
  Future<void> playback(bool play);
  Future<void> seek(Duration value);
  Future<void> rate(double value);
  Future<void> subtitle(Uri? location, String? label);
  Future<void> release();
}

class MediaKitBackend extends PlaybackBackend {
  PictureOutput? _picture;
  @override
  PictureOutput? get picture =>
      _picture ??= Platform.isAndroid || Platform.isIOS
      ? TexturePicture.create()
      : MpvPicture(_player, _video);
  final _player = kit.Player(
    configuration: const kit.PlayerConfiguration(
      title: 'CineIsle',
      protocolWhitelist: ['file', 'http', 'tcp', 'crypto'],
    ),
  );
  // On Android the GPU video output may signal a non-zero surface but fail
  // EGL context creation. MediaCodec sends decoded frames to the Surface.
  late final _video = mk.VideoController(
    _player,
    configuration: Platform.isAndroid
        ? const mk.VideoControllerConfiguration(
            vo: 'mediacodec_embed',
            hwdec: 'mediacodec',
            androidAttachSurfaceAfterVideoParameters: false,
          )
        : const mk.VideoControllerConfiguration(),
  );
  final _subscriptions = <StreamSubscription<dynamic>>[];
  final _stop = Completer<void>();
  bool _released = false;
  bool _visual = false;
  Duration origin = Duration.zero;
  Duration? _viewDuration;
  late Uri _original;
  bool _changingView = false;
  // A route change can pause playback while a seek rebuilds the HLS view.
  // Use the most recent command when the new playlist is actually opened.
  bool? _requestedPlayback;
  @override
  bool get hasPresentationClock => !Platform.isAndroid;
  Future<void> useView(
    VodView view,
    Duration at,
    bool play,
    double speed,
  ) async {
    if (_released) return;
    _viewDuration = view.duration;
    origin = view.start;
    final first = at - view.start;
    await _loadView(view.uri, first, play, speed);
  }

  Future<void> _loadView(
    Uri uri,
    Duration start,
    bool play,
    double speed,
  ) async {
    _changingView = true;
    completed = false;
    buffering = true;
    buffered = Duration.zero;
    notifyListeners();
    try {
      final native = _player.platform;
      if (native is kit.NativePlayer) {
        // Include decoding context *before* the requested timestamp. Near
        // a TS boundary, the first random-access frame can be seconds later.
        await native.setProperty('hr-seek-demuxer-offset', '2.0');
      }
      if (_released) return;
      await _player.open(
        kit.Media(uri.toString(), start: start > Duration.zero ? start : null),
        play: _requestedPlayback ?? play,
      );
      if (!_released && speed != 1) await _player.setRate(speed);
    } finally {
      _changingView = false;
    }
  }

  @override
  bool get hasVisualFrame => _visual;

  @override
  Future<Duration?> presentedPosition() async {
    final n = _player.platform;
    if (_released || _changingView || !_visual || n is! kit.NativePlayer)
      return null;
    try {
      if (await n.getProperty('seeking') == 'yes' || _released) return null;
      // playback-time jumps optimistically when a seek is requested. The
      // decoder's time-pos follows the displayed frame, once seeking ends.
      final picture = await n.getProperty('video-frame-info');
      if (picture.isEmpty || picture == '{}' || _released) return null;
      final value = double.tryParse(await n.getProperty('time-pos'));
      if (await n.getProperty('paused-for-cache') == 'yes' ||
          await n.getProperty('seeking') == 'yes')
        return null;
      if (_released || value == null || !value.isFinite || value.isNegative)
        return null;
      return origin + Duration(milliseconds: (value * 1000).round());
    } catch (_) {
      return null;
    }
  }

  MediaKitBackend() {
    _listen(_player.stream.playing, (v) => playing = v);
    _listen(_player.stream.buffering, (v) => buffering = v);
    _listen(_player.stream.position, (v) => position = origin + v);
    _listen(_player.stream.duration, (v) => duration = _viewDuration ?? v);
    _listen(
      _player.stream.buffer,
      (v) => buffered = v > Duration.zero ? origin + v : Duration.zero,
    );
    _listen(_player.stream.completed, (v) => completed = !_changingView && v);
    _listen(_player.stream.error, (_) {
      failure = 'MEDIA_UNPLAYABLE';
      if (!_stop.isCompleted) _stop.complete();
    });
  }

  void _listen<T>(Stream<T> events, void Function(T) update) {
    _subscriptions.add(
      events.listen((value) {
        if (_released) return;
        update(value);
        notifyListeners();
      }),
    );
  }

  @override
  Widget buildSurface() {
    final output = picture;
    final separateSubtitles =
        output is TexturePicture &&
        !(_player.platform?.configuration.libass ?? false);
    final video = mk.Video(
      controller: _video,
      controls: mk.NoVideoControls,
      subtitleViewConfiguration: mk.SubtitleViewConfiguration(
        visible: !separateSubtitles,
      ),
      // The route is the sole owner of orientation. Disposing the outgoing
      // video must not reset the orientation of an incoming episode.
      onEnterFullscreen: () async {},
      onExitFullscreen: () async {},
      fit: BoxFit.contain,
      pauseUponEnteringBackgroundMode: false,
      resumeUponEnteringForegroundMode: false,
    );
    final filtered = output?.wrap(video) ?? video;
    if (!separateSubtitles) return filtered;
    // Keep Flutter subtitles outside the texture filter, including on pause.
    return Stack(
      fit: StackFit.expand,
      children: [
        filtered,
        mk.SubtitleView(
          controller: _video,
          configuration: const mk.SubtitleViewConfiguration(),
        ),
      ],
    );
  }

  @override
  Future<void> open(Uri location, Duration start, double rate) async {
    _original = location;
    final visual = _video.waitUntilFirstFrameRendered;
    await _player.setVolume(0);
    if (_released) throw const SourceException('CANCELLED');
    // A literal 0 forces an initial seek in mpv, re-reading the HLS maps
    // and first fragments. Leave start unset for a fresh play.
    final native = _player.platform;
    if (native is kit.NativePlayer && location.host == '127.0.0.1') {
      // The loopback server is waiting for HTTPS upstream (including a
      // permitted replica). Do not abort a valid first range at mpv's 5 s.
      await native.setProperty('network-timeout', '15');
      if (location.path.endsWith('.m3u8')) {
        // Start decoding the selected VOD as soon as streams are identified.
        // Keep mpv's normal forward cache and recovery on a real underrun.
        await native.setProperty('cache-pause-initial', 'no');
        // Limit the initial format analysis on short HLS segments. Do not
        // skip stream detection, change the whitelist or disable buffering.
        await native.setProperty('demuxer-lavf-analyzeduration', '1');
        await native.setProperty('demuxer-lavf-probesize', '524288');
      }
    }
    if (_released) throw const SourceException('CANCELLED');
    await _player.open(
      kit.Media(
        location.toString(),
        start: start > Duration.zero ? start : null,
      ),
    );
    if (_released) throw const SourceException('CANCELLED');
    if (rate != 1) await _player.setRate(rate);
    await Future.any<void>([visual, _stop.future]);
    if (_released) throw const SourceException('CANCELLED');
    if (failure != null) throw const SourceException('MEDIA_UNPLAYABLE');
    // Texture creation can precede decoding, especially when resolution is
    // known from the container. Require both video dimensions and a decoding
    // clock, never just open(), playing, or a reported duration.
    Duration? initialAndroidPosition;
    while (!_released && failure == null) {
      final s = _player.state;
      if ((s.width ?? 0) > 0 &&
          (s.height ?? 0) > 0 &&
          s.position > Duration.zero) {
        initialAndroidPosition ??= s.position;
        if (!Platform.isAndroid ||
            (s.playing &&
                !s.completed &&
                !s.buffering &&
                s.position > initialAndroidPosition)) {
          _visual = true;
          return;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    throw SourceException(_released ? 'CANCELLED' : 'MEDIA_UNPLAYABLE');
  }

  @override
  Future<void> activate({double volume = 1}) => setVolume(volume);
  @override
  Future<void> setVolume(double volume) => _player.setVolume(
    const bool.fromEnvironment('CINEISLE_MUTED_TEST')
        ? 0
        : volume.clamp(0.0, 1.0) * 100,
  );
  @override
  Future<void> playback(bool play) {
    _requestedPlayback = play;
    return play ? _player.play() : _player.pause();
  }

  @override
  Future<void> seek(Duration value) async {
    if (value < origin) {
      origin = Duration.zero;
      _viewDuration = null;
      await _loadView(
        _original,
        value,
        playing || completed,
        _player.state.rate,
      );
      return;
    }
    await _player.seek(value - origin);
  }

  @override
  Future<void> rate(double value) => _player.setRate(value);
  @override
  Future<void> subtitle(Uri? location, String? label) =>
      _player.setSubtitleTrack(
        location == null
            ? kit.SubtitleTrack.no()
            : kit.SubtitleTrack.uri(location.toString(), title: label),
      );

  @override
  Future<void> release() async {
    if (_released) return;
    _released = true;
    if (!_stop.isCompleted) _stop.complete();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    try {
      await _picture?.close();
      await _player.dispose();
    } finally {
      super.dispose();
    }
  }
}

/// Presentation-only controller. Never contacts any site or supplies actual
/// frame evidence. The route displays an explicit notice while it is used.
class PreviewBackend extends PlaybackBackend {
  PreviewBackend(this.cover);
  final Widget? cover;
  Timer? _timer;
  double _speed = 1;
  @override
  bool get hasVisualFrame => false;
  @override
  Widget buildSurface() => Stack(
    fit: StackFit.expand,
    children: [
      cover ?? const ColoredBox(color: Color(0xff112839)),
      const Align(
        alignment: Alignment.center,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black54,
            borderRadius: BorderRadius.all(Radius.circular(6)),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 4, horizontal: 8),
            child: Text(
              '模拟播放',
              style: TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        ),
      ),
    ],
  );

  @override
  Future<void> open(Uri location, Duration start, double rate) async {
    duration = const Duration(minutes: 24);
    position = start >= duration ? Duration.zero : start;
    _speed = rate;
    playing = true;
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!playing) return;
      position += Duration(milliseconds: (250 * _speed).round());
      if (position >= duration) {
        position = duration;
        playing = false;
        completed = true;
      }
      notifyListeners();
    });
  }

  @override
  Future<void> playback(bool play) async {
    playing = play;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration value) async {
    completed = false;
    position = value;
    notifyListeners();
  }

  @override
  Future<void> rate(double value) async {
    _speed = value;
  }

  @override
  Future<void> subtitle(Uri? location, String? label) async {}
  @override
  Future<void> release() async {
    _timer?.cancel();
    super.dispose();
  }
}
