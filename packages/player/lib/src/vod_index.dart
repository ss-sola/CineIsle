part of 'media_gateway.dart';

/// One index per validated media playlist. The URLs come from the gateway
/// rewrite pass, never from parsing an unchecked URL a second time.
final class _VodTimeline {
  _VodTimeline._(this.spans, this.lengthMs, this.simple);
  final List<_VodSpan> spans;
  final int lengthMs;
  final bool simple;
  static _VodTimeline? parse(String text, List<Resource> segments) {
    if (segments.isEmpty ||
        segments.length > 16000 ||
        text.contains('#EXT-X-STREAM-INF') ||
        text.contains('#EXT-X-PART') ||
        text.contains('#EXT-X-MAP') ||
        text.contains('#EXT-X-BYTERANGE') ||
        text.contains('#EXT-X-I-FRAMES-ONLY') ||
        text.contains('#EXT-X-PRELOAD-HINT') ||
        text.contains('#EXT-X-GAP'))
      return null;
    final simple =
        !text.contains('#EXT-X-KEY') &&
        !text.contains('#EXT-X-SESSION-KEY') &&
        !text.contains('#EXT-X-START');
    final spans = <_VodSpan>[];
    final seen = <Resource>{};
    double? duration;
    int us = 0, group = 0;
    for (final raw in const LineSplitter().convert(text)) {
      final tag = raw.trim();
      if (tag.isEmpty) continue;
      if (tag.startsWith('#EXTINF:')) {
        if (duration != null) return null;
        duration = double.tryParse(tag.substring(8).split(',').first.trim());
        if (duration == null ||
            !duration.isFinite ||
            duration <= 0 ||
            duration > 600)
          return null;
      } else if (tag == '#EXT-X-DISCONTINUITY') {
        if (spans.isNotEmpty) {
          group++;
          PublicHttp.mark('vod-splice-ms', us ~/ 1000);
        }
      } else if (!tag.startsWith('#')) {
        if (duration == null || spans.length >= segments.length) return null;
        final r = segments[spans.length];
        if (!seen.add(r)) return null;
        final end = us + (duration * 1000000).round();
        if (end ~/ 1000 <= us ~/ 1000) return null;
        spans.add(_VodSpan(r, spans.length, us ~/ 1000, end ~/ 1000, group));
        us = end;
        duration = null;
      }
    }
    if (duration != null || spans.length != segments.length) return null;
    final result = _VodTimeline._(spans, us ~/ 1000, simple);
    for (final part in spans) {
      part.track = result;
    }
    PublicHttp.mark(
      simple ? 'vod-duration' : 'vod-protected-duration',
      result.lengthMs,
    );
    PublicHttp.mark('vod-parts', spans.length);
    return result;
  }

  _VodSpan? at(int ms) {
    if (ms < 0 || ms >= lengthMs) return null;
    int start = 0, end = spans.length;
    while (start < end) {
      final middle = (start + end) ~/ 2;
      if (spans[middle].endMs <= ms) {
        start = middle + 1;
      } else {
        end = middle;
      }
    }
    return spans[start];
  }
}

final class _VodSpan {
  _VodSpan(this.resource, this.index, this.startMs, this.endMs, this.group);
  late final _VodTimeline track;
  final Resource resource;
  final int index, startMs, endMs, group;
  bool get eligible =>
      track.simple &&
      endMs - startMs <= 10000 &&
      resource.uri.path.toLowerCase().endsWith('.ts');
  _VodSpan? get next {
    if (!eligible || index + 1 >= track.spans.length) return null;
    final other = track.spans[index + 1];
    if (other.group != group ||
        !other.eligible ||
        other.resource.uri.origin != resource.uri.origin)
      return null;
    return other;
  }
}
