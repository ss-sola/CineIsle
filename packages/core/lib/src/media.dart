part of 'protocol.dart';

final class SubtitleTrack {
  const SubtitleTrack({
    required this.language,
    required this.name,
    required this.url,
  });

  final String language, name;
  final Uri url;

  factory SubtitleTrack.fromJson(JsonMap json, {SourceManifest? manifest}) =>
      SubtitleTrack(
        language: _string(json['language'], 'language', max: 48),
        name: _string(json['name'], 'name', max: 120),
        url: _uri(
          json['url'],
          'subtitles.url',
          null,
        ),
      );

  JsonMap toJson() => {
        'language': language,
        'name': name,
        'url': url.toString(),
      };
}

/// Session-only media. Neither this object nor its serialized data belongs in
/// history, analytics, diagnostics, persistent download state or command lines.
final class MediaTarget {
  const MediaTarget({
    required this.url,
    required this.type,
    this.expiresAt,
    this.subtitles = const [],
    bool? downloadAllowed,
  })  : downloadAllowed = downloadAllowed == true,
        downloadForbidden = downloadAllowed == false;

  String get kind => 'media';
  final Uri url;
  final String type;
  final DateTime? expiresAt;
  final List<SubtitleTrack> subtitles;

  /// Preserve an explicit denial separately from an omitted v1 flag.
  /// Legacy API grants still use [downloadAllowed] and [canDownload].
  final bool downloadAllowed, downloadForbidden;

  factory MediaTarget.fromJson(JsonMap json, {SourceManifest? manifest}) {
    _onlyKeys(
        json,
        const [
          'kind',
          'url',
          'type',
          'expiresAt',
          'subtitles',
          'downloadAllowed',
        ],
        'media');
    if (json['kind'] != 'media') _bad('kind');
    final uri = _uri(json['url'], 'url', null);
    final type = _string(json['type'], 'type', max: 12);
    _mediaType(uri, type);
    final expiry = json['expiresAt'];
    DateTime? date;
    if (expiry != null) {
      final text = _string(expiry, 'expiresAt', max: 40);
      if (!RegExp(r'^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?Z$')
          .hasMatch(text)) _bad('expiresAt');
      date = DateTime.tryParse(text);
      if (date == null ||
          date.toUtc().toIso8601String().substring(0, 19) !=
              text.substring(0, 19)) _bad('expiresAt');
    }
    final target = MediaTarget(
      url: uri,
      type: type,
      expiresAt: date,
      downloadAllowed: json.containsKey('downloadAllowed')
          ? _boolean(json['downloadAllowed'], 'downloadAllowed')
          : null,
      subtitles: json.containsKey('subtitles')
          ? _list<SubtitleTrack>(
              json['subtitles'],
              'subtitles',
              (v) => SubtitleTrack.fromJson(
                _object(v, 'subtitles'),
                manifest: manifest,
              ),
              max: 16,
            )
          : const [],
    );
    if (manifest != null) target.validateFor(manifest);
    return target;
  }

  static void _mediaType(Uri uri, String type) {
    if (!const ['mp4', 'hls', 'dash'].contains(type))
      throw const SourceException('UNSUPPORTED_MEDIA');
    final path = uri.path.toLowerCase();
    if (path.isEmpty ||
        path.endsWith('/') ||
        RegExp(r'\.(?:html?|xhtml|aspx?)$').hasMatch(path)) _denied('url');
    if ((type == 'dash') != path.endsWith('.mpd')) _bad('type');
    if (type == 'hls' && path.endsWith('.mp4') ||
        type == 'mp4' && path.endsWith('.m3u8')) _bad('type');
  }

  void validateFor(SourceManifest manifest) {
    _mediaType(url, type);
    if (!manifest.allowsMedia(url)) _denied('url');
    if (manifest.type == 'web' &&
        manifest.allowsNavigation(url) &&
        [manifest.detail, manifest.play].any(
          (m) =>
              m['prefix'] is String &&
              url.path.startsWith(m['prefix'] as String),
        )) _denied('url');
    if (subtitles.length > 16 ||
        subtitles.any((s) => !manifest.allowsSubtitle(s.url)))
      _denied('subtitles');
    if (downloadAllowed && (!manifest.allowsDownload || type != 'mp4')) {
      _denied('downloadAllowed');
    }
  }

  bool isExpired({DateTime? now, Duration margin = Duration.zero}) =>
      expiresAt != null &&
      !expiresAt!.isAfter((now ?? DateTime.now()).add(margin));

  bool canDownload(SourceManifest manifest) {
    if (type != 'mp4' ||
        !downloadAllowed ||
        !manifest.allowsDownload ||
        !manifest.allowsMedia(url) ||
        isExpired()) return false;
    try {
      validateFor(manifest);
      return true;
    } on SourceException {
      return false;
    }
  }

  JsonMap toJson() => {
        'kind': kind,
        'url': url.toString(),
        'type': type,
        if (expiresAt != null)
          'expiresAt': expiresAt!.toUtc().toIso8601String(),
        if (downloadAllowed || downloadForbidden)
          'downloadAllowed': downloadAllowed,
        if (subtitles.isNotEmpty)
          'subtitles': subtitles.map((s) => s.toJson()).toList(),
      };

  @override
  String toString() => 'MediaTarget($type)';
}
