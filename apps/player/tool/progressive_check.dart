// Isolated acceptance check for the native Windows and Android players.
// Uses silent test video, a memory-only library and a local transport.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/controller.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

class _Sample implements SegmentTransport {
  _Sample(this.input);
  final Directory input;
  final reads = <String>[];
  final release = Completer<void>();
  final last = Completer<void>();
  @override
  SegmentTransport? fork() => null;
  @override
  void cancel() {}
  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) => throw StateError('not HLS');
  @override
  Future<TransferResponse> fetch(
    TransferGrant grant,
    Uri uri, {
    int? start,
    int? end,
    String? validator,
    bool fragment = false,
  }) async {
    final name = uri.pathSegments.single;
    if (uri.host != 'media.example.org' ||
        !RegExp(r'^(index\.m3u8|part[0-9]{2}\.ts)$').hasMatch(name)) {
      throw StateError('unexpected request');
    }
    reads.add(name);
    if (fragment && int.parse(name.substring(4, 6)) >= 8) await release.future;
    if (name == 'part23.ts') await last.future;
    final f = File('${input.path}/$name');
    return TransferResponse(200, await f.length(), f.openRead());
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var fromQueue = Platform.environment['CINE_FROM_QUEUE'] == '1';
  String? path = Platform.environment['CINE_CHECK_DIR'];
  if (Platform.isAndroid) {
    final parent = await getExternalStorageDirectory();
    if (parent == null) throw StateError('no QA storage');
    final base = Directory('${parent.path}/progressive-qa');
    if (!await base.exists()) {
      for (final mode in ['player', 'queue']) {
        await Directory('${base.path}/$mode/input').create(recursive: true);
      }
      await File('${base.path}/ready').writeAsString('ready');
      await SystemNavigator.pop();
      return;
    }
    fromQueue = await File('${base.path}/player/stream-check.json').exists();
    path = '${base.path}/${fromQueue ? "queue" : "player"}';
  }
  if (path == null || !Directory(path).isAbsolute)
    throw StateError('isolated folder required');
  final root = Directory(path);
  final sample = _Sample(Directory('$path/input'));
  if (!await sample.input.exists() ||
      await Directory('$path/download').exists())
    throw StateError('fresh sample required');
  final report = File('$path/stream-check.json');
  final result = <String, Object>{'from': fromQueue ? 'queue' : 'player'};
  final address = Completer<void>();
  if (fromQueue) address.complete();
  int calls = 0;
  final clock = Stopwatch()..start();
  var stage = 'init';
  final nav = GlobalKey<NavigatorState>();
  bool done = false;
  Future<void> finish(bool ok) async {
    if (done) return;
    done = true;
    await report.writeAsString(
      jsonEncode({
        ...result,
        'stage': stage,
        'ok': ok,
        'addresses': calls,
        'fragmentReads': sample.reads.where((n) => n.endsWith('.ts')).length,
        'elapsedMs': clock.elapsedMilliseconds,
      }),
      flush: true,
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await SystemNavigator.pop();
  }

  FlutterError.onError = (error) {
    result['flutter'] = error.exception.runtimeType.toString();
    unawaited(finish(false));
  };
  Future<void> waitFor(bool Function() condition) async {
    final start = clock.elapsedMilliseconds;
    while (!condition()) {
      if (done || clock.elapsedMilliseconds - start > 12000)
        throw TimeoutException(stage);
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  T? find<T extends Widget>([String? id]) {
    T? value;
    void visit(Element e) {
      final widget = e.widget;
      if (widget is T && (id == null || widget.key == Key(id))) value = widget;
      if (value == null) e.visitChildren(visit);
    }

    visit(nav.currentContext! as Element);
    return value;
  }

  Future<void> press(String id) async {
    stage = id;
    await waitFor(
      () =>
          find<IconButton>(id)?.onPressed != null ||
          find<FilledButton>(id)?.onPressed != null,
    );
    final action =
        find<IconButton>(id)?.onPressed ?? find<FilledButton>(id)?.onPressed;
    action!();
    await WidgetsBinding.instance.endOfFrame;
  }

  try {
    initializeCinePlayer();
    final db = CineStore.memory();
    await db.ready();
    const episode = Episode(id: 'e', title: '第1集', number: 1);
    const line = PlayLine(id: 'l', name: 'QA', episodes: [episode]);
    const detail = VideoDetail(
      id: 'film',
      title: 'Local sample',
      lines: [line],
    );
    const video = UiVideo(
      sourceId: 'org.example.local',
      videoId: 'film',
      title: 'Local sample',
      lineId: 'l',
      episodeId: 'e',
    );
    final source = HttpSourceProvider(
      manifest: SourceManifest(
        id: video.sourceId,
        type: 'http',
        name: 'Local sample',
        version: '1.0.0',
        baseUrl: Uri.parse('https://api.example.org/'),
      ),
      post: (uri, p) async {
        if (uri.path.endsWith('/search')) {
          await Future<void>.delayed(const Duration(milliseconds: 240));
          throw TimeoutException('private-canary');
        }
        if (!uri.path.endsWith('/play')) throw StateError('unnecessary lookup');
        calls++;
        await address.future;
        return {
          'kind': 'media',
          'type': 'hls',
          'url': 'https://media.example.org/index.m3u8',
        };
      },
    );
    final app = AppController(
      directory: root,
      db: db,
      registry: SourceRegistry(providers: [source]),
      webProfiles: {},
    );
    await app.initialize(
      monitorNetwork: false,
      downloadTransport: () => sample,
    );
    runApp(
      MaterialApp(
        theme: cineIsleTheme(),
        navigatorKey: nav,
        home: const Scaffold(body: Text('QA')),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
    final ctx = nav.currentState!.overlay!.context;
    stage = 'start';
    if (fromQueue) {
      await app.enqueue(video, detail, line, [episode]);
      await waitFor(() => app.queue.items.single.partsDone == 8);
      unawaited(
        app.downloadAction(ctx, app.downloads.single, UiDownloadAction.stream),
      );
    } else {
      unawaited(app.play(ctx, video, detail: detail));
    }
    await waitFor(() => find<CinePlayerPage>()?.window != null);
    final window = find<CinePlayerPage>()!.window!;
    final session = window.session;
    if (!fromQueue) {
      await waitFor(() => calls == 1 && session.loading);
      await press('download');
      await waitFor(() => find<FilledButton>('enqueue')?.onPressed != null);
      result['pickerBeforeFirstFrame'] = !session.ready;
      await press('enqueue');
      await waitFor(() => app.queue.items.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await press('player-float');
      await waitFor(() => window.floating);
      result['minimizedBeforeFirstFrame'] = !session.ready;
      address.complete();
    }
    stage = 'first-frame';
    await waitFor(
      () => session.visible?.hasVisualFrame == true || session.error != null,
    );
    if (session.error != null) throw StateError('could not play');
    final backend = session.visible!;
    final job = app.queue.items.single;
    result['firstFrameMs'] = session.frameMs ?? -1;
    result['partsAtFirstFrame'] = job.partsDone;
    result['partsTotal'] = job.partCount;
    if (job.state != DownloadState.downloading ||
        job.partsDone >= job.partCount ||
        session.currentDownload == null) {
      throw StateError('not simultaneous');
    }
    if (window.floating) await press('floating-restore');
    stage = 'seek-during-download';
    await waitFor(() => session.position.inMilliseconds >= 350);
    result['playedAtMs'] = session.position.inMilliseconds;
    final seeking = Stopwatch()..start();
    final moved = session.seek(const Duration(seconds: 17));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    sample.release.complete();
    await moved;
    await waitFor(
      () => !session.waitingForSeek && session.position.inMilliseconds >= 17300,
    );
    result['seekWhileDownloadingMs'] = seeking.elapsedMilliseconds;
    result['positionBeforeMergeMs'] = session.position.inMilliseconds;
    result['partsAfterSeek'] = job.partsDone;
    if (job.state != DownloadState.downloading ||
        job.partsDone >= job.partCount) {
      throw StateError('download finished before seek');
    }
    sample.last.complete();
    stage = 'assembly';
    await waitFor(
      () => job.state == DownloadState.completed && app.queue.runningCount == 0,
    );
    stage = 'seek-after-assembly';
    await session.seek(const Duration(seconds: 9));
    await waitFor(
      () =>
          !session.waitingForSeek &&
          session.position.inMilliseconds >= 9400 &&
          session.position.inMilliseconds < 14000,
    );
    result['afterSeekMs'] = session.position.inMilliseconds;
    if (!identical(backend, session.visible))
      throw StateError('decoder changed');
    await app.queue.verifySaved(job.id);
    final parts = (await File(
      '$path/input/index.m3u8',
    ).readAsLines()).where((n) => n.endsWith('.ts'));
    final original = await sha256
        .bind(
          Stream.fromIterable(parts)
              .asyncExpand((n) => File('$path/input/$n').openRead()),
        )
        .first;
    result['identical'] = job.digest == original.toString();
    if (result['identical'] != true ||
        calls != 1 ||
        sample.reads.length != job.partCount + 1 ||
        sample.reads.toSet().length != sample.reads.length)
      throw StateError('duplicate or incomplete media');
    await press('back');
    await waitFor(() => window.closed);
    stage = 'diagnostics';
    await app.search('private-canary').single;
    await app.flush();
    final rows = app.activityLog.entries;
    final kinds = rows.map((e) => e.kind).toSet();
    for (final kind in [
      RuntimeStage.firstFrame,
      RuntimeStage.searchFailed,
      RuntimeStage.seek,
      RuntimeStage.downloaded,
      RuntimeStage.downloadPlan,
      RuntimeStage.downloadHit,
    ]) {
      if (!kinds.contains(kind)) throw StateError('Missing diagnostic stage');
    }
    final frame = rows.firstWhere(
      (entry) => entry.kind == RuntimeStage.firstFrame,
    );
    final seek = rows.firstWhere((entry) => entry.kind == RuntimeStage.seek);
    if (frame.traceId == null || seek.traceId != frame.traceId)
      throw StateError('Broken trace');
    final text = app.activityLog.export(rows);
    if (text.contains('private-canary') ||
        text.contains('://') ||
        text.contains(path))
      throw StateError('Unexpected input');
    await File('$path/runtime-check.txt').writeAsString(text, flush: true);
    result['runtimeEntries'] = rows.length;
    await app.close();
    stage = 'complete';
    await finish(true);
  } catch (e) {
    result['error'] = e.runtimeType.toString();
    await finish(false);
  }
}
