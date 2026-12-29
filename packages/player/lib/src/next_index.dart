part of 'session.dart';

/// A one-shot gateway for one next episode or fallback. Its server is bound
/// to loopback but no URL is exposed to the decoder until claim(). Failure
/// and cancellation are quiet and never affect the outgoing picture.
final class _NextIndex {
  _NextIndex(this.choice, {this.alternative = false});
  final bool alternative;
  final LineChoice choice;
  MediaGateway? _gateway;
  MediaTarget? _media;
  void Function(String)? _onFailure;
  bool _disposed = false, _ready = false;
  Timer? _expiry;

  Future<void> prepare(PlaybackSession session) async {
    final request = session.request;
    final resolve = request.preparedMedia;
    if (resolve == null || request.source == null) return;
    _expiry = Timer(const Duration(seconds: 9), discard);
    try {
      final target = await resolve(choice.line, choice.episode);
      if (_disposed ||
          session._closed ||
          !session._unmetered ||
          target == null ||
          target.type != 'hls')
        return;
      final gateway = await MediaGateway.open(
        request.source!.manifest,
        fetch: session._mediaFetch,
        skipAds: request.preferences.skipAds,
        builtIn: request.builtIn,
        segmentOrigins: request.segmentOrigins,
        replicaFor: request.replicaFor,
        onFailure: (code) => _onFailure?.call(code),
      );
      if (_disposed || session._closed || !session._unmetered) {
        await gateway.close();
        return;
      }
      _gateway = gateway;
      _media = target;
      if (alternative) PublicHttp.mark('backup-index-start');
      _ready = await gateway.prepareVodIndex(target);
    } catch (_) {
      // A speculative request cannot grant playback or block a normal open.
    } finally {
      if (!_ready && _gateway?.preparedRefusal != true) discard();
    }
  }

  MediaGateway? claim(MediaTarget media, void Function(String) onFailure) {
    // The decoder can join an in-flight playlist. Do not abandon a nearly
    // finished response and start the same network operation from scratch.
    if (_gateway == null ||
        _disposed ||
        !identical(_media, media) ||
        media.isExpired(margin: const Duration(seconds: 5))) {
      discard();
      return null;
    }
    final gateway = _gateway;
    _gateway = null;
    _onFailure = onFailure;
    _media = null;
    _disposed = true;
    _expiry?.cancel();
    if (alternative) PublicHttp.mark('backup-index-transfer');
    PublicHttp.mark(
      _ready
          ? 'next-index-hit'
          : gateway!.preparedRefusal
          ? 'next-index-refused'
          : 'next-index-joined',
    );
    return gateway;
  }

  void discard() {
    if (_disposed) return;
    _disposed = true;
    _expiry?.cancel();
    _media = null;
    final pending = _gateway;
    _gateway = null;
    if (pending != null) unawaited(pending.close());
  }
}
