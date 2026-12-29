part of 'protocol.dart';

class VideoSummary {
  const VideoSummary({
    required this.id,
    required this.title,
    this.detailUrl,
    this.cover,
    this.year,
    this.region,
    this.kind,
    this.status,
    this.remark,
    this.rating,
    this.tags = const [],
  });

  final String id, title;
  final Uri? detailUrl, cover;
  final int? year;
  final String? region, kind, status, remark;
  final JsonMap? rating;
  final List<String> tags;

  factory VideoSummary.fromJson(JsonMap json, {SourceManifest? manifest}) {
    final kind = _optional(json, 'kind');
    final status = _optional(json, 'status');
    if (kind != null && !const ['series', 'movie', 'other'].contains(kind))
      _bad('kind');
    if (status != null &&
        !const ['ongoing', 'completed', 'unknown'].contains(status))
      _bad('status');
    final uri = _optionalUri(
      json,
      'detailUrl',
      manifest?.siteHosts,
    );
    if (uri != null &&
        manifest?.type == 'web' &&
        !uri.path.startsWith(manifest!.detail['prefix'] as String))
      _denied('detailUrl');
    JsonMap? rating;
    if (json['rating'] != null) {
      final r = _object(json['rating'], 'rating');
      final value = r['value'];
      if (value is! num || !value.isFinite) _bad('rating.value');
      rating = Map.unmodifiable({
        'label': _string(r['label'], 'rating.label', max: 64),
        'value': value,
      });
    }
    return VideoSummary(
      id: _catalogId(json['id'], 'id'),
      title: _string(json['title'], 'title', max: 200),
      detailUrl: uri,
      cover: _optionalUri(json, 'cover', null),
      year: json['year'] == null
          ? null
          : _integer(json['year'], 'year', min: 1000, max: 9999),
      region: _optional(json, 'region'),
      kind: kind,
      status: status,
      remark: _optional(json, 'remark'),
      rating: rating,
      tags: json['tags'] == null ? const [] : _strings(json['tags'], 'tags'),
    );
  }

  JsonMap toJson() => {
        'id': id,
        'title': title,
        if (detailUrl != null) 'detailUrl': detailUrl.toString(),
        if (cover != null) 'cover': cover.toString(),
        if (year != null) 'year': year,
        if (region != null) 'region': region,
        if (kind != null) 'kind': kind,
        if (status != null) 'status': status,
        if (remark != null) 'remark': remark,
        if (rating != null) 'rating': rating,
        if (tags.isNotEmpty) 'tags': tags,
      };
}

final class SearchPage {
  const SearchPage({required this.items, this.page = 1, this.hasMore});
  final List<VideoSummary> items;
  final int page;
  final bool? hasMore;

  factory SearchPage.fromJson(
    JsonMap json, {
    SourceManifest? manifest,
    int? expectedPage,
  }) {
    final page = _integer(json['page'], 'page', min: 1);
    if (expectedPage != null && expectedPage != page) _bad('page');
    if (!json.containsKey('hasMore')) _bad('hasMore');
    final more =
        json['hasMore'] == null ? null : _boolean(json['hasMore'], 'hasMore');
    final items = _list<VideoSummary>(
      json['items'],
      'items',
      (v) => VideoSummary.fromJson(_object(v, 'items'), manifest: manifest),
      max: 50,
    );
    _unique(items.map((i) => i.id), 'items.id');
    if (items.isEmpty && more == true) _bad('hasMore');
    return SearchPage(items: items, page: page, hasMore: more);
  }

  JsonMap toJson() => {
        'page': page,
        'hasMore': hasMore,
        'items': items.map((i) => i.toJson()).toList(),
      };
}

final class Episode {
  const Episode({
    required this.id,
    required this.title,
    this.number,
    this.pageUrl,
  });
  final String id, title;
  final int? number;
  final Uri? pageUrl;

  factory Episode.fromJson(JsonMap json, {SourceManifest? manifest}) {
    final url = _optionalUri(
      json,
      'pageUrl',
      manifest?.siteHosts,
    );
    if (url != null &&
        manifest?.type == 'web' &&
        !url.path.startsWith(manifest!.play['prefix'] as String))
      _denied('pageUrl');
    return Episode(
      id: _catalogId(json['id'], 'episode.id'),
      title: _string(json['title'], 'episode.title', max: 200),
      number: json['number'] == null
          ? null
          : _integer(json['number'], 'episode.number', min: 1),
      pageUrl: url,
    );
  }
  JsonMap toJson() => {
        'id': id,
        'title': title,
        if (number != null) 'number': number,
        if (pageUrl != null) 'pageUrl': pageUrl.toString(),
      };
}

final class PlayLine {
  const PlayLine({
    required this.id,
    required this.name,
    this.qualityLabel,
    required this.episodes,
  });
  final String id, name;
  final String? qualityLabel;
  final List<Episode> episodes;

  factory PlayLine.fromJson(JsonMap json, {SourceManifest? manifest}) {
    final eps = _list<Episode>(
      json['episodes'],
      'episodes',
      (raw) => Episode.fromJson(_object(raw, 'episodes'), manifest: manifest),
    );
    _unique(eps.map((e) => e.id), 'episodes.id');
    // Preserve specials and ambiguous numbering. Never sort on opaque IDs.
    final numbered = eps.every((e) => e.number != null) &&
        eps.map((e) => e.number).toSet().length == eps.length;
    final sorted = numbered
        ? (eps.toList()..sort((a, b) => a.number!.compareTo(b.number!)))
        : eps;
    return PlayLine(
      id: _catalogId(json['id'], 'line.id'),
      name: _string(json['name'], 'line.name'),
      qualityLabel: _optional(json, 'qualityLabel'),
      episodes: List.unmodifiable(sorted),
    );
  }

  JsonMap toJson() => {
        'id': id,
        'name': name,
        if (qualityLabel != null) 'qualityLabel': qualityLabel,
        'episodes': episodes.map((e) => e.toJson()).toList(),
      };
}

final class VideoDetail extends VideoSummary {
  const VideoDetail({
    required super.id,
    required super.title,
    super.detailUrl,
    super.cover,
    super.year,
    super.region,
    super.kind,
    super.status,
    super.remark,
    super.rating,
    super.tags,
    this.aliases = const [],
    this.description,
    this.directors = const [],
    this.cast = const [],
    this.complete = true,
    required this.lines,
    this.pluginId,
  });

  final List<String> aliases, directors, cast;
  final String? description, pluginId;
  final bool complete;
  final List<PlayLine> lines;

  factory VideoDetail.fromJson(
    JsonMap json, {
    SourceManifest? manifest,
    String? expectedId,
  }) {
    final summary = VideoSummary.fromJson(json, manifest: manifest);
    if (expectedId != null && summary.id != expectedId) _bad('id');
    final pluginId = _optional(json, 'pluginId', max: 128);
    if (pluginId != null && !isSafeCatalogId(pluginId)) _bad('pluginId');
    if (manifest != null && pluginId != null && manifest.id != pluginId)
      _denied('pluginId');
    int count = 0;
    final lines = _list<PlayLine>(json['lines'], 'lines', (v) {
      final l = PlayLine.fromJson(_object(v, 'lines'), manifest: manifest);
      count += l.episodes.length;
      if (count > 5000) _bad('episodes');
      return l;
    }, max: 32);
    _unique(lines.map((l) => l.id), 'lines.id');
    List<String> names(String key) =>
        json[key] == null ? const [] : _strings(json[key], key);
    return VideoDetail(
      id: summary.id,
      title: summary.title,
      detailUrl: summary.detailUrl,
      cover: summary.cover,
      year: summary.year,
      region: summary.region,
      kind: summary.kind,
      status: summary.status,
      remark: summary.remark,
      rating: summary.rating,
      tags: summary.tags,
      aliases: names('aliases'),
      description: _optional(json, 'description', max: 32768, multiline: true),
      directors: names('directors'),
      cast: names('cast'),
      complete: _boolean(json['complete'], 'complete'),
      lines: lines,
      pluginId: pluginId,
    );
  }

  VideoSummary get summary => VideoSummary(
        id: id,
        title: title,
        detailUrl: detailUrl,
        cover: cover,
        year: year,
        region: region,
        kind: kind,
        status: status,
        remark: remark,
        rating: rating,
        tags: tags,
      );

  Episode episode(String lineId, String episodeId) {
    for (final line in lines) {
      if (line.id != lineId) continue;
      for (final e in line.episodes) {
        if (e.id == episodeId) return e;
      }
    }
    throw const SourceException('NOT_FOUND');
  }

  @override
  JsonMap toJson() => {
        ...super.toJson(),
        if (pluginId != null) 'pluginId': pluginId,
        if (aliases.isNotEmpty) 'aliases': aliases,
        if (description != null) 'description': description,
        if (directors.isNotEmpty) 'directors': directors,
        if (cast.isNotEmpty) 'cast': cast,
        'complete': complete,
        'lines': lines.map((line) => line.toJson()).toList(),
      };
}
