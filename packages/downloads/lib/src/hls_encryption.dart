part of 'queue.dart';

typedef _Cipher = ({int slot, String iv});
typedef _KeyTag = ({Uri uri, String? iv});

/// Accept only the standard, non-DRM HLS full-segment format. Parse the
/// complete attribute list so a quoted URI can't masquerade as another field.
_KeyTag? _parseEncryption(String line, Uri Function(String) resolve) {
  const protected = TransferFailure('PROTECTED_MEDIA');
  final attrs = <String, String>{};
  final attribute = RegExp(r'([A-Z0-9-]+)=("[^"\r\n]*"|[^,"\s]+)');
  var offset = line.indexOf(':') + 1;
  while (offset < line.length) {
    final m = attribute.matchAsPrefix(line, offset);
    if (m == null || attrs.containsKey(m[1])) _invalidIndex();
    attrs[m[1]!] = m[2]!;
    offset = m.end;
    if (offset == line.length) break;
    if (line[offset++] != ',' || offset == line.length) _invalidIndex();
  }
  if (attrs['METHOD'] == 'NONE') {
    if (attrs.length != 1 || line.startsWith('#EXT-X-SESSION-KEY:'))
      _invalidIndex();
    return null;
  }
  if (attrs['METHOD'] == null) _invalidIndex();
  final uri = attrs['URI'];
  if (uri == null ||
      uri.length < 3 ||
      !uri.startsWith('"') ||
      !uri.endsWith('"')) {
    _invalidIndex();
  }
  if (attrs['METHOD'] != 'AES-128' ||
      (attrs['KEYFORMAT'] ?? '"identity"') != '"identity"' ||
      (attrs['KEYFORMATVERSIONS'] ?? '"1"') != '"1"' ||
      attrs.keys.any((k) => !const {
            'METHOD',
            'KEYFORMAT',
            'KEYFORMATVERSIONS',
            'URI',
            'IV'
          }.contains(k))) {
    // The downloader can preserve a protected representation as opaque
    // bytes. Never resolve a license URI or pass its metadata to a worker.
    throw protected;
  }
  final iv = attrs['IV'];
  if (iv != null && !RegExp(r'^0[xX][0-9a-fA-F]{1,32}$').hasMatch(iv))
    _invalidIndex();
  final location = resolve(uri.substring(1, uri.length - 1));
  if (!location.isScheme('https')) throw protected;
  return (uri: location, iv: iv?.substring(2).toLowerCase().padLeft(32, '0'));
}

/// Respect the key service's cache grant, including Age and server clock
/// skew. Do not turn an online session into a perpetual offline license.
DateTime _keyExpiry(TransferResponse response, DateTime? grantEnd) {
  const denied = TransferFailure('OFFLINE_KEY_NOT_CACHEABLE');
  const invalid = TransferFailure('OFFLINE_CACHE_INVALID');
  const expired = TransferFailure('OFFLINE_CACHE_EXPIRED');
  final now = DateTime.now().toUtc();
  final directives =
      response.cacheControl?.toLowerCase().split(',') ?? const [];
  final deadlines = <DateTime>[];
  final age = int.tryParse(response.age?.trim() ?? '0');
  if (age == null || age < 0 || age > 2147483647) throw invalid;
  DateTime parseDate(String value) {
    try {
      return HttpDate.parse(value);
    } catch (_) {
      throw invalid;
    }
  }

  final server = response.date == null ? now : parseDate(response.date!);
  final elapsed = max(age, now.difference(server).inSeconds);
  for (final value in directives) {
    final name = value.split('=').first.trim();
    if (name == 'no-store') throw denied;
    if (name == 'no-cache') throw const TransferFailure('OFFLINE_REVALIDATION');
    if (name != 'max-age') continue;
    final m = RegExp(r'^max-age\s*=\s*(?:"([0-9]+)"|([0-9]+))$')
        .firstMatch(value.trim());
    if (m == null) throw invalid;
    final seconds = int.tryParse((m[1] ?? m[2])!);
    if (seconds == null || seconds > 2147483647) throw invalid;
    if (seconds == 0) throw const TransferFailure('OFFLINE_REVALIDATION');
    if (seconds <= elapsed) throw expired;
    deadlines.add(now.add(Duration(seconds: seconds - elapsed)));
  }
  if (response.expires != null) {
    final lifetime = parseDate(response.expires!).difference(server).inSeconds;
    deadlines.add(now.add(Duration(seconds: lifetime - elapsed)));
  }
  if (deadlines.isEmpty)
    throw const TransferFailure('OFFLINE_CACHE_UNSPECIFIED');
  if (grantEnd != null) deadlines.add(grantEnd.toUtc());
  final until = deadlines.reduce((a, b) => a.isBefore(b) ? a : b);
  if (!until.isAfter(now)) throw expired;
  return until;
}

extension _KeyPlanning on _Planner {
  /// Never send key addresses or key data to the fragment workers.
  _Cipher _cipher(_KeyTag tag, BigInt sequence, bool init) {
    if (init && tag.iv == null) _invalidIndex();
    if (sequence.bitLength > 64) _invalidIndex();
    final slot = _keySlots.putIfAbsent(tag.uri, () => _keySlots.length);
    if (slot >= OfflineHlsKeys.maxKeys)
      throw const TransferFailure('TOO_LARGE');
    return (
      slot: slot,
      iv: tag.iv ?? sequence.toRadixString(16).padLeft(32, '0')
    );
  }

  Future<OfflineHlsKeys> _loadKeys() async {
    final keys = <Uint8List>[];
    DateTime? until;
    try {
      for (final uri in _keySlots.keys) {
        final response = await _get(uri, key: true);
        try {
          grant.check(response.effective ?? uri);
          if (response.status != 200 ||
              response.range != null ||
              response.length != -1 && response.length != 16 ||
              const {
                'text/html',
                'application/json',
                'application/vnd.apple.mpegurl'
              }.contains(response.mimeType)) {
            throw const TransferFailure('OFFLINE_KEY_INVALID');
          }
          final expiry = _keyExpiry(response, grant.expiresAt);
          if (until == null || expiry.isBefore(until)) until = expiry;
        } catch (_) {
          await _drop(response);
          rethrow;
        }
        final Uint8List bytes;
        try {
          bytes = await _bounded(response, 16);
        } on TransferFailure {
          throw const TransferFailure('OFFLINE_KEY_INVALID');
        }
        if (bytes.length != 16) {
          bytes.fillRange(0, bytes.length, 0);
          throw const TransferFailure('OFFLINE_KEY_INVALID');
        }
        keys.add(bytes);
      }
      return OfflineHlsKeys(keys, until!);
    } catch (_) {
      for (final key in keys) {
        key.fillRange(0, key.length, 0);
      }
      rethrow;
    }
  }
}
