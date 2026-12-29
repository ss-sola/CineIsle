part of 'session.dart';

/// A stale timeout must never replace a video after a seek, a user pause,
/// a successful recovery, or switching the application to the background.
final class _ProgressWatch {
  _ProgressWatch(this.s);
  final PlaybackSession s;
  Timer? _timer;
  Duration? _at;
  _PlaybackItem? _owner;
  Stopwatch? elapsed;

  bool get _enabled =>
      s._automatic &&
      !s._closed &&
      !s.loading &&
      s.remote &&
      s.buffering &&
      !s.completed &&
      !s._testing &&
      !s._background &&
      !s._userPaused &&
      !s._scrubbing &&
      s.error == null &&
      s._active?.backend.failure == null;

  void stop() {
    _timer?.cancel();
    _timer = null;
    _owner = null;
    _at = null;
    elapsed = null;
  }

  void sync() {
    if (!_enabled) {
      stop();
      return;
    }
    if (s._active == _owner && _at == s.position) return;
    stop();
    _owner = s._active;
    _at = s.position;
    elapsed = Stopwatch()..start();
    _timer = Timer(const Duration(milliseconds: slowFirstFrameMs + 1), () {
      _timer = null;
      if (!_enabled || s._active != _owner || _at != s.position) return;
      final current = _owner!;
      if (!s._canSwitch(current.networkError ?? 'TIMEOUT')) return;
      final rest = s._routes(current.choice, skip: current.visited);
      if (rest.isEmpty) return;
      PublicHttp.mark('buffer-stalled', elapsed?.elapsedMilliseconds);
      s._replaceStalled(current, rest, automatic: true);
    });
  }
}
