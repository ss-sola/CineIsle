import 'dart:io';

import 'package:crypto/crypto.dart';

import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cineisle/src/controller.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_ui/cineisle_ui.dart';

PlayerRequest? captured;

class ProbeNavigator extends Navigator {
  ProbeNavigator(Widget child)
    : super(
        onGenerateRoute: (s) =>
            MaterialPageRoute(settings: s, builder: (_) => child),
      );
  @override
  NavigatorState createState() => ProbeState();
}

class ProbeState extends NavigatorState {
  @override
  Future<T?> push<T extends Object?>(Route<T> route) async {
    final page = (route as MaterialPageRoute).builder(context);
    captured = (page as CinePlayerPage).request;
    return null;
  }
}

void main() {
  testWidgets('exercise actual controller against local records', (t) async {
    late BuildContext ctx;
    await t.pumpWidget(
      MaterialApp(
        home: ProbeNavigator(
          Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );
    await t.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('isle-controller-');
      final offline = Directory('${root.path}/offline');
      await offline.create();
      final db = CineStore.memory();
      await db.ready();
      final counter = <String>[];
      final m = SourceManifest.fromJson({
        'apiVersion': 1,
        'id': 'org.example.demo',
        'type': 'http',
        'version': '1.0.0',
        'name': 'QA',
        'baseUrl': 'https://api.example.org/v1/',
        'capabilities': ['search', 'detail', 'play', 'download'],
      });
      final registry = SourceRegistry(
        providers: [
          HttpSourceProvider(
            manifest: m,
            post: (uri, p) async {
              counter.add(uri.path);
              throw const SourceException('UNAVAILABLE');
            },
          ),
        ],
      );
      final test = AppController(
        db: db,
        directory: root,
        registry: registry,
        webProfiles: {},
      );
      final bytes = [0, 0, 0, 20, ...ascii.encode('ftypisom'), 0, 0, 0, 0];
      for (final r in [(3, '363'), (1, '367'), (2, '377')]) {
        final item = DownloadItem(
          sourceId: m.id,
          videoId: 'v',
          lineId: 'l',
          episodeId: r.$2,
          title: 'Demo',
          sourceName: 'demo',
          episodeLabel: '第 ${r.$1} 集',
          episodeNumber: r.$1,
          episodeOrder: r.$1 - 1,
          created: r.$1 == 3 ? 10 : r.$1 + 10,
        );
        final f = File('${offline.path}/${item.id}.mp4');
        await f.writeAsBytes(bytes);
        await db.saveDownload(item.id, {
          ...item.toJson(),
          'status': 'completed',
          'bytes': bytes.length,
          'total': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        });
      }
      final v = LibraryTitle(
        sourceId: m.id,
        videoId: 'v',
        title: 'Demo',
        sourceName: 'demo',
        episodeCount: 28,
      );
      await db.savePoint(
        WatchPoint(
          video: v,
          lineId: 'l',
          episodeId: '367',
          episodeLabel: '第 1 集',
          positionMs: 5000,
          durationMs: 12000,
          updatedAt: 1,
        ),
      );
      await test.initialize(monitorNetwork: false);
      final first = test.downloads.firstWhere(
        (d) => d.video.episodeId == '367',
      );
      await test.downloadAction(ctx, first, UiDownloadAction.play);
      final req = captured!;
      expect(req.detail.lines.single.episodes.map((e) => e.id), [
        '367',
        '377',
        '363',
      ]);
      expect(req.startAt.inSeconds, 5);
      expect(counter, isEmpty);
      req.onProgress!(
        const PlaybackProgress(
          videoId: 'v',
          lineId: 'l',
          episodeId: '367',
          position: Duration(seconds: 6),
          duration: Duration(seconds: 12),
          completed: false,
        ),
      );
      await test.flush();
      expect(test.history.single.episodeCount, 28);
      captured = null;
      await test.play(ctx, test.history.single);
      expect(captured!.startAt.inSeconds, 6);
      expect(counter, isEmpty);
      await test.setSourceEnabled(m.id, false);
      captured = null;
      await test.downloadAction(ctx, first, UiDownloadAction.play);
      expect(captured, isNotNull);
      expect(counter, isEmpty);
      test.dispose();
      await root.delete(recursive: true);
    });
  });
}
