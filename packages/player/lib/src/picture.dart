import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart' as kit;
import 'package:media_kit_video/media_kit_video.dart' as mk;

const _shaders = 'packages/cineisle_player/shaders';

/// One output per video. No shader work is scheduled before a frame is promoted.
abstract class PictureOutput {
  Widget wrap(Widget video);
  void enable(bool value, VoidCallback onFailure);
  Future<void> close();
}

/// MediaCodec outputs directly to a Surface. Filter its composited texture,
/// not the HUD, without rebuilding the codec or changing the Media3 graph.
class TexturePicture implements PictureOutput {
  static TexturePicture? create() =>
      ui.ImageFilter.isShaderFilterSupported ? TexturePicture._() : null;
  TexturePicture._();
  final _filter = ValueNotifier<ui.ImageFilter?>(null);
  ui.FragmentShader? _shader;
  int _revision = 0;

  @override
  Widget wrap(Widget video) => ValueListenableBuilder(
    valueListenable: _filter,
    child: video,
    builder: (_, filter, child) => ImageFiltered(
      enabled: filter != null,
      imageFilter: filter ?? ui.ImageFilter.blur(),
      child: child,
    ),
  );

  @override
  Future<void> enable(bool value, VoidCallback onFailure) async {
    final revision = ++_revision;
    if (!value) {
      _filter.value = null;
      return;
    }
    try {
      if (_shader == null) {
        final program = await ui.FragmentProgram.fromAsset(
          '$_shaders/picture.frag',
        );
        if (revision != _revision) return;
        _shader = program.fragmentShader();
      }
      _filter.value = ui.ImageFilter.shader(_shader!);
    } catch (_) {
      if (revision == _revision) onFailure();
    }
  }

  @override
  Future<void> close() async {
    _revision++;
    _filter.dispose();
    _shader?.dispose();
  }
}

/// Use the actual on-screen pixel size. A larger Flutter box alone does not
/// make libmpv run an upscale pass. Limit enlargement to 2x and 1080p.
@visibleForTesting
Size pictureSize(Size source, Size viewport) {
  if (source.isEmpty || viewport.isEmpty || !viewport.isFinite) return source;
  final factor = math.min(
    math.min(viewport.width / source.width, viewport.height / source.height),
    math.min(
      2.0,
      math.min(1920 / source.longestSide, 1080 / source.shortestSide),
    ),
  );
  if (factor <= 1) return source;
  return Size(
    (source.width * factor).roundToDouble(),
    (source.height * factor).roundToDouble(),
  );
}

// media_kit resets the native texture on a source size change but caches
// the last explicit size. Clear that cache even if the new target is equal.
@visibleForTesting
Future<void> resizePicture(
  Size? previousSource,
  Size source,
  Size output,
  Future<void> Function({int? width, int? height}) resize,
) async {
  if (previousSource != null && previousSource != source) await resize();
  await resize(width: output.width.round(), height: output.height.round());
}

class MpvPicture implements PictureOutput {
  MpvPicture(this._player, this._video);
  final kit.Player _player;
  final mk.VideoController _video;
  final _saved = <String, String>{};
  final _files = <bool, File>{};
  Directory? _folder;
  StreamSubscription<kit.PlayerLog>? _logs;
  StreamSubscription<kit.VideoParams>? _params;
  Timer? _resize, _performance;
  Size _viewport = Size.zero;
  Size? _source;
  bool _enabled = false, _closed = false, _light = false, _upscaling = false;
  int _revision = 0;
  Future<void> _pending = Future.value();
  VoidCallback? _failure;
  int? _lastDrops;
  int _slow = 0;

  Size? get outputSize => _video.rect.value?.size;

  @override
  Widget wrap(Widget video) => LayoutBuilder(
    builder: (context, bounds) {
      final size = bounds.biggest * MediaQuery.devicePixelRatioOf(context);
      if (size != _viewport) {
        _viewport = size;
        _scheduleResize();
      }
      return video;
    },
  );

  void _scheduleResize() {
    if (!_enabled || _closed) return;
    _resize?.cancel();
    _resize = Timer(const Duration(milliseconds: 160), _schedule);
  }

  @override
  void enable(bool value, VoidCallback onFailure) {
    if (_closed || value == _enabled) return;
    _enabled = value;
    _failure = onFailure;
    _resize?.cancel();
    _light = false;
    _schedule();
  }

  // Serialize native changes and discard intermediate clicks while loading assets.
  void _schedule() {
    final ticket = ++_revision;
    _pending = _pending.then((_) async {
      if (_closed || ticket != _revision) return;
      final native = _player.platform;
      if (native is! kit.NativePlayer) {
        if (_enabled) _failure?.call();
        return;
      }
      try {
        if (_enabled) {
          await _apply(native, ticket);
        } else {
          await _restore(native);
        }
      } catch (_) {
        if (!_closed && ticket == _revision) _fail();
      }
    });
  }

  void _fail() {
    if (_closed || !_enabled) return;
    _enabled = false;
    _schedule();
    _failure?.call();
  }

  Future<File> _shader(bool upscale) async {
    if (_files[upscale] case final cached?) return cached;
    _folder ??= await Directory.systemTemp.createTemp('cineisle-video-');
    final file = File(
      '${_folder!.path}/${upscale ? 'upscale' : 'detail'}.glsl',
    );
    final source = upscale
        ? await rootBundle.loadString('$_shaders/Anime4K_Upscale_CNN_x2_S.glsl')
        : '''
//!DESC CineIsle CAS
//!HOOK MAIN
//!BIND MAIN
${await rootBundle.loadString('$_shaders/cas.glsl')}
vec4 hook() {
    vec4 c = MAIN_tex(MAIN_pos);
    vec3 rgb = cineDetail(
        MAIN_texOff(vec2(0.0, -1.0)).rgb, MAIN_texOff(vec2(-1.0, 0.0)).rgb,
        c.rgb, MAIN_texOff(vec2(1.0, 0.0)).rgb, MAIN_texOff(vec2(0.0, 1.0)).rgb
    );
    return vec4(rgb, c.a);
}
''';
    await file.writeAsString(source);
    return _files[upscale] = file;
  }

  Future<void> _apply(kit.NativePlayer native, int ticket) async {
    final state = _player.state;
    final source = Size(
      (state.width ?? 0).toDouble(),
      (state.height ?? 0).toDouble(),
    );
    final output = pictureSize(source, _viewport);
    final upscale =
        !_light &&
        !source.isEmpty &&
        source.longestSide <= 1280 &&
        source.shortestSide <= 720 &&
        output.width > source.width * 1.2 &&
        output.height > source.height * 1.2;
    final shader = await _shader(upscale);
    if (_closed || ticket != _revision) return;
    // VideoOutput only consumes a pending resize during a render. Set the
    // bounds before updating the filters so the redraw also works on pause.
    if (!output.isEmpty) {
      await resizePicture(_source, source, output, _video.setSize);
      _source = source;
    }
    if (_closed || ticket != _revision) return;
    _logs ??= _player.stream.log.listen((entry) {
      if (entry.level == 'error' &&
          (entry.prefix.startsWith('vo/') ||
              entry.prefix.startsWith('libmpv_render')) &&
          entry.text.toLowerCase().contains('shader')) {
        _fail();
      }
    });
    _params ??= _player.stream.videoParams.listen((_) => _scheduleResize());
    final options = {
      'scale': 'spline36',
      'deband-threshold': '24',
      'deband-grain': '0',
      'deband': 'yes',
      'glsl-shaders': shader.path,
    };
    for (final option in options.entries) {
      if (_closed || ticket != _revision) return;
      _saved[option.key] ??= await native.getProperty(option.key);
      await native.setProperty(option.key, option.value);
    }
    if (!(await native.getProperty('glsl-shaders'))
        .contains(shader.uri.pathSegments.last)) {
      throw const FormatException('Shader unavailable');
    }
    if (_closed || ticket != _revision) return;
    _upscaling = upscale;
    _performance ??= Timer.periodic(
      const Duration(seconds: 2),
      (_) => _checkDrops(),
    );
  }

  Future<int?> droppedFrames() async {
    final native = _player.platform;
    if (_closed || native is! kit.NativePlayer) return null;
    try {
      // mpv reports VO drops here. Decoder drops use decoder-frame-drop-count.
      return int.tryParse(await native.getProperty('frame-drop-count'));
    } catch (_) {
      return null;
    }
  }

  Future<void> _checkDrops() async {
    final state = _player.state;
    if (!state.playing || state.buffering) {
      _lastDrops = null;
      _slow = 0;
      return;
    }
    final ticket = _revision;
    final current = await droppedFrames();
    if (_closed || !_enabled || ticket != _revision) return;
    final previous = _lastDrops;
    _lastDrops = current;
    if (current == null || previous == null || current - previous < 6) {
      _slow = 0;
      return;
    }
    if (++_slow < 2) return;
    _slow = 0;
    if (!_light && _upscaling) {
      _light = true;
      _schedule();
    } else {
      _fail();
    }
  }

  Future<void> _restore(kit.NativePlayer native) async {
    _stopWatching();
    await _video.setSize();
    _source = null;
    if (_saved.isEmpty) return;
    for (final original in _saved.entries.toList().reversed) {
      if (_closed) return;
      await native.setProperty(original.key, original.value);
    }
    _saved.clear();
  }

  void _stopWatching() {
    _resize?.cancel();
    _performance?.cancel();
    _performance = null;
    _lastDrops = null;
    _slow = 0;
    unawaited(_logs?.cancel());
    _logs = null;
    unawaited(_params?.cancel());
    _params = null;
  }

  @override
  Future<void> close() async {
    _closed = true;
    _stopWatching();
    _failure = null;
    await _pending;
    try {
      await _folder?.delete(recursive: true);
    } on FileSystemException {
      // A native reader can still hold a temporary shader during teardown.
    }
  }
}
