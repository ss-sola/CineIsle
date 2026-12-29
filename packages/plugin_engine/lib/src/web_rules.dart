part of '../cineisle_plugin_engine.dart';

/// Declarative web adapter installed as JSON. This is data only. No script,
/// extraction expression or arbitrary outbound URL is accepted from a file.
final class WebRules {
  WebRules._(this.values);
  final JsonMap values;
  static const _selectors = {
    'card',
    'link',
    'name',
    'cover',
    'remark',
    'heading',
    'episode',
    'tabs',
    'tabName',
    'panel',
    'verificationForm',
    'loginForm',
    'poster',
    'year',
    'description',
  };
  static const _keys = {
    ..._selectors,
    'videoParts',
    'detailSuffix',
    'episodePath',
    'lineParam',
    'loginPath',
    'captchaPaths',
    'searchSuffix',
    'labelFromText',
    'firstPartyFrames',
    'linePanelKey',
    'skipEpisode',
    'autoSearch',
    'segmentOrigins',
    'preferredLine',
    'documentPlayback',
    'framePath',
    'singleList',
  };
  static final _path = RegExp(r'^/[a-zA-Z0-9_/-]{1,100}$');
  static final _piece = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
  static Never _reject() =>
      throw const SourceException('POLICY_DENIED', field: 'rules');

  factory WebRules.fromJson(JsonMap raw, SourceManifest m) {
    if (m.type != 'web' ||
        m.baseUrl.path != '/' ||
        !m.supportsPlayback ||
        raw.keys.any((k) => !_keys.contains(k))) _reject();
    final map = JsonMap.of(raw);
    for (final k in ['card', 'heading', 'episode', 'episodePath']) {
      if (raw[k] is! String || (raw[k] as String).isEmpty) _reject();
    }
    for (final k in _selectors) {
      if (!raw.containsKey(k)) continue;
      final v = raw[k];
      if (v is! String ||
          v.length > 180 ||
          v.trim().isEmpty ||
          !RegExp(r'''^[\w .#,[\]="*^$/-]+$''').hasMatch(v)) _reject();
    }
    for (final k in ['labelFromText', 'firstPartyFrames', 'autoSearch']) {
      if (raw.containsKey(k) && raw[k] is! bool) _reject();
    }
    for (final k in ['lineParam', 'skipEpisode']) {
      if (raw.containsKey(k) &&
          (raw[k] is! String || !_piece.hasMatch(raw[k] as String))) _reject();
    }
    if (!const [null, 1, 2].contains(raw['videoParts'])) _reject();
    for (final key in ['searchSuffix', 'detailSuffix']) {
      if (!const [null, '', '.html', '.htm'].contains(raw[key]) &&
          !(key == 'searchSuffix' && raw[key] == '-------------.html'))
        _reject();
    }
    if (raw['searchSuffix'] != null &&
        !(m.search['path'] as String).endsWith('/')) _reject();
    final login = raw['loginPath'];
    if (login != null &&
        (login is! String || !_path.hasMatch(login) || login.contains('//')))
      _reject();
    final captcha = raw['captchaPaths'];
    if (captcha != null) {
      if (captcha is! List ||
          captcha.length > 6 ||
          captcha.any(
              (v) => v is! String || !_path.hasMatch(v) || v.contains('//')))
        _reject();
      map['captchaPaths'] = List<String>.unmodifiable(captcha.cast<String>());
    }
    if (raw.containsKey('preferredLine') &&
        (raw['preferredLine'] is! String ||
            !_piece.hasMatch(raw['preferredLine'] as String))) _reject();
    final origins = raw['segmentOrigins'];
    if (origins != null) {
      if (origins is! List || origins.length > 6) _reject();
      for (final value in origins) {
        if (value is! String) _reject();
        final u = Uri.tryParse(value);
        if (u == null ||
            u.scheme != 'https' ||
            u.host.isEmpty ||
            !m.allowsMedia(u, allowSegmentPort: true) ||
            u.port != 65 ||
            value != u.origin) _reject();
      }
      map['segmentOrigins'] = List<String>.unmodifiable(origins.cast<String>());
    }
    final mode = raw['documentPlayback'];
    if (mode != null && !const ['playerJson', 'frameUrl'].contains(mode))
      _reject();
    if (mode == 'frameUrl') {
      final path = raw['framePath'];
      if (path is! String || !_path.hasMatch(path) || path.contains('//'))
        _reject();
    } else if (raw.containsKey('framePath')) {
      _reject();
    }
    // A public document is parsed locally, without site login or execution.
    if (mode != null &&
        (login != null ||
            captcha != null ||
            raw.containsKey('loginForm') ||
            raw.containsKey('verificationForm') ||
            raw.containsKey('lineParam') ||
            raw.containsKey('panel') ||
            raw.containsKey('tabs') ||
            raw['videoParts'] == 2)) _reject();
    final template = raw['episodePath'] as String;
    if (mode != null && !template.contains('{line}')) _reject();
    final joined =
        template == '${m.play['prefix']}{video}-{line}-{episode}.html';
    if (raw.containsKey('singleList') &&
        (raw['singleList'] is! bool ||
            !joined ||
            mode != 'frameUrl' ||
            raw.containsKey('preferredLine'))) _reject();
    if (template.length > 175 ||
        !template.startsWith(m.play['prefix'] as String) ||
        template.contains('//') ||
        template.contains('..') ||
        !joined &&
            !RegExp(r'^/(?:[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9]+)?|\{(?:video|line|episode)\})(?:/(?:[a-zA-Z0-9_-]+(?:\.[a-zA-Z0-9]+)?|\{(?:video|line|episode)\}))*(?:\.html?)?$')
                .hasMatch(template) ||
        '{video}'.allMatches(template).length != 1 ||
        '{episode}'.allMatches(template).length != 1 ||
        '{line}'.allMatches(template).length > 1 ||
        (template.contains('{line}') && raw.containsKey('lineParam')))
      _reject();
    if (raw.containsKey('linePanelKey') &&
        (raw['linePanelKey'] is! String ||
            !RegExp(r'^[a-zA-Z0-9_-]*\{video\}[a-zA-Z0-9_-]+\{line\}$')
                .hasMatch(raw['linePanelKey'] as String))) _reject();
    return WebRules._(Map.unmodifiable(map));
  }
  bool get singleList => values['singleList'] == true;
  String? get documentPlayback => values['documentPlayback'] as String?;
  String? get framePath => values['framePath'] as String?;
  List<String> get segmentOrigins =>
      values['segmentOrigins'] as List<String>? ?? const [];
  String? get loginPath => values['loginPath'] as String?;
  String? get lineParam => values['lineParam'] as String?;
  List<String> get captchaPaths =>
      values['captchaPaths'] as List<String>? ?? const [];
  bool get autoSearch => values['autoSearch'] != false;
  bool validId(String id) => (values['videoParts'] == 2
          ? RegExp(r'^\d{1,20}/\d{1,20}$')
          : RegExp(r'^\d{1,20}$'))
      .hasMatch(id);
  Uri searchUri(SourceManifest manifest, String query) {
    final path = manifest.search['path'] as String;
    final suffix = values['searchSuffix'] as String?;
    if (suffix != null) {
      if (query.contains('/') ||
          query.contains('\\') ||
          query == '.' ||
          query == '..') throw const SourceException('INVALID_ARGUMENT');
      return manifest.baseUrl.replace(pathSegments: [
        ...path.split('/').where((s) => s.isNotEmpty),
        '$query$suffix'
      ]);
    }
    return manifest.baseUrl.resolve(path).replace(
        queryParameters: {manifest.search['queryKey'] as String: query});
  }

  String episodePath(String id, String line, String ep) {
    if (singleList) {
      final parts = RegExp(r'^(\d{1,20})-(\d{1,20})$').firstMatch(ep);
      if (line != 'main' || parts == null) _reject();
      line = parts[1]!;
      ep = parts[2]!;
    }
    return (values['episodePath'] as String)
        .replaceAll('{video}', id)
        .replaceAll('{line}', line)
        .replaceAll('{episode}', ep);
  }
}

final class InstalledPlugin {
  InstalledPlugin._(this.manifest, this.rules);
  final SourceManifest manifest;
  final WebRules? rules;
  factory InstalledPlugin.fromJson(JsonMap json) {
    if (json.containsKey('manifest')) {
      if (json.length != 2 ||
          json['manifest'] is! JsonMap ||
          json['rules'] is! JsonMap) {
        throw const SourceException('INVALID_RESPONSE');
      }
      final manifest = SourceManifest.fromJson(json['manifest'] as JsonMap);
      return InstalledPlugin._(
          manifest, WebRules.fromJson(json['rules'] as JsonMap, manifest));
    }
    final m = SourceManifest.fromJson(json);
    if (m.type != 'http') throw const SourceException('POLICY_DENIED');
    return InstalledPlugin._(m, null);
  }
  factory InstalledPlugin.parse(String s) =>
      InstalledPlugin.fromJson(decodeSourceJson(s, maxBytes: 256 * 1024));
  JsonMap toJson() => rules == null
      ? manifest.toJson()
      : {'manifest': manifest.toJson(), 'rules': rules!.values};
}
