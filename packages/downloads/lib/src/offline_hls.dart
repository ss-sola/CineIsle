import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'public_http.dart';

/// Device-bound storage. Implementations must not fall back to plaintext.
abstract interface class OfflineHlsVault {
  Future<void> write(String id, String value);
  Future<String?> read(String id);
  Future<void> remove(String id);
}

/// Keys are bound to a specific local index and its encrypted payload digest.
/// The caller owns the returned handle and clears it after use.
final class OfflineHlsKeys {
  OfflineHlsKeys(this._keys, this.validUntil) {
    if (_keys.isEmpty ||
        _keys.length > maxKeys ||
        _keys.any((k) => k.length != 16)) {
      throw const TransferFailure('OFFLINE_KEY_INVALID');
    }
  }

  static const maxKeys = 128;
  final List<Uint8List> _keys;
  final DateTime validUntil;
  bool _closed = false;
  int get length => _keys.length;
  bool get usable => !_closed && DateTime.now().toUtc().isBefore(validUntil);

  Uint8List at(int index) {
    if (!usable) throw const TransferFailure('OFFLINE_KEY_EXPIRED');
    return _keys[index];
  }

  static String indexDigest(List<int> bytes) =>
      sha256.convert(bytes).toString();

  Future<void> persist(
      OfflineHlsVault vault, String id, String indexHash) async {
    if (!usable) throw const TransferFailure('OFFLINE_KEY_EXPIRED');
    final record = jsonEncode({
      'v': 1,
      'index': indexHash,
      'expires': validUntil.millisecondsSinceEpoch,
      'keys': _keys.map(base64Encode).toList(),
    });
    try {
      await vault.write(id, record);
      if (await vault.read(id) != record) {
        throw const TransferFailure('OFFLINE_KEY_STORAGE');
      }
    } catch (_) {
      throw const TransferFailure('OFFLINE_KEY_STORAGE');
    }
  }

  static Future<OfflineHlsKeys> load(
      OfflineHlsVault? vault, String id, String indexHash) async {
    if (vault == null) throw const TransferFailure('OFFLINE_KEY_STORAGE');
    String? record;
    try {
      record = await vault.read(id);
    } catch (_) {
      throw const TransferFailure('OFFLINE_KEY_STORAGE');
    }
    if (record == null) throw const TransferFailure('OFFLINE_KEY_MISSING');
    try {
      if (record.length > 8192) throw const FormatException();
      final data = jsonDecode(record);
      if (data is! Map ||
          data['v'] != 1 ||
          data['index'] != indexHash ||
          data['keys'] is! List ||
          data['expires'] is! int) {
        throw const FormatException();
      }
      final until = DateTime.fromMillisecondsSinceEpoch(data['expires'] as int,
          isUtc: true);
      if (!until.isAfter(DateTime.now().toUtc())) {
        try {
          await vault.remove(id);
        } catch (_) {}
        throw const TransferFailure('OFFLINE_KEY_EXPIRED');
      }
      return OfflineHlsKeys(
          [for (final key in data['keys'] as List) base64Decode(key as String)],
          until);
    } on TransferFailure {
      rethrow;
    } catch (_) {
      throw const TransferFailure('OFFLINE_KEY_INVALID');
    }
  }

  void close() {
    _closed = true;
    for (final bytes in _keys) {
      bytes.fillRange(0, bytes.length, 0);
    }
  }
}
