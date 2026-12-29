import 'package:flutter/services.dart';

/// Keeps orientation changes in order, including back during a pending lock.
class MobileScreenMode {
  MobileScreenMode({
    this.restoreOrientations = const [],
    this.restoreUiMode = SystemUiMode.edgeToEdge,
  });

  final List<DeviceOrientation> restoreOrientations;
  final SystemUiMode restoreUiMode;
  Future<void> _pending = Future<void>.value();

  Future<void> set(bool fullscreen) {
    return _pending = _pending.then((_) async {
      try {
        await SystemChrome.setPreferredOrientations(
          fullscreen
              ? const [
                  DeviceOrientation.landscapeLeft,
                  DeviceOrientation.landscapeRight,
                ]
              : restoreOrientations,
        );
      } on PlatformException {
        // The player rotates within the viewport when OS orientation is fixed.
      } on MissingPluginException {
        // Some embedder targets have no orientation service.
      }
      try {
        await SystemChrome.setEnabledSystemUIMode(
          fullscreen ? SystemUiMode.immersiveSticky : restoreUiMode,
        );
      } on PlatformException {
        // System bars may be managed by the operating system.
      } on MissingPluginException {
        // No system UI service in this host.
      }
    });
  }
}
