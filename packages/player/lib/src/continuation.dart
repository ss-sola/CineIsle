part of 'session.dart';

/// Owns one cancellable countdown and at most one metadata-only reservation.
/// Playback near the end can prepare a public address. Only the post-roll
/// countdown may also warm validated HLS lists, never a video segment.
final class _Continuation {
  _Continuation(this.s);
  final PlaybackSession s;
  LineChoice? successor, _prepared;
  bool _dismissed = false;
  int? seconds;
  Timer? _timer;
  _NextIndex? _index;
  _NextIndex? takeIndex(LineChoice selected) {
    if (_index?.choice != selected) return null;
    final result = _index;
    _index = null;
    return result;
  }

  void _discardIndex() {
    _index?.discard();
    _index = null;
  }

  Duration? _stableFrom;

  void bind(LineChoice current) {
    reset();
    successor = nextNumberedEpisode(current);
    _dismissed = false;
  }

  void reset({LineChoice? consume, bool dismiss = false}) {
    if (_index?.choice != consume) _discardIndex();
    _timer?.cancel();
    _timer = null;
    seconds = null;
    _stableFrom = null;
    if (dismiss) _dismissed = true;
    if (_prepared != null && _prepared != consume)
      s.request.cancelPreparation?.call();
    _prepared = null;
  }

  bool get _allowed =>
      s.autoNext &&
      !s.request.probe &&
      !s.request.preview &&
      !s._closed &&
      !s._testing &&
      !s._background &&
      !s.loading &&
      s.ready &&
      !s._userPaused &&
      !s._scrubbing &&
      s.error == null &&
      successor != null &&
      s._active?.backend.failure == null;

  void _prepare() {
    if (_prepared != null ||
        !s.remote ||
        s.request.prepareNext == null ||
        !s._unmetered)
      return;
    final target = s._preferred(successor!);
    _prepared = target;
    PublicHttp.mark('prepare-next');
    s.request.prepareNext!(target.line, target.episode);
  }

  void sync() {
    if (!_allowed) {
      reset();
      return;
    }
    if (s.completed) {
      if (_index != null && !s._unmetered) _discardIndex();
      if (s._choosing) {
        _discardIndex();
        _timer?.cancel();
        _timer = null;
        seconds = null;
        return;
      }
      if (_dismissed || _timer != null) return;
      // A seek to the final keyframe may skip the stable playback window.
      // Once the item has ended the countdown is safe for a metadata request.
      _prepare();
      final next = _prepared;
      if (next != null &&
          s.request.preparedMedia != null &&
          s._unmetered &&
          s.remote) {
        final index = _index = _NextIndex(next);
        unawaited(index.prepare(s));
      }
      seconds = 5;
      _timer = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!_allowed || !s.completed || _dismissed) {
          reset();
          s._update();
          return;
        }
        if (seconds! > 1) {
          seconds = seconds! - 1;
          s._update();
          return;
        }
        final next = s._preferred(successor!);
        reset(consume: next, dismiss: true);
        PublicHttp.mark('advance-auto');
        unawaited(s._select(next, Duration.zero, automatic: true));
      });
      return;
    }
    if (seconds != null) reset();
    if (_dismissed ||
        s.buffering ||
        !s.remote ||
        s.request.prepareNext == null ||
        !s._unmetered ||
        s.duration <= Duration.zero) {
      reset();
      return;
    }
    if (!s.playing) return;
    final position = s.position;
    _stableFrom ??= position;
    if (position < _stableFrom!) _stableFrom = position;
    final remaining = (s.duration - position).inMilliseconds;
    if (remaining <= 0) return;
    if (remaining > 12000 * s.rate) {
      if (_prepared != null) reset();
      return;
    }
    if (_prepared != null ||
        (position - _stableFrom!).inMilliseconds < 1500 * s.rate)
      return;
    _prepare();
  }
}
