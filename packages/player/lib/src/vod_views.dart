part of 'media_gateway.dart';

typedef VodView = ({Uri uri, Duration start, Duration end, Duration duration});

/// The TS timestamps of independently encoded sections can restart. A seek
/// across such a boundary may leave the demuxer decoding the entire gap, or
/// past EOF. Start a new local VOD view at that segment instead. Keep all
/// following parts and every later discontinuity intact.
extension VodViews on MediaGateway {
  VodView? viewAt(
    Duration at, {
    required Duration currentOrigin,
    required Duration duration,
  }) {
    final last = _window.previous;
    if (_closed ||
        last == null ||
        !last.track.simple ||
        _multipleVariants ||
        (_timeline.length != last.track.spans.length))
      return null;
    final track = last.track;
    final position = at.inMilliseconds;
    if ((duration.inMilliseconds - track.lengthMs).abs() > 1500) return null;
    final part = track.at(position.clamp(0, track.lengthMs - 1));
    if (part == null || !part.eligible) return null;
    final base = track.at(currentOrigin.inMilliseconds);
    if (base != null && part.group == base.group && part.index >= base.index)
      return null;
    // Decode from one preceding segment for targets very close to a cut.
    // Keyframes can be several seconds apart. Do not straddle an actual splice.
    if (part.index > 0 && position - part.startMs < 2000) {
      final prev = track.spans[part.index - 1];
      if (prev.next == part) return _createView(track, prev);
    }
    return _createView(track, part);
  }

  VodView? _createView(_VodTimeline track, _VodSpan start) {
    if (track.spans.any((span) => !span.eligible)) return null;
    var group = start.group;
    int? boundary;
    final buffer = StringBuffer('#EXTM3U\n#EXT-X-VERSION:3\n')
      ..writeln('#EXT-X-PLAYLIST-TYPE:VOD')
      ..writeln(
        '#EXT-X-TARGETDURATION:${(track.spans.map((s) => s.endMs - s.startMs).reduce(max) / 1000).ceil()}',
      )
      ..writeln('#EXT-X-MEDIA-SEQUENCE:${start.index}');
    for (final span in track.spans.skip(start.index)) {
      if (group != span.group) {
        boundary ??= span.startMs;
        buffer.writeln('#EXT-X-DISCONTINUITY');
        group = span.group;
      }
      final local = _assigned[span.resource];
      if (local == null) return null;
      buffer
        ..writeln(
          '#EXTINF:${((span.endMs - span.startMs) / 1000).toStringAsFixed(3)},',
        )
        ..writeln(local);
    }
    buffer.writeln('#EXT-X-ENDLIST');
    final bytes = utf8.encode(buffer.toString());
    if (bytes.length > 2097152) return null;
    final key = '/$_nonce/view-${++_viewId}.m3u8';
    while (_views.length >= 3) {
      _localLists.remove(_views.removeAt(0));
    }
    _localLists[key] = bytes;
    _views.add(key);
    PublicHttp.mark('vod-view', start.startMs);
    return (
      uri: Uri.http('127.0.0.1:${_server.port}', key),
      start: Duration(milliseconds: start.startMs),
      end: Duration(milliseconds: boundary ?? track.lengthMs),
      duration: Duration(milliseconds: track.lengthMs),
    );
  }
}
