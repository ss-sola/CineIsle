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
  Timer? limit;
  Future<void> finish(bool success, String stage) async {
    if (ending) return;
    ending = true;
    limit?.cancel();
    await report.writeAsString(
      jsonEncode({
        'ok': success,
        'stage': stage,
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
      onEpisodeChanged: (_) => unawaited(finish(true, 'native-frame')),
      onProgress: (_) {},
    );
    runApp(MaterialApp(theme: cineIsleTheme(), home: buildPlayer(request)));
  } catch (e) {
    await finish(false, 'startup-${e.runtimeType}');
  }
}
