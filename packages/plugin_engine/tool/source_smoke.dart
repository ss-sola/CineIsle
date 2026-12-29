// Standalone regression, no browsers or remote addresses are opened.
import 'dart:async';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

void verify(bool ok, String cause) {
  if (!ok) throw StateError(cause);
}

Future<void> main() async {
  final fixture = File.fromUri(
    Platform.script.resolve('../../../docs/CineIsle-sources.json'),
  );
  final adapters = <String, WebRules>{};
  for (final name in ['cycani', 'yhdmtv', 'mutedm']) {
    final plugin = InstalledPlugin.parse(await File.fromUri(
            Platform.script.resolve('../../../plugins/$name/plugin.json'))
        .readAsString());
    adapters[plugin.manifest.id] = plugin.rules!;
  }
  final b = decodeSourceJson(await fixture.readAsString());
  final list = (b['manifests'] as List)
      .cast<JsonMap>()
      .map(SourceManifest.fromJson)
      .toList();
  final details = (b['samples'] as List).cast<JsonMap>();
  int addresses = 0;
  final slow = Completer<JsonMap>();
  final registry = SourceRegistry(timeout: const Duration(seconds: 1));
  try {
    for (final old in list) {
      final m = old.id == 'cc.yhdmtv.web'
          ? InstalledPlugin.parse(await File.fromUri(Platform.script
                      .resolve('../../../plugins/yhdmtv/plugin.json'))
                  .readAsString())
              .manifest
          : old;
      final item = VideoDetail.fromJson(
        details.firstWhere((s) => s['pluginId'] == m.id),
        manifest: m,
      );
      final provider = WebSourceProvider(
        manifest: m,
        rules: adapters[m.id]!,
        readPage: (request) async {
          if (request.operation == 'detail')
            throw StateError('Index was not reused');
          if (request.operation == 'search') {
            if (request.url.queryParameters.values.single == 'cancel')
              return slow.future;
            final page = SearchPage(items: [item.summary]);
            return {'ok': true, 'data': page.toJson()};
          }
          final episode = item.lines
              .expand((l) => l.episodes)
              .firstWhere((e) => e.pageUrl == request.url);
          verify(
            episode.pageUrl == request.url &&
                request.script.startsWith('JSON.stringify('),
            'page mismatch',
          );
          addresses++;
          return {
            'ok': false,
            'error': {'code': 'NO_MEDIA'},
          };
        },
      );
      provider.prime(item);
      registry.register(provider);
      for (final l in item.lines) {
        for (final e in l.episodes) {
          try {
            await registry.play(
              m.id,
              videoId: item.id,
              lineId: l.id,
              episodeId: e.id,
            );
            throw StateError('Page-only route unexpectedly played');
          } on SourceException catch (ex) {
            verify(ex.code == 'NO_MEDIA', 'wrong result code: ${ex.code}');
          }
        }
      }
    }
    verify(addresses == 112, 'incorrect episode count');
    final old = registry.search('cancel').toList();
    await Future<void>.delayed(Duration.zero);
    final current = registry.search('fresh').toList();
    verify((await old).isEmpty, 'late results reached the UI');
    final valid = await current;
    verify(
      valid.length == 3 && valid.every((r) => r.data?.items.length == 1),
      'source identity lost',
    );
    registry.setEnabled(list.first.id, false);
    verify(
      await registry.search('fresh').length == 2,
      'disabled source queried',
    );
    print(
      'PASS: 112 bound episode references, cache, cancellation, three distinct sources, disable',
    );
  } finally {
    registry.dispose();
  }
}
