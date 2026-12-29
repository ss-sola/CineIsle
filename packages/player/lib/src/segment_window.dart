part of 'media_gateway.dart';

/// This exception concerns a superseded request at the previous playhead.
/// It is not a source failure and must never trigger automatic line changes.
final class _SupersededRead implements Exception {
  const _SupersededRead();
}

/// Bound the number of speculative HTTP operations, not just the number of
/// responses. Holding a response does not drain its stream or write a file.
final class _SegmentWindow {
  _SegmentWindow(this.gateway);
  final MediaGateway gateway;
  final _pending = <Resource, _SegmentRead>{};
  final _serving = <_SegmentRead>{};
  final _recent = <Resource>{};
  _VodSpan? previous;
  bool Function()? allowAhead;
  String? _range;
  int _serial = 0, _burst = 0;
  Duration? _expires;
  Timer? _end, _abandon, _prime;
  int _headerMs = 0;
  bool get enabled => allowAhead != null && !gateway._closed;
  bool get _allowed => enabled && gateway._yield == null && allowAhead!();

  void observed(int milliseconds) {
    _headerMs = _headerMs == 0
        ? milliseconds
        : (_headerMs * 2 + milliseconds) ~/ 3;
  }

  void pause() {
    _serial++;
    _end?.cancel();
    _abandon?.cancel();
    _prime?.cancel();
    _burst = 0;
    _expires = null;
    for (final entry in _pending.values) {
      entry.discard();
    }
    _pending.clear();
  }

  void dispose() {
    allowAhead = null;
    pause();
    for (final entry in _serving) {
      entry.discard();
    }
    _serving.clear();
    previous = null;
    _recent.clear();
  }

  /// Run *after* the native seek has been requested. A slow response for a
  /// previous position must not keep the demux thread blocked for seconds.
  void seek(int ms, int fromMs) {
    final current = previous;
    if (!enabled || current == null) return;
    final target = current.track.at(ms);
    if (target == null || !target.eligible || (ms - fromMs).abs() < 8000)
      return;
    final serial = ++_serial;
    _abandon?.cancel();
    _prime?.cancel();
    _expires = gateway._clock.elapsed + const Duration(seconds: 8);
    _burst = 8;
    PublicHttp.mark('seek-part-ms', target.startMs);
    bool distant(_SegmentRead op) {
      final span = gateway._timeline[op.resource];
      return span != null &&
          span.track == target.track &&
          (span.endMs < ms - 7000 || span.startMs > ms + 9000);
    }

    final stale = _serving.where(distant).toList(growable: false);
    _pending.removeWhere((r, op) {
      if (!distant(op)) return false;
      op.discard();
      return true;
    });
    if (stale.isNotEmpty) {
      _abandon = Timer(const Duration(milliseconds: 120), () {
        if (!enabled || serial != _serial) return;
        for (final op in stale) {
          if (_serving.contains(op)) {
            PublicHttp.mark('abandon-old-segment');
            op.discard();
          }
        }
      });
    }
    // Already seen destinations are likely still in the native back buffer.
    if (!_allowed || _recent.contains(target.resource)) return;
    _prime = Timer(const Duration(milliseconds: 55), () {
      if (!enabled || serial != _serial || !_allowed) return;
      _prefetch(target, _range);
    });
  }

  void _remember(_VodSpan part, String? range) {
    previous = part;
    _range = range;
    _recent.remove(part.resource);
    _recent.add(part.resource);
    if (_recent.length > 48) _recent.remove(_recent.first);
  }

  _SegmentRead _start(Resource r, String? range) {
    final token = PublicRequestCancellation();
    return _SegmentRead(
      r,
      range,
      gateway._requestSegment(r, range, token),
      token,
    );
  }

  void _prefetch(_VodSpan span, String? range) {
    final r = span.resource;
    if (_pending.length >= 2 ||
        !span.eligible ||
        _pending.containsKey(r) ||
        gateway._cache.contains(r) ||
        _serving.any((op) => op.resource == r))
      return;
    PublicHttp.mark('reserve-part-ms', span.startMs);
    _pending[r] = _start(r, range);
    _end?.cancel();
    _end = Timer(const Duration(seconds: 8), pause);
  }

  Future<MediaResponse> load(_VodSpan part, String? range) async {
    _remember(part, range);
    final r = part.resource;
    var op = _pending.remove(r);
    if (op != null && op.range != range) {
      op.discard();
      op = null;
    }
    if (op != null) PublicHttp.mark('vod-window-hit', part.startMs);
    op ??= _start(r, range);
    _serving.add(op);
    final seek =
        _burst > 0 && _expires != null && gateway._clock.elapsed < _expires!;
    if (seek) _burst--;
    if (_allowed && (seek || _headerMs >= 240)) {
      final next = part.next;
      if (next != null) {
        _prefetch(next, range);
        if (seek && next.next != null) _prefetch(next.next!, range);
      }
    }
    try {
      return await op.take();
    } finally {
      _serving.remove(op);
    }
  }
}
