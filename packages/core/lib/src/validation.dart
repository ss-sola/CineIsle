part of 'protocol.dart';

final _unsafe = RegExp(r'[\x00-\x1f\x7f]');
final _hostLabel = RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$');
final _domainSuffix = RegExp(r'^[a-z][a-z0-9-]+$');
final _urlPrefix = RegExp(r'^https://([^/?#]+)', caseSensitive: false);
final _addressLike = RegExp(
  r'(?:[a-z][a-z0-9+.-]*:[/\\]{2}|^[/\\]{2}|^(?:https?|file|data|blob|javascript):|^(?:[a-z0-9-]+\.)+[a-z]{2,}(?::[0-9]+)?/|[?#][^?#&=\s]+[ \t]*=|(?:^|[?&#;])(?:token|access_token|auth(?:_key)?|sig(?:nature)?|sign|x-(?:amz|goog)-(?:signature|credential|security-token))[ \t]*=)',
  caseSensitive: false,
);
final _escapedAscii = RegExp(r'%([0-7][0-9a-fA-F])');

/// Catalog IDs are stored in history. Keep opaque identifiers byte-for-byte,
/// but reject URLs and query credentials, including encoded links.
bool isSafeCatalogId(Object? value) {
  if (value is! String ||
      value.trim().isEmpty ||
      value.runes.length > 256 ||
      _unsafe.hasMatch(value)) return false;
  var probe = value.trim();
  for (var i = 0; i <= 2; i++) {
    if (_addressLike.hasMatch(probe) || _unsafe.hasMatch(probe)) return false;
    if (i == 2 || !probe.contains('%')) break;
    probe = probe
        .replaceAllMapped(_escapedAscii,
            (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)))
        .trim();
  }
  return true;
}

String _catalogId(dynamic value, String field) {
  if (!isSafeCatalogId(value)) _bad(field);
  return value as String;
}

Never _bad(String field) =>
    throw SourceException('INVALID_RESPONSE', field: field);
Never _denied(String field) =>
    throw SourceException('POLICY_DENIED', field: field);

String _string(
  dynamic raw,
  String field, {
  int max = 256,
  bool multiline = false,
}) {
  if (raw is! String || raw.trim().isEmpty || raw.runes.length > max)
    _bad(field);
  final text = multiline ? raw.replaceAll(RegExp(r'[\r\n\t]'), '') : raw;
  if (_unsafe.hasMatch(text)) _bad(field);
  return raw;
}

String? _optional(
  JsonMap json,
  String name, {
  int max = 256,
  bool multiline = false,
}) =>
    json[name] == null
        ? null
        : _string(json[name], name, max: max, multiline: multiline);

int _integer(dynamic raw, String field, {int min = 0, int max = 2147483647}) {
  if (raw is! int || raw < min || raw > max) _bad(field);
  return raw;
}

bool _boolean(dynamic raw, String field) {
  if (raw is! bool) _bad(field);
  return raw;
}

JsonMap _object(dynamic raw, String field) {
  if (raw is! Map<String, dynamic>) _bad(field);
  return raw;
}

List<T> _list<T>(
  dynamic raw,
  String field,
  T Function(dynamic) decode, {
  int max = 5000,
}) {
  if (raw is! List || raw.length > max) _bad(field);
  return List<T>.unmodifiable(raw.map<T>(decode));
}

List<String> _strings(dynamic raw, String field, {int max = 128}) =>
    _list<String>(raw, field, (v) => _string(v, field), max: max);

void _unique(Iterable<String> ids, String field) {
  final seen = <String>{};
  for (final id in ids) {
    if (!seen.add(id)) _bad(field);
  }
}

void _onlyKeys(JsonMap json, Iterable<String> allowed, String field) {
  if (json.keys.any((name) => !allowed.contains(name))) _bad(field);
}

bool _host(String h) {
  final parts = h.split('.');
  if (h == 'home.arpa' ||
      h.endsWith('.home.arpa') ||
      h.length > 253 ||
      parts.length < 2 ||
      !_domainSuffix.hasMatch(parts.last) ||
      !parts.every(_hostLabel.hasMatch)) return false;
  return !const {
    'localhost',
    'local',
    'internal',
    'invalid',
    'onion',
    'lan',
    'home',
  }.contains(parts.last);
}

bool _https(Uri uri, Iterable<String>? domains,
    {bool allowSegmentPort = false}) {
  return uri.isAbsolute &&
      uri.scheme == 'https' &&
      uri.hasAuthority &&
      !uri.hasFragment &&
      uri.userInfo.isEmpty &&
      (uri.port == 443 || allowSegmentPort && uri.port == 65) &&
      _host(uri.host) &&
      (domains == null || domains.contains(uri.host));
}

Uri _uri(dynamic raw, String field, Iterable<String>? domains) {
  final s = _string(raw, field, max: 16384);
  if (RegExp(r'[\s\\]').hasMatch(s)) _denied(field);
  final authority = _urlPrefix.firstMatch(s)?.group(1);
  if (authority == null ||
      !RegExp(r'^[A-Za-z0-9.-]+(?::443)?$').hasMatch(authority)) {
    _denied(field);
  }
  final parsed = Uri.tryParse(s);
  if (parsed == null || !_https(parsed, domains)) _denied(field);
  return parsed;
}

Uri? _optionalUri(JsonMap json, String name, Iterable<String>? hosts) =>
    json[name] == null ? null : _uri(json[name], name, hosts);

/// jsonDecode accepts repeated object members. Reject ambiguity before the
/// decoder overwrites values, including escaped duplicates like "id"/"\u0069d".
/// This pass only checks keys and depth; jsonDecode owns the JSON grammar.
void _checkKeys(String input) {
  final scopes = <Set<String>?>[];
  for (var i = 0; i < input.length; i++) {
    final ch = input.codeUnitAt(i);
    if (ch == 0x7b || ch == 0x5b) {
      if (scopes.length >= 48) _bad('payload.depth');
      scopes.add(ch == 0x7b ? <String>{} : null);
    } else if (ch == 0x7d || ch == 0x5d) {
      if (scopes.isEmpty) _bad('payload');
      scopes.removeLast();
    } else if (ch == 0x22) {
      final start = i;
      var escaped = false;
      while (++i < input.length) {
        final byte = input.codeUnitAt(i);
        if (byte == 0x22) break;
        if (byte == 0x5c) {
          escaped = true;
          i++;
        }
      }
      if (i >= input.length) _bad('payload');
      if (scopes.isEmpty || scopes.last == null) continue;
      var j = i + 1;
      while (j < input.length && input.codeUnitAt(j) <= 32) {
        j++;
      }
      if (j < input.length && input.codeUnitAt(j) == 0x3a) {
        final key = escaped
            ? jsonDecode(input.substring(start, i + 1)) as String
            : input.substring(start + 1, i);
        if (!scopes.last!.add(key)) _bad('payload.duplicateKey');
      }
    }
  }
}
