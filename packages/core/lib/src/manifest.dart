part of 'protocol.dart';

// Old v1 files can be read in place. These entries are never exported or
// used as new network grants. Do not turn an old search-only file into a
// playback source just because it was opened in a newer host.
void _checkLegacyManifest(Object? value, Uri base, bool web) {
  final raw = _object(value, 'permissions');
  _onlyKeys(raw, const ['api', 'navigate', 'images', 'media', 'subtitles'],
      'permissions');
  final originKey = web ? 'navigate' : 'api';
  final domains = <String, List<String>>{};
  for (final entry in raw.entries) {
    final names = _strings(entry.value, entry.key, max: 64);
    if (!names.every(_host)) _denied(entry.key);
    _unique(names, entry.key);
    domains[entry.key] = names;
  }
  if (domains['media']?.isNotEmpty != true || !domains.containsKey('images'))
    _bad('capabilities.play');
  final origin = domains[originKey];
  if (origin == null ||
      !origin.contains(base.host) ||
      web && origin.length != 1 ||
      web && (domains['api']?.isNotEmpty ?? false)) _denied('baseUrl');
}

final class SourceManifest {
  const SourceManifest({
    this.apiVersion = 1,
    required this.id,
    required this.name,
    required this.version,
    required this.type,
    required this.baseUrl,
    this.capabilities = const ['search', 'detail', 'play'],
    this.search = const {},
    this.detail = const {},
    this.play = const {},
  });
  final int apiVersion;
  final String id, name, version, type;
  final Uri baseUrl;
  final List<String> capabilities;
  final JsonMap search, detail, play;

  bool get allowsDownload =>
      type == 'http' && capabilities.contains('download');

  /// API requests and site navigation always use the original HTTPS site.
  List<String> get siteHosts => [baseUrl.host];
  bool allowsApi(Uri uri) => _https(uri, siteHosts);
  bool allowsNavigation(Uri uri) => _https(uri, siteHosts);
  bool allowsImage(Uri uri) => _https(uri, null);
  bool allowsSubtitle(Uri uri) => _https(uri, null);

  bool get supportsPlayback =>
      capabilities.contains('search') &&
      capabilities.contains('detail') &&
      capabilities.contains('play');
  bool allowsMedia(Uri uri, {bool allowSegmentPort = false}) =>
      supportsPlayback &&
      uri != baseUrl &&
      _https(uri, null, allowSegmentPort: allowSegmentPort);

  factory SourceManifest.parse(String text) =>
      SourceManifest.fromJson(decodeSourceJson(text, maxBytes: 256 * 1024));

  factory SourceManifest.fromJson(JsonMap json) {
    final type = _string(json['type'], 'type');
    if (type != 'web' && type != 'http') _bad('type');
    final web = type == 'web';
    _onlyKeys(
        json,
        [
          'apiVersion',
          'id',
          'name',
          'version',
          'type',
          'baseUrl',
          'permissions',
          'capabilities',
          if (web) ...['search', 'detail', 'play'],
        ],
        'manifest');
    _integer(json['apiVersion'], 'apiVersion', min: 1, max: 1);
    final id = _string(json['id'], 'id', max: 128);
    if (!RegExp(r'^[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+$').hasMatch(id))
      _bad('id');
    final version = _string(json['version'], 'version', max: 64);
    if (!RegExp(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$')
        .hasMatch(version)) {
      _bad('version');
    }
    final input = _string(json['baseUrl'], 'baseUrl', max: 16384);
    final base = _uri(input, 'baseUrl', null);
    if (json.containsKey('permissions'))
      _checkLegacyManifest(json['permissions'], base, web);
    if (input.split('/').any((s) => s == '.' || s == '..') ||
        input.contains('%')) _bad('baseUrl');
    if (base.hasQuery ||
        !base.path.endsWith('/') ||
        !RegExp(r'^/(?:[a-zA-Z0-9_.~-]+/)*$').hasMatch(base.path))
      _bad('baseUrl');
    final capabilities = _strings(json['capabilities'], 'capabilities', max: 4);
    if (capabilities.length < 3 ||
        capabilities[0] != 'search' ||
        capabilities[1] != 'detail' ||
        capabilities[2] != 'play' ||
        (capabilities.length == 4 && (web || capabilities[3] != 'download'))) {
      _bad('capabilities');
    }
    JsonMap search = const {}, detail = const {}, play = const {};
    if (web) {
      search = _object(json['search'], 'search');
      detail = _object(json['detail'], 'detail');
      play = _object(json['play'], 'play');
      _onlyKeys(search, const ['path', 'queryKey', 'mode'], 'search');
      _onlyKeys(detail, const ['prefix'], 'detail');
      _onlyKeys(play, const ['prefix', 'kind'], 'play');
      if (!const [
        'document',
        'dynamic',
        'verification',
      ].contains(search['mode'])) _bad('search.mode');
      if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]{0,63}$')
          .hasMatch(_string(search['queryKey'], 'search.queryKey')))
        _bad('search.queryKey');
      if (play['kind'] != 'media') _bad('play.kind');
      _route(search['path'], 'search.path');
      _route(detail['prefix'], 'detail.prefix', prefix: true);
      _route(play['prefix'], 'play.prefix', prefix: true);
    }
    return SourceManifest(
      id: id,
      name: _string(json['name'], 'name', max: 60),
      version: version,
      type: type,
      baseUrl: base,
      capabilities: capabilities,
      search: Map.unmodifiable(search),
      detail: Map.unmodifiable(detail),
      play: Map.unmodifiable(play),
    );
  }

  static void _route(dynamic value, String key, {bool prefix = false}) {
    final path = _string(value, key);
    if (!RegExp(r'^/[a-zA-Z0-9._~-]+(?:/[a-zA-Z0-9._~-]+)*/?$')
            .hasMatch(path) ||
        path == '/' ||
        path.split('/').any((p) => p == '.' || p == '..') ||
        prefix && !path.endsWith('/')) {
      _denied(key);
    }
  }

  JsonMap toJson() => {
        'apiVersion': apiVersion,
        'id': id,
        'name': name,
        'version': version,
        'type': type,
        'baseUrl': baseUrl.toString(),
        'capabilities': capabilities,
        if (type == 'web') ...{
          'search': search,
          'detail': detail,
          'play': play
        },
      };
}
