import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'backend.dart';
import 'picture.dart';

/// The Android runner owns a Media3 player and texture per playback item.
/// Native first-frame events are tied to a specific player, including during
/// a switch where the previous texture remains visible until promotion.
final class AndroidHlsBackend extends PlaybackBackend {
  @override
  final picture = TexturePicture.create();
  static const _bridge = MethodChannel('cineisle/hls');
  static final _sessions = <int, AndroidHlsBackend>{};
  static int _next = 0;
  static Future<void> _receive(MethodCall call) async {
    if (call.method != 'state' || call.arguments is! Map) return;
    final data = call.arguments as Map;
    _sessions[data['id']]?._update(data);
  }

  final _id = ++_next;
  final _ready = Completer<void>();
  final _texture = ValueNotifier<(int, double)?>(null);
  double _ratio = 16 / 9;
  bool _released = false, _frame = false;
  int _sequence = 0;
  Duration? _presented;
  @override
  bool get hasPresentationClock => true;
  @override
  Future<Duration?> presentedPosition() async => _released ? null : _presented;
  int? _textureId;
  int? nativeError;
  @override
  bool get hasVisualFrame => _frame && !_released;

  void _update(Map data) {
    if (_released) return;
    final width = data['width'] as int, height = data['height'] as int;
    if (width > 0 && height > 0) {
      final pixel = (data['pixelRatio'] as num).toDouble();
      _ratio = width * (pixel > 0 && pixel.isFinite ? pixel : 1) / height;
      if (_textureId != null) _texture.value = (_textureId!, _ratio);
    }
    position = Duration(
      milliseconds: (data['position'] as int).clamp(0, 1 << 52),
    );
    duration = Duration(
      milliseconds: (data['duration'] as int).clamp(0, 1 << 52),
    );
    buffered = Duration(
      milliseconds: ((data['buffered'] as int?) ?? 0).clamp(0, 1 << 52),
    );
    playing = data['playing'] == true;
    buffering = data['buffering'] == true;
    completed = data['ended'] == true;
    final stamp = data['presentedMs'];
    if (data['presentedSequence'] == _sequence &&
        stamp is int &&
        stamp >= 0 &&
        data['frame'] == true) {
      _presented = Duration(milliseconds: stamp);
    }
    if (data['error'] != null) {
      nativeError = data['error'] as int;
      PublicHttp.mark('android-error', nativeError);
      failure = 'MEDIA_UNPLAYABLE';
    }
    if (!_frame && data['frame'] == true && width > 0 && height > 0) {
      _frame = true;
      PublicHttp.mark('android-rendered');
    }
    if (!_ready.isCompleted && (failure != null || _frame)) _ready.complete();
    notifyListeners();
  }

  @override
  Widget buildSurface() {
    final video = ValueListenableBuilder<(int, double)?>(
      valueListenable: _texture,
      builder: (context, surface, _) => surface == null
          ? const SizedBox.expand()
          : Center(
              child: AspectRatio(
                aspectRatio: surface.$2,
                child: Texture(textureId: surface.$1),
              ),
            ),
    );
    return picture?.wrap(video) ?? video;
  }

  @override
  Future<void> open(Uri location, Duration start, double rate) async {
    if (_released) throw const SourceException('CANCELLED');
    if (location.scheme != 'http' ||
        location.host != '127.0.0.1' ||
        !location.hasPort ||
        location.hasQuery ||
        location.hasFragment ||
        location.userInfo.isNotEmpty ||
        !RegExp(r'^/[a-zA-Z0-9_-]{32}/[0-9]+\.m3u8$').hasMatch(location.path)) {
      throw const SourceException('POLICY_DENIED');
    }
    if (_sessions.isEmpty) _bridge.setMethodCallHandler(_receive);
    _sessions[_id] = this;
    try {
      final id = await _bridge.invokeMethod<int>('open', {
        'id': _id,
        'uri': location.toString(),
        'position': start.inMilliseconds,
        'rate': rate,
      });
      if (_released) throw const SourceException('CANCELLED');
      if (id == null) throw const SourceException('MEDIA_UNPLAYABLE');
      _textureId = id;
      _texture.value = (id, _ratio);
      await _ready.future;
      if (_released) throw const SourceException('CANCELLED');
      if (failure != null || !_frame)
        throw const SourceException('MEDIA_UNPLAYABLE');
    } on PlatformException {
      throw const SourceException('MEDIA_UNPLAYABLE');
    }
  }

  Future<void> _send(String method, Map<String, Object> options) async {
    if (!_released)
      await _bridge.invokeMethod<void>(method, {'id': _id, ...options});
  }

  @override
  Future<void> activate({double volume = 1}) => setVolume(volume);
  @override
  Future<void> setVolume(double volume) => _send('volume', {
    'gain': const bool.fromEnvironment('CINEISLE_MUTED_TEST')
        ? 0.0
        : volume.clamp(0.0, 1.0),
  });
  @override
  Future<void> playback(bool play) => _send('play', {'on': play});
  @override
  Future<void> seek(Duration position) {
    _presented = null;
    buffered = Duration.zero;
    return _send('seek', {
      'position': position.inMilliseconds,
      'sequence': ++_sequence,
    });
  }

  @override
  Future<void> rate(double value) => _send('rate', {'rate': value});
  @override
  Future<void> subtitle(Uri? location, String? label) async {
    if (location != null) throw const SourceException('UNSUPPORTED_MEDIA');
  }

  @override
  Future<void> release() async {
    if (_released) return;
    _released = true;
    if (!_ready.isCompleted) _ready.complete();
    final opened = _sessions.remove(_id) != null;
    try {
      if (opened) await _bridge.invokeMethod<void>('release', {'id': _id});
    } on PlatformException {
      // Native teardown also releases outstanding sessions.
    } on MissingPluginException {
      // A detached activity cannot service a method channel.
    } finally {
      await picture?.close();
      _texture.dispose();
      super.dispose();
    }
  }
}
