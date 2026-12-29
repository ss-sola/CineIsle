import 'package:cineisle_core/cineisle_core.dart';

export 'package:cineisle_core/cineisle_core.dart'
    show LineChoice, episodeNumber, matchingEpisode, LineTiming, fastestLine;

/// Only candidates in this title's detail document participate. A selected
/// line always goes first. Preserve plugin order on ties and on missing data.
List<LineChoice> playbackChoices(
  VideoDetail detail,
  LineChoice selected, {
  SpeedBadge? Function(String)? rating,
  Map<String, LineTiming> timings = const {},
  Set<String> exclude = const {},
}) {
  final eligible = <LineChoice>[];
  for (final line in detail.lines) {
    if (line.id == selected.line.id || exclude.contains(line.id)) continue;
    final episode = matchingEpisode(selected, line);
    if (episode != null) eligible.add((line: line, episode: episode));
  }
  if ((rating != null || timings.isNotEmpty) && eligible.length > 1) {
    final scores = {
      for (final c in eligible) c.line.id: rating?.call(c.line.id),
    };
    final order = {for (final (i, c) in eligible.indexed) c.line.id: i};
    int tier(SpeedBadge? s) => s == null
        ? 1
        : (s.failure >= .15 || s.stall >= .05 || isSlowFirstFrame(s.p95)
              ? 2
              : 0);
    eligible.sort((a, b) {
      final measured = compareLineTimings(
        timings[a.line.id],
        timings[b.line.id],
      );
      if (measured != 0) return measured;
      final x = scores[a.line.id], y = scores[b.line.id];
      final diff = tier(x) - tier(y);
      if (diff != 0) return diff;
      if (x != null && y != null) {
        for (final cmp in [
          x.failure.compareTo(y.failure),
          x.stall.compareTo(y.stall),
          x.p95.compareTo(y.p95),
        ]) {
          if (cmp != 0) return cmp;
        }
      }
      return order[a.line.id]!.compareTo(order[b.line.id]!);
    });
  }
  return [if (!exclude.contains(selected.line.id)) selected, ...eligible];
}
