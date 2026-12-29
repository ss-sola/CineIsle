part of '../cineisle_plugin_engine.dart';

/// Offline schema regression helper for external catalog fixtures. This
/// adapter never sends the search text, loads code or follows a page link.
/// The catalog only holds public file paths without access parameters.
final class OpenCatalogProvider implements SourceProvider {
  OpenCatalogProvider._(this.manifest);

  @override
  final SourceManifest manifest;
  final _library = <String, VideoDetail>{};
  final _files = <(String, String, String), MediaTarget>{};
  final _replicas = <Uri, Uri>{};
  Uri? replicaFor(Uri resource) => _replicas[resource];
  int get count => _library.length;
  bool allowsSaving(String id) =>
      _files.entries.any((e) => e.key.$1 == id && e.value.downloadAllowed);

  factory OpenCatalogProvider.fromBundle(JsonMap bundle) {
    try {
      final m = SourceManifest.fromJson(bundle['manifest'] as JsonMap);
      if (m.type != 'http') throw const SourceException('POLICY_DENIED');
      final p = OpenCatalogProvider._(m);
      final entries = bundle['entries'] as List;
      if (entries.isEmpty || entries.length > 50) {
        throw const SourceException('INVALID_RESPONSE');
      }
      for (final raw in entries) {
        final data = raw as JsonMap;
        final entry =
            VideoDetail.fromJson({...data, 'pluginId': m.id}, manifest: m);
        if (p._library.containsKey(entry.id) ||
            entry.lines.isEmpty ||
            entry.lines.any((l) => l.episodes.isEmpty)) {
          throw const SourceException('INVALID_RESPONSE');
        }
        p._library[entry.id] = entry;
        // Use validated stable IDs to bind a file. Never index into the
        // normalized, possibly reordered episode list using the raw position.
        for (final line in data['lines'] as List) {
          for (final ep in line['episodes'] as List) {
            final key = (entry.id, line['id'] as String, ep['id'] as String);
            final file = ep['file'] as JsonMap;
            final host = file['host'] as String;
            final path = file['path'] as String;
            final type = file['type'] as String;
            if (!m.allowsMedia(Uri.https(host, path)) ||
                !path.startsWith('/') ||
                path.contains('//') ||
                path.split('/').any((s) => s == '.' || s == '..') ||
                RegExp(r'[?#%\\\x00-\x1f]').hasMatch(path) ||
                !((type == 'mp4' && path.endsWith('.mp4')) ||
                    (type == 'dash' && path.endsWith('.mpd')))) {
              throw const SourceException('POLICY_DENIED');
            }
            final target = MediaTarget.fromJson({
              'kind': 'media',
              'type': type,
              'url': Uri.https(host, path).toString(),
              'downloadAllowed': file['downloadAllowed'] ?? false,
            }, manifest: m);
            final alternate = file['replica'];
            if (alternate != null) {
              if (type != 'mp4' ||
                  alternate is! String ||
                  alternate == host ||
                  !m.allowsMedia(target.url.replace(host: alternate))) {
                throw const SourceException('POLICY_DENIED');
              }
              p._replicas[target.url] = target.url.replace(host: alternate);
            }
            p._files[key] = target;
          }
        }
        final grants = p._files.entries
            .where((e) => e.key.$1 == entry.id)
            .map((e) => e.value.downloadAllowed)
            .toSet();
        if (grants.length != 1) throw const SourceException('INVALID_RESPONSE');
      }
      return p;
    } on SourceException {
      rethrow;
    } catch (_) {
      throw const SourceException('INVALID_RESPONSE');
    }
  }

  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async {
    if (page != 1)
      throw const SourceException('INVALID_ARGUMENT', field: 'page');
    final query = normalizeKeyword(keyword).toLowerCase();
    final words = query.split(RegExp(r'\s+'));
    final hits = <VideoSummary>[];
    for (final item in _library.values) {
      final terms =
          [item.title, ...item.aliases, manifest.name].join(' ').toLowerCase();
      if (words.every(terms.contains)) hits.add(item.summary);
    }
    return SearchPage(items: List.unmodifiable(hits), hasMore: false);
  }

  @override
  Future<VideoDetail> detail(String videoId) async =>
      _library[videoId] ?? (throw const SourceException('NOT_FOUND'));

  @override
  Future<MediaTarget> play(
          {required String videoId,
          required String lineId,
          required String episodeId}) async =>
      _files[(videoId, lineId, episodeId)] ??
      (throw const SourceException('NOT_FOUND'));
}
