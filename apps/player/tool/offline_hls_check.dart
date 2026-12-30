// Diagnostic entry point only. Two independent launches verify an authorized,
// locally generated, silent HLS presentation and real device secure storage.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/offline_hls_vault.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

final class _Fixture implements SegmentTransport {
  _Fixture(this.base);
  final Directory base;
  @override
  SegmentTransport? fork() => _Fixture(base);
  @override
  void cancel() {}
  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) => throw StateError('Expected segmented video');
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
    if (uri.host != 'test.example.org' ||
        !RegExp(r'^(index\.m3u8|fixture2?\.key|part[0-9]+\.ts)$')
            .hasMatch(name)) {
      throw StateError('Not a local test asset');
    }
    final file = File('${base.path}/$name');
    return TransferResponse(
      200,
      await file.length(),
      file.openRead(),
      cacheControl: 'private, max-age=1800',
    );
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final folder = Platform.isAndroid
      ? (await getExternalStorageDirectory())?.path
      : Platform.environment['CINE_CHECK_DIR'];
  if (folder == null || folder.isEmpty || !Directory(folder).isAbsolute) {
    throw StateError('An isolated test folder is required');
  }
  final input = Directory('$folder/input');
  final checkpoint = File('$folder/item.json');
  final playback = await checkpoint.exists();
  final report = File('$folder/${playback ? 'play' : 'save'}.json');
  final details = <String, Object>{};
  var stage = 'storage';
  var done = false;
  Future<void> finish(bool ok) async {
    if (done) return;
    done = true;
    await report.writeAsString(
      jsonEncode({'ok': ok, 'stage': stage, ...details}),
      flush: true,
    );
    runApp(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await SystemNavigator.pop();
  }

  final timeout = Timer(
    const Duration(seconds: 48),
    () => unawaited(finish(false)),
  );
  try {
    runApp(const SizedBox.shrink());
    if (Platform.isAndroid && !playback && !await input.exists()) {
      // Let the test app own the input directory before ADB uploads files.
      await input.create(recursive: true);
      stage = 'ready-for-input';
      await finish(true);
      return;
    }
    const vault = DeviceHlsVault();
    final grant = TransferGrant.playback(
      url: Uri.parse('https://test.example.org/index.m3u8'),
      format: 'hls',
      manifest: SourceManifest(
        id: 'org.example.fixture',
        name: 'Fixture',
        version: '1.0.0',
        type: 'web',
        baseUrl: Uri.parse('https://test.example.org/'),
      ),
    );
    final queue = DownloadQueue(
      root: Directory('$folder/test-media'),
      hlsVault: vault,
      transportFactory: () => _Fixture(input),
      resolve: (_) async {
        if (playback) throw StateError('Unexpected network request');
        return grant;
      },
      save: (_, data) async {
        if (data['status'] == 'completed')
          await checkpoint.writeAsString(jsonEncode(data), flush: true);
      },
      delete: (_) async {},
      enabled: (_) => true,
    );
    await queue.initialize([
      if (playback)
        jsonDecode(await checkpoint.readAsString()) as Map<String, dynamic>,
    ]);
    if (!playback) {
      stage = 'download';
      final item = DownloadItem(
        sourceId: 'org.example.fixture',
        videoId: 'v${DateTime.now().microsecondsSinceEpoch}',
        lineId: 'l',
        episodeId: 'e',
        title: 'Silent fixture',
        sourceName: 'Fixture',
        episodeLabel: 'e',
      );
      await queue.enqueue(item);
      while (!done &&
          item.state != DownloadState.completed &&
          item.state != DownloadState.failed) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (item.failure != null) {
        stage = item.failure!;
        throw StateError('download');
      }
      final local = await queue.local(item.id, verify: true);
      if (local == null || !local.path.endsWith('.hlsenc'))
        throw StateError('cache');
      final list = await File('${input.path}/index.m3u8').readAsLines();
      final encrypted = await sha256
          .bind(
            Stream<String>.fromIterable(list.where((n) => n.endsWith('.ts')))
                .asyncExpand((n) => File('${input.path}/$n').openRead()),
          )
          .first;
      if (item.digest != encrypted.toString())
        throw StateError('Changed payload');
      details['ciphertextMatches'] = true;
      details['parts'] = item.partsDone;
      details['bytes'] = item.bytes;
      stage = 'saved';
    } else {
      stage = 'reopen';
      if (await input.exists())
        throw StateError('Original fixtures must be unavailable');
      final item = queue.items.single;
      final local = await queue.local(item.id, verify: true);
      if (local == null) {
        stage = item.failure ?? 'no-file';
        throw StateError('file');
      }
      initializeCinePlayer();
      const detail = VideoDetail(
        id: 'fixture',
        title: 'Offline',
        lines: [
          PlayLine(
            id: 'l',
            name: 'Offline',
            episodes: [Episode(id: 'e', title: 'Local')],
          ),
        ],
      );
      final session = PlaybackSession(
        PlayerRequest(
          detail: detail,
          lineId: 'l',
          episodeId: 'e',
          localFile: (_) async => local,
          hlsVault: vault,
        ),
      );
      stage = 'decode';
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
      final clock = Stopwatch()..start();
      await session.start();
      final backend = session.visible;
      if (backend == null || !backend.hasVisualFrame) {
        stage = session.error ?? 'no-frame';
        throw StateError('frame');
      }
      details['firstFrameMs'] = clock.elapsedMilliseconds;
      stage = 'progress';
      while (!done && backend.position.inMilliseconds < 650) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      stage = 'seek';
      await session.seek(const Duration(seconds: 6));
      while (!done && backend.position.inMilliseconds < 6650) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      details['presentedMs'] = backend.position.inMilliseconds;
      runApp(const SizedBox.shrink());
      await WidgetsBinding.instance.endOfFrame;
      session.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      stage = 'delete';
      await queue.remove(item.id);
      if (await vault.read(item.id) != null ||
          await File.fromUri(local).exists())
        throw StateError('cleanup');
      stage = 'played-and-removed';
    }
    await queue.close();
    await finish(true);
  } catch (e) {
    details['errorType'] = e.runtimeType.toString();
    await finish(false);
  } finally {
    timeout.cancel();
  }
}
