import 'dart:convert';

part 'validation.dart';
part 'manifest.dart';
part 'catalog.dart';
part 'media.dart';

typedef JsonMap = Map<String, dynamic>;

abstract interface class SourceProvider {
  SourceManifest get manifest;
  Future<SearchPage> search(String keyword, {int page = 1});
  Future<VideoDetail> detail(String videoId);
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  });
}

/// An intentionally small error boundary. Never include raw response text,
/// headers, URLs, user-entered searches or other private data in the message.
final class SourceException implements Exception {
  const SourceException(
    this.code, {
    this.pageUrl,
    this.retryAfterSeconds,
    this.field,
  });
  final String code;
  final Uri? pageUrl;
  bool get isChallenge =>
      (code == 'LOGIN_REQUIRED' || code == 'VERIFICATION_REQUIRED') &&
      pageUrl != null;
  final int? retryAfterSeconds;
  final String? field;

  static const codes = <String>{
    'LOGIN_REQUIRED',
    'VERIFICATION_REQUIRED',
    'RATE_LIMITED',
    'NO_MEDIA',
    'MEDIA_UNPLAYABLE',
    'INVALID_ARGUMENT',
    'NOT_FOUND',
    'ACCESS_DENIED',
    'UNAVAILABLE',
    'TIMEOUT',
    'CANCELLED',
    'PAGE_CHANGED',
    'INVALID_RESPONSE',
    'POLICY_DENIED',
    'UNSUPPORTED_MEDIA',
  };

  factory SourceException.fromJson(JsonMap json, {SourceManifest? manifest}) {
    final code = _string(json['code'], 'error.code', max: 64);
    if (!codes.contains(code)) _bad('error.code');
    final challenge =
        code == 'LOGIN_REQUIRED' || code == 'VERIFICATION_REQUIRED';
    final wait = json['retryAfterSeconds'];
    if (!challenge && json.containsKey('pageUrl')) _bad('error.pageUrl');
    if (wait != null && code != 'RATE_LIMITED') _bad('error.retryAfterSeconds');
    return SourceException(
      code,
      pageUrl: challenge
          ? _uri(
              json['pageUrl'],
              'error.pageUrl',
              manifest?.siteHosts,
            )
          : null,
      retryAfterSeconds: wait == null
          ? null
          : _integer(wait, 'error.retryAfterSeconds', min: 1, max: 300),
    );
  }

  JsonMap toJson() => {
        'code': code,
        if (pageUrl != null) 'pageUrl': pageUrl.toString(),
        if (retryAfterSeconds != null) 'retryAfterSeconds': retryAfterSeconds,
      };

  @override
  String toString() => 'SourceException($code)';
}

T decodeResult<T>(
  JsonMap json,
  T Function(JsonMap) decode, {
  SourceManifest? manifest,
}) {
  if (json['ok'] == true && !json.containsKey('error')) {
    return decode(_object(json['data'], 'data'));
  }
  if (json['ok'] == false && !json.containsKey('data')) {
    throw SourceException.fromJson(
      _object(json['error'], 'error'),
      manifest: manifest,
    );
  }
  _bad('ok');
}

String normalizeKeyword(String keyword) {
  final result = keyword.trim();
  if (result.isEmpty || result.runes.length > 100 || _unsafe.hasMatch(result)) {
    throw const SourceException('INVALID_ARGUMENT', field: 'keyword');
  }
  return result;
}

/// Validates a payload before entering a model factory; never reports input.
JsonMap decodeSourceJson(String input, {int maxBytes = 2 * 1024 * 1024}) {
  if (input.length > maxBytes || utf8.encode(input).length > maxBytes)
    _bad('payload');
  try {
    _checkKeys(input);
    return _object(jsonDecode(input), 'payload');
  } on FormatException {
    _bad('payload');
  }
}
