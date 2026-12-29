import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/recent_index.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only public paths are restored across launches, no detail roundtrip or signed URL', () async {
    final store = CineStore.memory();
    addTearDown(store.close);
    var now = DateTime.utc(2026);
    final b = jsonDecode(
      await File('../../docs/CineIsle-sources.json').readAsString(),
    );
    final manifests = b['manifests'] as List, samples = b['samples'] as List;
    final adapters = <String, WebRules>{};
    for (final name in ['cycani', 'yhdmtv', 'mutedm']) {
      final plugin = InstalledPlugin.parse(
        await File('../../plugins/$name/plugin.json').readAsString(),
      );
      adapters[plugin.manifest.id] = plugin.rules!;
    }
    final cache = RecentIndex(store, clock: () => now);
    for (final map in manifests) {
      final fixture = SourceManifest.fromJson(map);
      final m = fixture.id == 'cc.yhdmtv.web'
          ? InstalledPlugin.parse(
              File('../../plugins/yhdmtv/plugin.json').readAsStringSync(),
            ).manifest
          : fixture;
      final d = VideoDetail.fromJson(
        samples.firstWhere((entry) => entry['pluginId'] == m.id),
        manifest: m,
      );
      final line = d.lines.first, ep = d.lines.first.episodes.first;
      final initial = WebSourceProvider(
        manifest: m,
        rules: adapters[m.id]!,
        readPage: (r) => throw StateError('network'),
      );
      await cache.remember(initial, d);
      final restored = RecentIndex(store, clock: () => now);
      await restored.load();
      final methods = <String>[];
      final web = WebSourceProvider(
        manifest: m,
        rules: adapters[m.id]!,
        readPage: (r) async {
          methods.add(r.operation);
          return {
            'ok': false,
            'error': {'code': 'NO_MEDIA'},
          };
        },
      );
      expect(
        restored
            .restore(web, d.id, line.id, ep.id)!
            .episode(line.id, ep.id)
            .pageUrl,
        ep.pageUrl,
      );
      await expectLater(
        web.play(videoId: d.id, lineId: line.id, episodeId: ep.id),
        throwsA(isA<SourceException>()),
      );
      expect(methods, ['play']);
      final raw = jsonEncode(await store.setting('recent-web-index-v1'));
      expect(raw, isNot(contains('https://')));
      expect(raw, isNot(contains('?')));
      expect(restored.restore(web, d.id, line.id, 'absent'), isNull);
      now = now.add(const Duration(minutes: 11));
      expect(restored.restore(web, d.id, line.id, ep.id), isNull);
      await restored.forget(m.id);
      expect(await store.setting('recent-web-index-v1'), isEmpty);
    }
  });
}
