// Native playback comparison. The fixture contains identical frames and no
// audio, so captures do not depend on the runner's refresh rate.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/android_hls.dart';
import 'package:cineisle_player/src/media_gateway.dart' show MediaResponse;
import 'package:cineisle_player/src/picture.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

// Use the same gateway and Media3 route as online playback, without networking.
class _HlsFixture implements SourceProvider {
  _HlsFixture(this.folder, this.video);
  final String folder;
  final VideoDetail video;
  @override
  final manifest = SourceManifest(
    id: 'org.example.picture',
    name: 'QA',
    type: 'http',
    version: '1.0.0',
    baseUrl: Uri.parse('https://media.example.org/'),
  );
  @override
  Future<VideoDetail> detail(String videoId) async => video;
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async =>
      const SearchPage(items: []);
  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async =>
      MediaTarget(url: manifest.baseUrl.resolve('movie.m3u8'), type: 'hls');

  Future<MediaResponse> fetch(
    Uri url,
    List<String> hosts,
    String? range,
  ) async {
    final name = url.pathSegments.last;
    if (name != 'movie.m3u8' && !RegExp(r'^movie\d+\.ts$').hasMatch(name)) {
      throw const SourceException('INVALID_RESPONSE');
    }
    final data = await File('$folder/$name').readAsBytes();
    return MediaResponse(url, 200, Stream.value(data), length: data.length);
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) await windowManager.ensureInitialized();
  final folder = Platform.isAndroid
      ? (await getExternalStorageDirectory())!.path
      : Platform.environment['CINE_PICTURE_DIR'];
  if (folder == null || !Directory(folder).isAbsolute) {
    throw ArgumentError('Missing isolated QA directory');
  }
  final input = File('$folder/sample.mp4');
  final report = <String, Object?>{'ok': false};
  final key = GlobalKey();
  final clock = Stopwatch();
  const episode = Episode(id: 'sample', title: 'Sample');
  const detail = VideoDetail(
    id: 'qa',
    title: 'Picture',
    lines: [
      PlayLine(id: 'local', name: 'Local', episodes: [episode]),
    ],
  );
  final hls = File('$folder/movie.m3u8').existsSync()
      ? _HlsFixture(folder, detail)
      : null;
  initializeCinePlayer();
  final session = PlaybackSession(
    PlayerRequest(
      detail: detail,
      lineId: 'local',
      episodeId: 'sample',
      source: hls,
      localFile: hls == null ? (_) async => input.uri : null,
      onSignal: (event, value, _) {
        if (event == PlayerSignal.firstFrame) {
          report['firstFrameMs'] = clock.elapsedMilliseconds;
        }
      },
    ),
    mediaFetch: hls?.fetch,
  );

  Future<void> waitFor(bool Function() ready) async {
    final watch = Stopwatch()..start();
    while (!ready()) {
      if (watch.elapsedMilliseconds > 12000)
        throw TimeoutException('QA timeout');
      await Future<void>.delayed(const Duration(milliseconds: 32));
    }
  }

  try {
    runApp(
      MaterialApp(
        home: ColoredBox(
          color: Colors.black,
          child: Center(
            child: Builder(
              builder: (context) {
                final ratio = MediaQuery.devicePixelRatioOf(context);
                return RepaintBoundary(
                  key: key,
                  child: SizedBox(
                    width: 1024 / ratio,
                    height: 576 / ratio,
                    child: ListenableBuilder(
                      listenable: session,
                      builder: (_, _) {
                        final b = session.visible ?? session.preparing;
                        return b == null
                            ? const SizedBox.expand()
                            : KeyedSubtree(
                                key: ObjectKey(b),
                                child: b.buildSurface(),
                              );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
    clock.start();
    report['stage'] = 'open';
    await session.start();
    await waitFor(
      () =>
          session.visible?.hasVisualFrame == true &&
          session.position.inMilliseconds >= 500,
    );
    final backend = session.visible!;
    final output = backend.picture;
    report['engine'] = backend is AndroidHlsBackend ? 'Media3' : 'mpv';
    report['shaderSupport'] = ui.ImageFilter.isShaderFilterSupported;
    if (output == null) throw StateError('Missing video output');
    final mpv = output is MpvPicture ? output : null;
    const stages = ['original', 'enhanced', 'restored'];
    for (final stage in stages) {
      report['stage'] = stage;
      final enabled = stage == 'enhanced';
      session.setEnhanced(enabled);
      final before = await mpv?.droppedFrames();
      final start = session.position.inMilliseconds;
      final watch = Stopwatch()..start();
      await waitFor(() => session.position.inMilliseconds >= start + 2000);
      final after = await mpv?.droppedFrames();
      report[stage] = {
        'elapsedMs': watch.elapsedMilliseconds,
        'progressMs': session.position.inMilliseconds - start,
        'dropped': before == null || after == null ? null : after - before,
        'width': mpv?.outputSize?.width,
        'height': mpv?.outputSize?.height,
        'enabled': session.enhanced,
      };
      if (!identical(session.visible, backend) || session.enhanced != enabled) {
        throw StateError('Unexpected change of player or enhancement');
      }
      if (enabled) {
        final at = session.position.inMilliseconds;
        final stable = Stopwatch()..start();
        await waitFor(() => session.position.inMilliseconds >= at + 4000);
        final drops = await mpv?.droppedFrames();
        report['steady'] = {
          'elapsedMs': stable.elapsedMilliseconds,
          'progressMs': session.position.inMilliseconds - at,
          'dropped': after == null || drops == null ? null : drops - after,
        };
        if (!session.enhanced) throw StateError('Enhancement suspended');
      }
    }
    await session.toggle();
    await waitFor(() => !backend.playing);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final frame = session.position;
    report['pausedMs'] = frame.inMilliseconds;
    for (final stage in stages) {
      report['stage'] = 'capture-$stage';
      session.setEnhanced(stage == 'enhanced');
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (session.position != frame ||
          session.enhanced != (stage == 'enhanced')) {
        throw StateError('Playback changed during capture');
      }
      report['${stage}CaptureWidth'] = mpv?.outputSize?.width;
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(
        pixelRatio: 1024 / boundary.size.width,
      );
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$folder/$stage.png')
            .writeAsBytes(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    }
    report['ok'] = true;
  } catch (e) {
    report['failure'] = e.runtimeType.toString();
  } finally {
    await File('$folder/run.json')
        .writeAsString(jsonEncode(report), flush: true);
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    session.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (Platform.isWindows) {
      await windowManager.close();
    } else {
      await SystemNavigator.pop();
    }
  }
}
