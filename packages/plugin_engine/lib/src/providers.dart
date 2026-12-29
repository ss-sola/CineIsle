part of '../cineisle_plugin_engine.dart';

typedef PageReader = Future<Map<String, dynamic>> Function(PageRequest request);
typedef JsonPost = Future<Map<String, dynamic>> Function(
  Uri url,
  Map<String, dynamic> payload,
);

/// Decodes both platform WebView conventions and already decoded maps. Never
/// include raw page output in exceptions: it may contain signed media URLs.
Map<String, dynamic> decodePageResponse(Object? value) {
  const limit = 2 * 1024 * 1024;
  try {
    for (var round = 0; round < 2 && value is String; round++) {
      if (value.length > limit || utf8.encode(value).length > limit) {
        throw const SourceException('INVALID_RESPONSE');
      }
      value = jsonDecode(value);
    }
    if (value is Map) return decodeSourceJson(jsonEncode(value));
  } on FormatException {
    throw const SourceException('INVALID_RESPONSE');
  } on JsonUnsupportedObjectError {
    throw const SourceException('INVALID_RESPONSE');
  }
  throw const SourceException('INVALID_RESPONSE');
}

class PageRequest {
  PageRequest._(
      this.manifest, this.rules, this.operation, this.url, this._token);
  final WebRules rules;
  final SourceManifest manifest;
  final String operation;
  final Uri url;
  final _CancelToken _token;
  bool get isCancelled => _token.isCancelled;
  Future<void> get cancelled => _token.cancelled;

  /// This script is bundled in the application. Neither the website nor a
  /// downloaded manifest can supply executable code. Serialize all inputs.
  late final String script = 'JSON.stringify(($_inspector)(${jsonEncode({
        'url': url.toString(),
        'operation': operation,
        'host': manifest.baseUrl.host,
        'detailPrefix': manifest.detail['prefix'],
        'rules': rules.values
      })}))';

  /// The host may poll again in this same document, until its deadline.
  static bool pending(Map<String, dynamic> response) {
    final error = response['error'];
    return response['ok'] == false &&
        error is Map &&
        error['code'] == 'PENDING';
  }

  @override
  String toString() => 'PageRequest(${manifest.id}, $operation)';
}

void _id(String value) {
  if (value.trim().isEmpty ||
      value.runes.length > 256 ||
      RegExp(r'[\x00-\x1F\x7f]').hasMatch(value)) {
    throw const SourceException('INVALID_ARGUMENT');
  }
}

/// The host supplies the reader. All route and extraction rules come from
/// the installed plugin, not a compiled domain table.
final class WebSourceProvider implements SourceProvider {
  WebSourceProvider({
    required SourceManifest manifest,
    required this.readPage,
    required WebRules rules,
    this.metadataTtl = const Duration(minutes: 10),
    DateTime Function()? clock,
  })  : manifest = SourceManifest.fromJson(manifest.toJson()),
        _clock = clock ?? DateTime.now {
    this.rules = WebRules.fromJson(rules.values, this.manifest);
  }
  late final WebRules rules;

  @override
  final SourceManifest manifest;
  final PageReader readPage;
  final Duration metadataTtl;
  final DateTime Function() _clock;
  static const _maxCached = 32;
  DateTime? _pauseUntil;
  bool get autoSearch =>
      rules.autoSearch && !(_pauseUntil?.isAfter(_clock()) ?? false);
  final _results = LinkedHashMap<String, ({DateTime until, SearchPage page})>();
  final _catalog =
      LinkedHashMap<String, ({DateTime until, VideoDetail detail})>();

  // Only this instance can issue a challenge. A copied exception or a
  // serialized URL is not an instruction to open an arbitrary website.
  var _issued = Expando<DateTime>('web challenge');

  /// Resolve an outstanding challenge to a trusted, first-party start page.
  /// Expiration, source disable and session reset all invalidate old actions.
  Uri? challengeEntry(SourceException challenge) {
    final until = _issued[challenge];
    final page = challenge.pageUrl;
    if (until == null ||
        !until.isAfter(_clock()) ||
        page == null ||
        !manifest.allowsNavigation(page) ||
        page.origin != manifest.baseUrl.origin) {
      return null;
    }
    if (challenge.code == 'LOGIN_REQUIRED' && loginEntry != null)
      return loginEntry;
    return page;
  }

  Uri? get loginEntry => rules.loginPath == null
      ? null
      : manifest.baseUrl.resolve(rules.loginPath!);
  Uri _detailPage(String videoId) {
    _id(videoId);
    if (!rules.validId(videoId))
      throw const SourceException('INVALID_ARGUMENT');
    return manifest.baseUrl.resolve(
        '${manifest.detail['prefix']}$videoId${rules.values['detailSuffix'] ?? ''}');
  }

  Future<T> _read<T>(
    String operation,
    Uri url,
    T Function(JsonMap) decode,
  ) async {
    if (!manifest.allowsNavigation(url) ||
        url.origin != manifest.baseUrl.origin) {
      throw const SourceException('POLICY_DENIED');
    }
    final token = _CancelToken.current ?? _CancelToken();
    token.check();
    try {
      final response = await readPage(
        PageRequest._(manifest, rules, operation, url, token),
      );
      token.check();
      if (PageRequest.pending(response)) {
        throw SourceException(operation == 'play' ? 'NO_MEDIA' : 'TIMEOUT');
      }
      return await decodeResult(response, decode, manifest: manifest);
    } on SourceException catch (error) {
      token.check();
      if (operation == 'search' &&
          const {'ACCESS_DENIED', 'RATE_LIMITED'}.contains(error.code)) {
        _pauseUntil =
            _clock().add(Duration(seconds: error.retryAfterSeconds ?? 180));
      }
      if (!error.isChallenge) rethrow;
      if (error.pageUrl != url) throw const SourceException('POLICY_DENIED');
      if (operation == 'search')
        _pauseUntil = _clock().add(const Duration(minutes: 15));
      final ticket = SourceException(error.code, pageUrl: url);
      _issued[ticket] = _clock().add(const Duration(minutes: 15));
      throw ticket;
    }
  }

  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async {
    // This rule format only describes the first search page.
    if (page != 1)
      throw const SourceException('INVALID_ARGUMENT', field: 'page');
    final query = normalizeKeyword(keyword);
    final cached = _results[query];
    if (cached != null && cached.until.isAfter(_clock())) return cached.page;
    final url = rules.searchUri(manifest, query);
    return _read('search', url, (json) {
      final result = SearchPage.fromJson(
        json,
        expectedPage: page,
        manifest: manifest,
      );
      for (final item in result.items) {
        if (item.detailUrl != _detailPage(item.id))
          throw const SourceException('PAGE_CHANGED');
      }
      if (result.items.isNotEmpty) {
        if (_results.length >= 8) _results.remove(_results.keys.first);
        _results[query] =
            (until: _clock().add(const Duration(minutes: 2)), page: result);
      }
      _pauseUntil = null;
      return result;
    });
  }

  // Only expose public, previously validated data to the UI after
  // connectivity failures. Never synthesize a fresh play() response.
  bool _temporary(SourceException? error) =>
      rules.documentPlayback != null &&
      autoSearch &&
      const {'TIMEOUT', 'UNAVAILABLE'}.contains(error?.code);
  SearchPage? recentSearch(String keyword, SourceException? error) {
    if (!_temporary(error)) return null;
    final entry = _results[normalizeKeyword(keyword)];
    final now = _clock();
    if (entry == null ||
        now.isBefore(entry.until.subtract(const Duration(minutes: 2))) ||
        !now.isBefore(entry.until.add(const Duration(minutes: 8)))) return null;
    return entry.page;
  }

  VideoDetail? recentDetail(String id, SourceException error) {
    if (!_temporary(error)) return null;
    final entry = _catalog[id];
    final now = _clock();
    if (entry == null ||
        now.isBefore(entry.until.subtract(metadataTtl)) ||
        !now.isBefore(entry.until.add(const Duration(minutes: 20))))
      return null;
    return entry.detail;
  }

  /// A host may prefill this provider with a previously validated episode
  /// index. Never include resolved media, cookies or a signed address.
  void prime(VideoDetail detail) {
    final checked = VideoDetail.fromJson(detail.toJson(), manifest: manifest);
    if (checked.detailUrl != _detailPage(checked.id))
      throw const SourceException('PAGE_CHANGED');
    for (final line in checked.lines) {
      for (final episode in line.episodes) {
        _validatePage(checked.id, line.id, episode);
      }
    }
    _catalog.remove(checked.id);
    if (_catalog.length >= _maxCached) _catalog.remove(_catalog.keys.first);
    _catalog[checked.id] = (until: _clock().add(metadataTtl), detail: checked);
  }

  Uri _validatePage(String id, String line, Episode ep) {
    final u = ep.pageUrl;
    if (u == null ||
        !manifest.allowsNavigation(u) ||
        u.origin != manifest.baseUrl.origin ||
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(ep.id) ||
        !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(line)) {
      throw const SourceException('POLICY_DENIED');
    }
    final param = rules.lineParam;
    final withLine = (rules.values['episodePath'] as String).contains('{line}');
    final valid = ep.id != rules.values['skipEpisode'] &&
        u.path == rules.episodePath(id, line, ep.id) &&
        (param != null
            ? (!u.hasQuery && line == 'main' || u.query == '$param=$line')
            : !u.hasQuery && (withLine || line == 'main'));
    if (!valid) throw const SourceException('PAGE_CHANGED');
    return u;
  }

  void invalidate([String? videoId]) {
    if (videoId == null) {
      _catalog.clear();
      _results.clear();
      _pauseUntil = null;
      _issued = Expando<DateTime>('web challenge');
    } else {
      _catalog.remove(videoId);
    }
  }

  @override
  Future<VideoDetail> detail(String videoId) async {
    final cached = _catalog[videoId];
    if (cached != null && cached.until.isAfter(_clock())) return cached.detail;
    final item = await _read(
      'detail',
      _detailPage(videoId),
      (json) =>
          VideoDetail.fromJson(json, manifest: manifest, expectedId: videoId),
    );
    _CancelToken.current?.check();
    prime(item);
    return item;
  }

  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    _id(lineId);
    _id(episodeId);
    final item = _catalog[videoId]?.detail ?? await detail(videoId);
    try {
      return await _resolve(item, lineId, episodeId);
    } on SourceException catch (e) {
      if (!const {'NOT_FOUND', 'PAGE_CHANGED'}.contains(e.code)) rethrow;
      _CancelToken.current?.check();
      invalidate(videoId);
      return _resolve(await detail(videoId), lineId, episodeId);
    }
  }

  Future<MediaTarget> _resolve(
    VideoDetail video,
    String lineId,
    String episodeId,
  ) {
    final page = _validatePage(
      video.id,
      lineId,
      video.episode(lineId, episodeId),
    );
    return _read(
      'play',
      page,
      (json) => MediaTarget.fromJson(json, manifest: manifest),
    );
  }
}

/// HTTP providers supply a v1 result envelope. A plain v1 success payload is
/// also accepted for compatibility with the original POST-based draft.
final class HttpSourceProvider implements SourceProvider {
  HttpSourceProvider({required SourceManifest manifest, required this.post})
      : manifest = SourceManifest.fromJson(manifest.toJson()) {
    if (this.manifest.type != 'http')
      throw const SourceException('POLICY_DENIED');
  }
  @override
  final SourceManifest manifest;
  final JsonPost post;

  Future<T> _call<T>(
    String op,
    JsonMap input,
    T Function(JsonMap) decode,
  ) async {
    final url = manifest.baseUrl.resolve(op);
    if (!manifest.allowsApi(url)) throw const SourceException('POLICY_DENIED');
    final token = _CancelToken.current;
    token?.check();
    final raw = await post(url, input);
    token?.check();
    if (raw.containsKey('ok'))
      return decodeResult(raw, decode, manifest: manifest);
    if (raw.containsKey('error')) {
      return decodeResult(
        {'ok': false, 'error': raw['error']},
        decode,
        manifest: manifest,
      );
    }
    return decode(raw);
  }

  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async {
    if (page < 1)
      throw const SourceException('INVALID_ARGUMENT', field: 'page');
    return _call(
      'search',
      {'keyword': normalizeKeyword(keyword), 'page': page},
      (json) =>
          SearchPage.fromJson(json, expectedPage: page, manifest: manifest),
    );
  }

  @override
  Future<VideoDetail> detail(String videoId) async {
    _id(videoId);
    return _call(
      'detail',
      {'videoId': videoId},
      (json) =>
          VideoDetail.fromJson(json, expectedId: videoId, manifest: manifest),
    );
  }

  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    _id(videoId);
    _id(lineId);
    _id(episodeId);
    return _call(
        'play',
        {
          'videoId': videoId,
          'lineId': lineId,
          'episodeId': episodeId,
        },
        (json) => MediaTarget.fromJson(json, manifest: manifest));
  }
}
