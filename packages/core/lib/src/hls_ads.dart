import 'dart:convert';

/// A local edit of a completed HLS media playlist. No URLs are persisted.
/// The decoder, prefetch window, seeks and download planner all read [text].
final class HlsAdEdit {
  const HlsAdEdit._(this.text, this.removedParts, this.removed, this._sourceUs,
      this._cuts, this.kept);
  final String text;
  final int removedParts;

  /// The validated original part number and the remaining discontinuity
  /// immediately before each part, in the same order as the edited text.
  final List<({int index, bool discontinuity})> kept;
  final Duration removed;
  final int _sourceUs;
  final List<(int, int)> _cuts;

  /// Convert a saved offset only if the old duration matches the *other*
  /// timeline. A bookmark inside an insert resumes at the returning content.
  Duration resumeAt(Duration saved, Duration oldDuration,
      {required bool skipAds}) {
    if (saved <= Duration.zero || saved >= oldDuration) return saved;
    final cleanUs = _sourceUs - removed.inMicroseconds;
    final oldUs = oldDuration.inMicroseconds;
    final from = skipAds ? _sourceUs : cleanUs;
    final to = skipAds ? cleanUs : _sourceUs;
    final difference = (from - oldUs).abs();
    if (difference > 750000 || difference >= (to - oldUs).abs()) return saved;
    final at = saved.inMicroseconds;
    var offset = at;
    for (final (start, end) in _cuts) {
      if (skipAds) {
        if (at <= start) break;
        offset -= (at - start).clamp(0, end - start).toInt();
      } else {
        if (offset < start) break;
        offset += end - start;
      }
    }
    return Duration(microseconds: offset.clamp(0, to).toInt());
  }
}

typedef _Part = ({String path, int us});
typedef _Serial = ({String dir, String stem, int number});

final _suffix = RegExp(r'(\d{1,6})\.ts$', caseSensitive: false);
final _unsafe = RegExp(r'[\x00-\x20\x7f"\\]');

Uri? _address(Uri base, String ref) {
  if (ref.length > 8192 || _unsafe.hasMatch(ref) || ref.contains(r'{$')) {
    return null;
  }
  final Uri uri;
  try {
    uri = base.resolve(ref);
  } on FormatException {
    return null;
  }
  if (!uri.isScheme('https') ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) return null;
  return uri;
}

// Compare the stable path only. Signatures in the query string rotate.
_Serial? _serial(Uri base, _Part part) {
  final uri = _address(base, part.path);
  if (uri == null) return null;
  final path = uri.path;
  final match = _suffix.firstMatch(path);
  if (match == null) return null;
  final slash = path.lastIndexOf('/') + 1;
  return (
    dir: uri.origin + path.substring(0, slash),
    stem: path.substring(slash, match.start),
    number: int.parse(match[1]!),
  );
}

bool _follows(_Serial a, _Serial b) =>
    a.dir == b.dir && a.stem == b.stem && a.number + 1 == b.number;

/// A discontinuity alone can mean a codec change or a normal timestamp reset.
/// Require two sequential main segments on BOTH sides of a separate, short
/// sequence. The first returning main part must directly follow the last one.
bool _insert(List<_Part> parts, int start, int end, Uri base) {
  if (start < 2 ||
      end + 1 >= parts.length ||
      end <= start ||
      end - start > 48) {
    return false;
  }
  final a = _serial(base, parts[start - 2]);
  final b = _serial(base, parts[start - 1]);
  final c = _serial(base, parts[end]);
  final d = _serial(base, parts[end + 1]);
  if (a == null ||
      b == null ||
      c == null ||
      d == null ||
      !_follows(a, b) ||
      !_follows(b, c) ||
      !_follows(c, d)) return false;
  _Serial? last;
  var length = 0;
  for (var i = start; i < end; i++) {
    length += parts[i].us;
    if (length > 90000000) return false;
    final current = _serial(base, parts[i]);
    if (current == null || current.dir == b.dir) return false;
    if (last == null) {
      if (current.number % 1000 > 1) return false;
    } else if (!_follows(last, current)) {
      return false;
    }
    last = current;
  }
  return true;
}

/// Some sites use opaque segment names and ordinary discontinuities every
/// few seconds. Only remove an identical ordered block when it interrupts
/// the same main track at two distinct interior positions. A matching copy
/// at the start/end may then be discarded as well.
void _repeatedInserts(
    List<_Part> parts, List<int> cuts, Uri base, Set<int> drop) {
  if (cuts.length < 4) return;
  final boundaries = [
    if (cuts.first != 0) 0,
    ...cuts,
    if (cuts.last != parts.length) parts.length
  ];
  final matches = <String, List<(int, int)>>{};
  String? directory(int i) {
    final uri = _address(base, parts[i].path);
    if (uri == null || !uri.path.toLowerCase().endsWith('.ts')) return null;
    return uri.origin + uri.path.substring(0, uri.path.lastIndexOf('/') + 1);
  }

  for (var n = 1; n < boundaries.length; n++) {
    final a = boundaries[n - 1], b = boundaries[n];
    if (b - a < 3 || b - a > 32) continue;
    if (a != 0 && a < 2 || b < parts.length && b + 1 == parts.length) continue;
    final before = a > 0 ? directory(a - 1) : null;
    final after = b < parts.length ? directory(b) : null;
    final main = before ?? after;
    if (main == null ||
        a > 0 && (before != main || directory(a - 2) != main) ||
        b < parts.length && (after != main || directory(b + 1) != main))
      continue;
    final foreign = directory(a);
    if (foreign == null || main == foreign) continue;
    final files = <String>{};
    final signature = StringBuffer('$main\n');
    var length = 0;
    for (int i = a; i < b; i++) {
      length += parts[i].us;
      if (length > 60000000 || drop.contains(i)) break;
      final uri = _address(base, parts[i].path);
      if (uri == null || !uri.path.toLowerCase().endsWith('.ts')) break;
      final path = uri.origin + uri.path;
      if (!path.startsWith(foreign) || !files.add(path)) break;
      signature.writeln('$path\u0000${parts[i].us}');
    }
    if (length < 5000000 || files.length != b - a) continue;
    (matches[signature.toString()] ??= []).add((a, b));
  }
  for (final copies in matches.values) {
    if (copies.where((c) => c.$1 > 0 && c.$2 < parts.length).length < 2)
      continue;
    for (final (a, b) in copies) {
      for (var i = a; i < b; i++) {
        drop.add(i);
      }
    }
  }
}

/// No network requests or decoding. Accept simple, complete, single-track
/// media lists only. An uncertain, incomplete or unsupported list stays intact.
/// All retained addresses still go through the host's normal validation.
HlsAdEdit? filterHlsAds(String text, Uri base) {
  const gap = '#EXT-X-DISCONTINUITY';
  const cueOut = '#EXT-X-CUE-OUT';
  const cueIn = '#EXT-X-CUE-IN';
  if (text.length > 2097152 ||
      (!text.contains(gap) && !text.contains(cueOut)) ||
      !text.contains('#EXT-X-ENDLIST') ||
      text.contains('\x00')) return null;
  final lines = const LineSplitter().convert(text);
  if (lines.isEmpty || lines.first.trim() != '#EXTM3U' || lines.length > 100000)
    return null;
  final parts = <_Part>[];
  final cuts = <int>[];
  final cues = <(int, int)>[];
  int? us, start;
  var ended = false;
  var totalUs = 0;
  for (final raw in lines.skip(1)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#') && !line.startsWith('#EXT'))
      continue;
    if (ended) return null;
    if (line.startsWith('#EXTINF:')) {
      if (us != null) return null;
      final seconds =
          double.tryParse(line.substring(8).split(',').first.trim());
      if (seconds == null || !seconds.isFinite || seconds <= 0 || seconds > 600)
        return null;
      us = (seconds * 1000000).round();
      if (us <= 0) return null;
    } else if (!line.startsWith('#')) {
      if (us == null || parts.length >= 16000) return null;
      parts.add((path: line, us: us));
      totalUs += us;
      us = null;
    } else if (us != null) {
      return null;
    } else if (line == gap) {
      if (cuts.isNotEmpty && cuts.last == parts.length) return null;
      cuts.add(parts.length);
    } else if (line == cueOut || line.startsWith('$cueOut:')) {
      if (start != null) return null;
      start = parts.length;
    } else if (line.startsWith('$cueOut-CONT:')) {
      if (start == null) return null;
    } else if (line == cueIn || line.startsWith('$cueIn:')) {
      if (start == null || start == parts.length) return null;
      cues.add((start, parts.length));
      start = null;
    } else if (line == '#EXT-X-ENDLIST') {
      ended = true;
    } else if (!(line.startsWith('#EXT-X-VERSION:') ||
        line.startsWith('#EXT-X-TARGETDURATION:') ||
        line.startsWith('#EXT-X-MEDIA-SEQUENCE:') ||
        line == '#EXT-X-INDEPENDENT-SEGMENTS' ||
        line == '#EXT-X-PLAYLIST-TYPE:VOD')) {
      // Includes keys, init maps, byte ranges, alternate renditions, live
      // updates and external timelines. Never edit these independently.
      return null;
    }
  }
  if (!ended || us != null || start != null || parts.isEmpty) return null;
  final drop = <int>{};
  final retainBoundary = <int>{};
  for (final (first, limit) in cues) {
    var length = 0;
    for (int i = first; i < limit; i++) {
      if (_address(base, parts[i].path) == null) return null;
      length += parts[i].us;
      drop.add(i);
    }
    if (length > 180000000) return null;
    // A signalled break may separate two independent media timelines.
    if (first > 0 &&
        limit < parts.length &&
        !_insert(parts, first, limit, base)) {
      retainBoundary.add(limit);
    }
  }
  for (var n = 1; n < cuts.length; n++) {
    final first = cuts[n - 1], limit = cuts[n];
    if (_insert(parts, first, limit, base)) {
      for (var i = first; i < limit; i++) {
        drop.add(i);
      }
    }
  }
  _repeatedInserts(parts, cuts, base, drop);
  if (drop.isEmpty || drop.length == parts.length) return null;
  final removedUs = drop.fold<int>(0, (sum, i) => sum + parts[i].us);
  if (removedUs * 2 >= totalUs) return null;

  final removedRanges = <(int, int)>[];
  var clock = 0;
  for (var i = 0; i < parts.length; i++) {
    final startUs = clock;
    clock += parts[i].us;
    if (!drop.contains(i)) continue;
    while (drop.contains(i + 1)) {
      clock += parts[++i].us;
    }
    removedRanges.add((startUs, clock));
  }

  final out = StringBuffer();
  final kept = <({int index, bool discontinuity})>[];
  var boundary = false;
  var index = 0;
  for (final raw in lines) {
    final line = raw.trim();
    if (line == gap) {
      if (!retainBoundary.contains(index) &&
          (drop.contains(index) || drop.contains(index - 1))) continue;
      boundary = true;
    } else if (line.startsWith(cueOut) || line.startsWith(cueIn)) {
      continue;
    } else if (line.startsWith('#EXTINF:')) {
      if (drop.contains(index)) continue;
    } else if (line.isNotEmpty && !line.startsWith('#')) {
      final sourceIndex = index++;
      if (drop.contains(sourceIndex)) continue;
      kept.add((index: sourceIndex, discontinuity: boundary));
      boundary = false;
    }
    out.writeln(raw);
  }
  return HlsAdEdit._(
      out.toString(),
      drop.length,
      Duration(microseconds: removedUs),
      totalUs,
      removedRanges,
      List.unmodifiable(kept));
}
