import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Only the app can supply this storage. Plugins never receive a vault handle.
final class DeviceHlsVault implements OfflineHlsVault {
  const DeviceHlsVault();

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    mOptions: MacOsOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
      usesDataProtectionKeychain: false,
    ),
  );

  String _name(String id) {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id)) {
      throw const FormatException('Invalid offline item id');
    }
    return 'cineisle_hls_v1_$id';
  }

  @override
  Future<void> write(String id, String value) =>
      _storage.write(key: _name(id), value: value);

  @override
  Future<String?> read(String id) => _storage.read(key: _name(id));

  @override
  Future<void> remove(String id) => _storage.delete(key: _name(id));
}
