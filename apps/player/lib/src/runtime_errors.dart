import 'dart:async';

import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:flutter/foundation.dart';

/// Adds diagnostics to the existing handlers without changing error delivery
/// or retaining raw exception messages. Defer notification until after build.
final class RuntimeErrors {
  RuntimeErrors(this.log);
  final ActivityLog log;
  FlutterExceptionHandler? _priorFlutter;
  bool Function(Object, StackTrace)? _priorAsync;
  bool _installed = false, _reporting = false;
  void _report(RuntimeStage stage, Object error, StackTrace? stack) {
    if (!_installed || _reporting || !log.enabled) return;
    scheduleMicrotask(() {
      if (!_installed || !log.enabled) return;
      _reporting = true;
      try {
        log.trace().record(
          stage,
          level: LogLevel.error,
          error: error,
          stack: stack,
        );
      } finally {
        _reporting = false;
      }
    });
  }

  void _framework(FlutterErrorDetails details) {
    _report(RuntimeStage.flutterError, details.exception, details.stack);
    _priorFlutter?.call(details);
  }

  bool _async(Object error, StackTrace stack) {
    _report(RuntimeStage.uncaughtError, error, stack);
    return _priorAsync?.call(error, stack) ?? false;
  }

  void install() {
    if (_installed) return;
    _installed = true;
    _priorFlutter = FlutterError.onError;
    _priorAsync = PlatformDispatcher.instance.onError;
    FlutterError.onError = _framework;
    PlatformDispatcher.instance.onError = _async;
  }

  void dispose() {
    if (!_installed) return;
    _installed = false;
    if (FlutterError.onError == _framework)
      FlutterError.onError = _priorFlutter;
    if (PlatformDispatcher.instance.onError == _async)
      PlatformDispatcher.instance.onError = _priorAsync;
  }
}
