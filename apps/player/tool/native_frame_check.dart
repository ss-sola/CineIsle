// Diagnostic entry point for a Windows native runner. Never launched by main.dart.
// CINE_CHECK_DIR must be an isolated test directory with a silent sample.mp4.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final base = Platform.environment['CINE_CHECK_DIR'];
  if (base == null || base.isEmpty) throw ArgumentError('Set CINE_CHECK_DIR');
  final file = File('$base/sample.mp4');
  if (!file.existsSync() || !file.isAbsolute)
    throw ArgumentError('Expected a local fixture');
  final report = File('$base/frame-check.json');
  final sw = Stopwatch()..start();
  var ending = false;
  final verifyPause = Platform.environment['CINE_CHECK_ROUTE'] == '1';
  final verifyFloat = Platform.environment['CINE_CHECK_FLOAT'] == '1';
  final timings = <String, int>{};
  Timer? limit;
  Future<void> finish(bool success, String stage) async {
    if (ending) return;
    ending = true;
    limit?.cancel();
    await report.writeAsString(
      jsonEncode({
        'ok': success,
        'stage': stage,
        ...timings,
        'elapsedMs': sw.elapsedMilliseconds,
      }),
      flush: true,
    );
    runApp(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 550));
    await SystemNavigator.pop();
  }

  FlutterError.onError = (info) =>
      unawaited(finish(false, 'flutter-${info.exception.runtimeType}'));
  limit = Timer(
    const Duration(seconds: 33),
    () => unawaited(finish(false, 'frame-timeout')),
  );
  try {
    initializeCinePlayer();
    const episode = Episode(id: 'e1', title: 'Local video');
    const detail = VideoDetail(
      id: 'test',
      title: 'CineIsle',
      lines: [
        PlayLine(id: 'l', name: 'Local', episodes: [episode]),
      ],
    );
    final request = PlayerRequest(
      detail: detail,
      lineId: 'l',
      episodeId: 'e1',
      localFile: (_) async => file.uri,
      onEpisodeChanged: verifyPause || verifyFloat
          ? null
          : (_) => unawaited(finish(true, 'native-frame')),
      onProgress: (_) {},
    );
    if (verifyFloat) {
      await _checkFloating(request, timings);
      await finish(true, 'floating-playback');
    } else if (verifyPause) {
      await _checkPause(request, timings, sw);
      await finish(true, 'native-frame-and-simulated-loss');
    } else {
      runApp(MaterialApp(theme: cineIsleTheme(), home: buildPlayer(request)));
    }
  } catch (e) {
    await finish(false, 'startup-${e.runtimeType}');
  }
}

// Test-only entry point. Check the native stream lifecycle and exercise the
// real decoder with a synthetic loss. Never change the machine's audio route.
Future<void> _checkPause(
  PlayerRequest request,
  Map<String, int> timings,
  Stopwatch clock,
) async {
  const channel = MethodChannel('cineisle/audio_route');
  final session = PlaybackSession(request);
  Future<void> waitUntil(bool Function() test, String stage) async {
    final deadline = clock.elapsedMilliseconds + 4000;
    while (!test()) {
      if (clock.elapsedMilliseconds >= deadline) throw TimeoutException(stage);
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }

  try {
    await channel.invokeMethod<void>('listen');
    runApp(
      MaterialApp(
        home: ListenableBuilder(
          listenable: session,
          builder: (_, _) {
            final backend = session.visible ?? session.preparing;
            return backend == null
                ? const SizedBox.shrink()
                : KeyedSubtree(
                    key: ObjectKey(backend),
                    child: backend.buildSurface(),
                  );
          },
        ),
      ),
    );
    await session.start();
    final backend = session.visible;
    if (backend == null || !backend.hasVisualFrame)
      throw StateError('No frame');
    timings['firstFrameMs'] = clock.elapsedMilliseconds;
    await waitUntil(
      () => backend.playing && session.position.inMilliseconds >= 500,
      'running',
    );
    final start = clock.elapsedMilliseconds;
    await session.headphonesDisconnected();
    await waitUntil(() => !backend.playing, 'pause');
    timings['pauseMs'] = clock.elapsedMilliseconds - start;
    await Future<void>.delayed(const Duration(milliseconds: 180));
    final pausedAt = session.position;
    await session.headphonesDisconnected();
    await Future<void>.delayed(const Duration(milliseconds: 850));
    final drift = (session.position - pausedAt).inMilliseconds.abs();
    timings['driftMs'] = drift;
    if (backend.playing || drift > 100) throw StateError('Player resumed');
    await session.toggle();
    await waitUntil(
      () =>
          backend.playing && (session.position - pausedAt).inMilliseconds > 250,
      'resume',
    );
  } finally {
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    session.dispose();
    await channel.invokeMethod<void>('cancel');
  }
}

Future<void> _checkFloating(
  PlayerRequest request,
  Map<String, int> timings,
) async {
  final nav = GlobalKey<NavigatorState>();
  final window = CinePlayerWindow(request, onClose: () {});
  final session = window.session;
  runApp(
    MaterialApp(
      navigatorKey: nav,
      home: const Scaffold(body: Text('Test page')),
    ),
  );
  await WidgetsBinding.instance.endOfFrame;
  final shown = window.open(nav.currentState!.overlay!.context);
  Future<void> waitFor(bool Function() ready) async {
    final deadline = Stopwatch()..start();
    while (!ready()) {
      if (deadline.elapsedMilliseconds > 8000)
        throw TimeoutException('No native frame');
      await Future<void>.delayed(const Duration(milliseconds: 40));
    }
  }

  Future<void> press(String key) async {
    VoidCallback? action;
    void visit(Element element) {
      final w = element.widget;
      if (w is IconButton && w.key == Key(key)) action = w.onPressed;
      if (action == null) element.visitChildren(visit);
    }

    visit(nav.currentContext! as Element);
    if (action == null) throw StateError('Button not shown');
    action!();
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 240));
  }

  try {
    await waitFor(
      () =>
          session.visible?.hasVisualFrame == true &&
          session.position.inMilliseconds >= 420,
    );
    final backend = session.visible!;
    timings['beforeMs'] = session.position.inMilliseconds;
    await press('player-float');
    await shown;
    await waitFor(
      () =>
          window.floating &&
          session.position.inMilliseconds >= timings['beforeMs']! + 430,
    );
    if (!identical(session.visible, backend))
      throw StateError('Playback session replaced');
    timings['floatingMs'] = session.position.inMilliseconds;
    await press('floating-toggle');
    await waitFor(() => !backend.playing);
    await press('floating-toggle');
    await waitFor(() => backend.playing);
    await press('floating-restore');
    await waitFor(
      () =>
          !window.floating &&
          backend.position.inMilliseconds >= timings['floatingMs']! + 700,
    );
    timings['restoredMs'] = backend.position.inMilliseconds;
    if (!identical(session.visible, backend) || !backend.hasVisualFrame)
      throw StateError('Lost video surface');
    await press('back');
    await waitFor(() => window.closed);
  } finally {
    window.close();
  }
}
