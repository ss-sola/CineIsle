part of 'session.dart';

/// Each seek belongs to one player and one gesture. Keep the requested
/// position on screen while the decoder is waiting. An optimistic position
/// event cannot checkpoint progress or finish the episode.
final class _SeekState {
  _SeekState(this.session, this.owner, this.target);
  final PlaybackSession session;
  final _PlaybackItem owner;
  final Duration target;
  final clock = Stopwatch()..start();
  Timer? _poll, _deadline;
  bool _checking = false, show = false, _refined = false;
  Duration? _advancedFrom;
  bool get live =>
      session._seek == this &&
      !session._closed &&
      !session._background &&
      !session._testing &&
      !session.loading &&
      owner == session._active;

  void arm() {
    _deadline = Timer(
      const Duration(milliseconds: slowFirstFrameMs + 1),
      expire,
    );
  }

  void close() {
    _deadline?.cancel();
    _poll?.cancel();
    clock.stop();
  }

  void expire() {
    if (!live) return;
    if (session._userPaused || session._draggingTimeline) {
      _deadline = Timer(const Duration(seconds: 2), expire);
      return;
    }
    final rest = session._routes(owner.choice, skip: owner.visited);
    PublicHttp.mark('seek-stalled', clock.elapsedMilliseconds);
    if (session._automatic &&
        rest.isNotEmpty &&
        session._canSwitch(owner.networkError ?? 'TIMEOUT')) {
      session._replaceStalled(owner, rest, automatic: true);
    } else {
      session._failSeek(this, owner.networkError ?? 'TIMEOUT');
    }
  }

  Future<void> observe() async {
    if (!live) return;
    await inspect();
    if (!live) return;
    _poll = Timer.periodic(
      const Duration(milliseconds: 85),
      (_) => unawaited(inspect()),
    );
  }

  Future<void> inspect() async {
    if (!live || _checking || session._draggingTimeline) return;
    final b = owner.backend;
    if (!show && clock.elapsedMilliseconds >= 320) {
      show = true;
      session._update();
    }
    if (!live || b.failure != null) return;
    final ended =
        b.completed &&
        b.duration > Duration.zero &&
        (b.duration - target).inMilliseconds.abs() <= 800;
    if (ended) {
      session._settled(this);
      return;
    }
    if (b.buffering || b.completed) return;
    if (!b.hasPresentationClock) {
      if ((b.position - target).inMilliseconds.abs() > 1750) return;
      // Synchronous local/test backends explicitly acknowledge the move.
      session._settled(this);
      return;
    }
    _checking = true;
    try {
      final stamp = await b.presentedPosition();
      if (!live ||
          stamp == null ||
          b.buffering ||
          b.failure != null ||
          b.completed ||
          session._draggingTimeline)
        return;
      if ((b.position - stamp).inMilliseconds.abs() > 1000) return;
      final drift = (stamp - target).inMilliseconds;
      if (drift.abs() <= 2000) {
        session._settled(this);
        return;
      }
      if (b is! MediaKitBackend ||
          drift.abs() > 8500 ||
          clock.elapsedMilliseconds < 300)
        return;
      // Never call a clock which is advancing from a late keyframe stalled.
      // Try one precise move using the newly populated native back buffer.
      if (!_refined) {
        _refined = true;
        PublicHttp.mark('seek-refine', drift);
        await b.seek(target);
        return;
      }
      _advancedFrom ??= stamp;
      if ((stamp - _advancedFrom!).inMilliseconds >= 350 ||
          session._userPaused) {
        PublicHttp.mark('seek-near-keyframe', drift);
        session._announce('已定位到邻近关键帧');
        session._settled(this);
      }
    } catch (_) {
      if (live) session._recover(owner, 'MEDIA_UNPLAYABLE');
    } finally {
      _checking = false;
    }
  }
}
