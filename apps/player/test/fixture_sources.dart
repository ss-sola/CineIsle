import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';

List<SourceProvider> fixtureSources() {
  final input = jsonDecode(
    File('../../docs/CineIsle-sources.json').readAsStringSync(),
  );
  return [
    for (final row in input['manifests'] as List)
      _SampleSource(
        SourceManifest.fromJson(row),
        VideoDetail.fromJson(
          (input['samples'] as List).firstWhere(
            (item) => item['pluginId'] == row['id'],
          ),
          manifest: SourceManifest.fromJson(row),
        ),
      ),
  ];
}

class _SampleSource implements SourceProvider {
  _SampleSource(this.manifest, this.item);
  @override
  final SourceManifest manifest;
  final VideoDetail item;
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async => SearchPage(
    page: page,
    items: item.title.contains(normalizeKeyword(keyword)) ? [item.summary] : [],
    hasMore: false,
  );
  @override
  Future<VideoDetail> detail(String videoId) async {
    if (item.id != videoId) throw const SourceException('NOT_FOUND');
    return item;
  }

  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async => throw const SourceException('NO_MEDIA');
}
