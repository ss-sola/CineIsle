import 'dart:convert';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

/// Only the reviewed web adapters may supply a short-lived, public episode
/// index for works actually played. Never persist the play() response.
class RecentIndex {
  RecentIndex(this.store, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;
  final CineStore store;
  final DateTime Function() _clock;
  static const _key = 'recent-web-index-v1';
  static const maxAge = Duration(minutes: 10);
  List<Map<String, dynamic>> _entries = [];
  bool _valid(Map<String, dynamic> row) {
    final now = _clock().millisecondsSinceEpoch;
    return row['at'] is int &&
        row['at'] <= now &&
        now - row['at'] < maxAge.inMilliseconds;
  }

  Future<void> load() async {
    final raw = await store.preference<List>(_key);
    if (raw == null) return;
    _entries = raw
        .whereType<Map<String, dynamic>>()
        .where(_valid)
        .take(8)
        .toList();
    if (_entries.length != raw.length) await store.setSetting(_key, _entries);
  }

  Future<void> clear() async {
    await store.setSetting(_key, []);
    _entries.clear();
  }

  Future<void> forget(String source, [String? videoId]) async {
    _entries.removeWhere(
      (entry) =>
          entry['source'] == source &&
          (videoId == null || entry['id'] == videoId),
    );
    await store.setSetting(_key, _entries);
  }

  Future<void> remember(WebSourceProvider source, VideoDetail detail) async {
    final m = source.manifest;
    if (!detail.complete ||
        detail.detailUrl == null ||
        detail.detailUrl!.hasQuery ||
        !isSafeCatalogId(detail.title) ||
        detail.lines.isEmpty)
      return;
    // Revalidate every stable public path, including a source's opaque IDs.
    source.prime(detail);
    final lines = <Map<String, dynamic>>[];
    for (final line in detail.lines) {
      if (!isSafeCatalogId(line.name)) return;
      final episodes = <Map<String, dynamic>>[];
      for (final e in line.episodes) {
        if (!isSafeCatalogId(e.title)) return;
        final u = e.pageUrl!;
        if (u.hasQuery &&
            (source.rules.lineParam == null ||
                u.query != '${source.rules.lineParam}=${line.id}'))
          return;
        episodes.add({
          'id': e.id,
          'title': e.title,
          'number': e.number,
          'path': u.path,
          if (u.hasQuery) 'originLine': line.id,
        });
      }
      lines.add({'id': line.id, 'name': line.name, 'episodes': episodes});
    }
    final entry = {
      'source': m.id,
      'version': m.version,
      'at': _clock().millisecondsSinceEpoch,
      'id': detail.id,
      'title': detail.title,
      'path': detail.detailUrl!.path,
      'lines': lines,
    };
    if (utf8.encode(jsonEncode(entry)).length > 128 * 1024) return;
    _entries.removeWhere(
      (v) => !_valid(v) || v['source'] == m.id && v['id'] == detail.id,
    );
    _entries = [entry, ..._entries.take(7)];
    await store.setSetting(_key, _entries);
  }

  VideoDetail? restore(
    WebSourceProvider source,
    String videoId,
    String lineId,
    String episodeId,
  ) {
    final m = source.manifest;
    final row = _entries
        .where(
          (r) =>
              _valid(r) &&
              r['source'] == m.id &&
              r['version'] == m.version &&
              r['id'] == videoId,
        )
        .firstOrNull;
    if (row == null) return null;
    try {
      final lines = [
        for (final l in row['lines'] as List)
          {
            'id': l['id'],
            'name': l['name'],
            'episodes': [
              for (final e in l['episodes'] as List)
                {
                  'id': e['id'],
                  'title': e['title'],
                  'number': e['number'],
                  'pageUrl': m.baseUrl
                      .resolve(e['path'] as String)
                      .replace(
                        queryParameters: e['originLine'] == null
                            ? null
                            : {
                                source.rules.lineParam!:
                                    e['originLine'] as String,
                              },
                      )
                      .toString(),
                },
            ],
          },
      ];
      final result = VideoDetail.fromJson(
        {
          'id': videoId,
          'pluginId': m.id,
          'title': row['title'],
          'complete': true,
          'detailUrl': m.baseUrl.resolve(row['path'] as String).toString(),
          'lines': lines,
        },
        manifest: m,
        expectedId: videoId,
      );
      result.episode(lineId, episodeId);
      source.prime(result);
      return result;
    } catch (_) {
      // Stale or corrupt cache is a miss. The caller can still request detail.
      return null;
    }
  }
}
