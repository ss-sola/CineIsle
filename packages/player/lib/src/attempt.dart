import 'package:flutter/foundation.dart';

import 'package:cineisle_core/cineisle_core.dart';

import 'request.dart';

/// Uses one monotonic timer per logical selection, even on a refreshed URL.
final class ViewingAttempt {
  ViewingAttempt(
    this.request,
    this.warm, {
    Stopwatch? timer,
    String? lineId,
    this.userInitiated = true,
  }) : lineId = lineId ?? request.lineId,
       clock = timer ?? (Stopwatch()..start()),
       id = '${DateTime.now().microsecondsSinceEpoch}-${_serial++}';

  static int _serial = 0;
  final String id, lineId;
  final PlayerRequest request;
  final bool warm, userInitiated;
  final Stopwatch clock;
  int? firstFrameMs;
  int _tick = 0, _watch = 0, _stall = 0;
  bool _watching = false, _buffering = false, _reported = false;
  bool excluded = false;
  // Cached bytes are not representative of a source's network speed. This
  // only affects telemetry, never online recovery or alternate line choices.
  bool usedDownload = false;

  void firstFrame() {
    firstFrameMs = clock.elapsedMilliseconds;
    _tick = firstFrameMs!;
  }

  void change({required bool active, required bool buffering}) {
    if (firstFrameMs == null || _reported) return;
    final now = clock.elapsedMilliseconds;
    if (_watching) {
      _watch += now - _tick;
      if (_buffering) _stall += now - _tick;
    }
    _tick = now;
    _watching = active;
    _buffering = buffering;
  }

  void finish({String? error}) {
    final source = request.source;
    if (_reported ||
        excluded ||
        usedDownload ||
        !userInitiated ||
        request.preview ||
        request.probe ||
        source == null ||
        request.onAttempt == null)
      return;
    String? outcome;
    if (error != null) {
      outcome = switch (error) {
        'TIMEOUT' => 'timeout',
        'UNAVAILABLE' => 'network_error',
        'MEDIA_UNPLAYABLE' || 'UNSUPPORTED_MEDIA' => 'decode_error',
        'NO_MEDIA' || 'INVALID_RESPONSE' || 'PAGE_CHANGED' => 'resolve_error',
        _ => null,
      };
    } else if (firstFrameMs != null) {
      outcome = 'played';
    }
    if (outcome == null) return;
    change(active: false, buffering: false);
    _reported = true;
    final SourceManifest manifest = source.manifest;
    request.onAttempt!({
      'sourceId': request.sourceId ?? manifest.id,
      'version': manifest.version,
      'network': request.network,
      'quality': request.quality,
      'platform': defaultTargetPlatform.name,
      'startMode': warm ? 'warm' : 'cold',
      'lineId': lineId,
      'at': DateTime.now().millisecondsSinceEpoch,
      'attemptId': id,
      'origin': 'host',
      'kind': 'media',
      'userInitiated': true,
      'outcome': outcome,
      'framePresented': firstFrameMs != null,
      if (firstFrameMs != null) ...{
        'firstFrameMs': firstFrameMs,
        'slowFirstFrame': isSlowFirstFrame(firstFrameMs!),
      },
      'watchMs': _watch,
      'stallMs': _stall,
    });
  }
}
