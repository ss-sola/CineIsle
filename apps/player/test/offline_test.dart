import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/controller.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

SourceManifest manifest() => SourceManifest.fromJson({
  'apiVersion': 1,
  'id': 'org.example.demo',
  'type': 'http',
  'version': '1.0.0',
  'name': 'Authorized test source',
  'baseUrl': 'https://api.example.org/v1/',
  'capabilities': ['search', 'detail', 'play', 'download'],
});
void main() {
  test(
    'one cancelled download cannot interrupt a neighboring resolver',
    () async {
      final m = manifest();
      final waitFirst = Completer<void>(), waitSecond = Completer<void>();
      bool otherCancelled = false;
      final registry = SourceRegistry(
        providers: [
          HttpSourceProvider(
            manifest: m,
            post: (u, p) async {
              final cancel = SourceRegistry.currentCancellation!;
              if (p['episodeId'] == 'first') {
                waitFirst.complete();
                await cancel;
              } else {
                cancel.then((_) {
                  otherCancelled = true;
                });
                await waitSecond.future;
              }
              return {
                'kind': 'media',
                'type': 'mp4',
                'url': 'https://media.example.org/clear.mp4',
                'downloadAllowed': false,
              };
            },
          ),
        ],
      );
      final a = registry.resolveDownload(
        m.id,
        videoId: 'v',
        lineId: 'l',
        episodeId: 'first',
        downloadId: 'a',
      );
      final b = registry.resolveDownload(
        m.id,
        videoId: 'v',
        lineId: 'l',
        episodeId: 'second',
        downloadId: 'b',
      );
      final rejected = expectLater(
        a,
        throwsA(
          isA<SourceException>().having((e) => e.code, 'code', 'CANCELLED'),
        ),
      );
      await waitFirst.future;
      registry.cancelDownloadResolution('a');
      await rejected;
      waitSecond.complete();
      final result = await b;
      expect(otherCancelled, false);
      expect(result.downloadForbidden, true);
      registry.dispose();
    },
  );
  test('download resolution yields to playback without cancelling the playback request', () async {
    final m = manifest();
    final playing = Completer<void>(), ready = Completer<void>();
    bool playbackCancelled = false, downloadCancelled = false;
    final registry = SourceRegistry(
      providers: [
        HttpSourceProvider(
          manifest: m,
          post: (u, p) async {
            if (p['episodeId'] == 'primary') {
              SourceRegistry.currentCancellation!.then((_) {
                playbackCancelled = true;
              });
              await playing.future;
            } else {
              final token = SourceRegistry.currentCancellation!;
              ready.complete();
              await token;
              downloadCancelled = true;
            }
            return {
              'kind': 'media',
              'type': 'mp4',
              'url': 'https://media.example.org/fixture.mp4',
              'downloadAllowed': true,
            };
          },
        ),
      ],
    );
    final first = registry.play(
      m.id,
      videoId: 'v',
      lineId: 'l',
      episodeId: 'primary',
    );
    final second = registry.resolveDownload(
      m.id,
      videoId: 'v',
      lineId: 'l',
      episodeId: 'download',
    );
    final rejected = expectLater(
      second,
      throwsA(
        isA<SourceException>().having((e) => e.code, 'code', 'CANCELLED'),
      ),
    );
    await ready.future;
    registry.cancelDownloadResolution();
    await rejected;
    playing.complete();
    await first;
    expect(playbackCancelled, isFalse);
    expect(downloadCancelled, isTrue);
    registry.dispose();
  });
  test('offline recovery keeps catalog order and works without the original source', () async {
    final root = Directory.systemTemp.createTempSync('cine-offline-');
    final db = CineStore.memory();
    await db.ready();
    final offline = await Directory('${root.path}/offline').create();
    const ids = ['367', '377', '363'];
    final bytes = [0, 0, 0, 20, ...ascii.encode('ftypisom'), 0, 0, 0, 0];
    for (final n in [3, 1, 2]) {
      final j = DownloadItem(
        sourceId: 'removed',
        videoId: '42',
        lineId: 'main',
        title: 'Example',
        sourceName: 'Deleted',
        episodeId: ids[n - 1],
        episodeLabel: 'Episode $n',
        episodeNumber: n,
        episodeOrder: n - 1,
      );
      await File('${offline.path}/${j.id}.mp4').writeAsBytes(bytes);
      await db.saveDownload(j.id, {
        ...j.toJson(),
        'status': 'completed',
        'bytes': bytes.length,
        'total': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      });
    }
    final registry = SourceRegistry();
    final app = AppController(
      db: db,
      directory: root,
      registry: registry,
      webProfiles: {},
    );
    await app.initialize(monitorNetwork: false);
    final d = await app.localDetail(
      const UiVideo(
        sourceId: 'removed',
        videoId: '42',
        lineId: 'main',
        title: 'Example',
        episodeId: '363',
      ),
    );
    expect(d!.lines.single.episodes.map((e) => e.id).toList(), ids);
    expect(d.complete, isFalse);
    app.dispose();
    await root.delete(recursive: true);
  });
}
