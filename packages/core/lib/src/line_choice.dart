import 'protocol.dart';

/// Both identifiers are necessary. Some sites reuse episode IDs on every
/// line, while others assign an unrelated ID to the same numbered episode.
typedef LineChoice = ({PlayLine line, Episode episode});

final _special = RegExp(
  r'(?:^(?:SP|OVA|OAD|PV|HD|BD|正片|电影)|番外|特別篇|特别篇|预告|花絮|剧场版|劇場版|总集篇|總集篇|\d[.．]\d)',
  caseSensitive: false,
);
final _number = RegExp(
  r'^(?:第\s*)?([0-9]{1,6})(?:\s*[集话話])?(?:\s*(?:完结|完結|[vV]\d+))?$',
);

/// Do not treat opaque episode IDs or list positions as a number.
int? episodeNumber(Episode episode) {
  final text = episode.title.trim();
  if (_special.hasMatch(text)) return null;
  final match = _number.firstMatch(text);
  final parsed = match == null ? null : int.tryParse(match[1]!);
  if (parsed != null && episode.number != null && parsed != episode.number)
    return null;
  final value = episode.number ?? parsed;
  return value != null && value > 0 ? value : null;
}

Episode? matchingEpisode(LineChoice selected, PlayLine other) {
  if (selected.line.id == other.id)
    return other.episodes.where((v) => v.id == selected.episode.id).firstOrNull;
  final number = episodeNumber(selected.episode);
  if (number == null) return null;
  if (selected.line.episodes
          .where((v) => episodeNumber(v) == number)
          .take(2)
          .length !=
      1) return null;
  final candidates =
      other.episodes.where((v) => episodeNumber(v) == number).take(2).toList();
  return candidates.length == 1 ? candidates.single : null;
}

/// A measured startup for this line, independently of aggregate badges.
/// When [sameEpisode] is false the UI must distinguish the previous sample.
final class LineTiming {
  const LineTiming(this.frameMs, {this.sameEpisode = true, this.number});
  final int? frameMs, number;
  final bool sameEpisode;
  bool get available => frameMs != null;
  String get duration {
    final ms = frameMs;
    if (ms == null) return '未出画';
    return '${ms ~/ 1000}.${(ms % 1000).toString().padLeft(3, '0')} 秒';
  }
}

/// Successful tests of this episode take precedence. An earlier measured
/// episode can break a tie between otherwise unmeasured lines of this series.
int compareLineTimings(LineTiming? a, LineTiming? b) {
  int rank(LineTiming? value) => value == null
      ? 2
      : !value.available
          ? 3
          : value.sameEpisode
              ? 0
              : 1;
  final byRank = rank(a) - rank(b);
  if (byRank != 0) return byRank;
  return (a?.frameMs ?? 0).compareTo(b?.frameMs ?? 0);
}

/// Selection and playback use exactly the same checked episode mapping.
/// Equal timings keep the current line, then the original plug-in order.
LineChoice? fastestLine(
    VideoDetail detail, LineChoice selected, Map<String, LineTiming> timings) {
  if (timings.isEmpty) return null;
  LineChoice? best;
  LineTiming? speed;
  for (final line in [
    selected.line,
    ...detail.lines.where((l) => l.id != selected.line.id)
  ]) {
    final row = timings[line.id];
    if (row == null ||
        !row.available ||
        speed != null && compareLineTimings(row, speed) >= 0) continue;
    final episode = matchingEpisode(selected, line);
    if (episode == null) continue;
    best = (line: line, episode: episode);
    speed = row;
  }
  return best;
}

/// Presentation order is not proof that the next item is a continuation.
/// In particular a film, OAD or duplicate number must never be auto-played.
LineChoice? nextNumberedEpisode(LineChoice current) {
  final items = current.line.episodes;
  final index = items.indexOf(current.episode);
  if (index < 0 || index + 1 >= items.length) return null;
  final number = episodeNumber(current.episode);
  if (number == null || episodeNumber(items[index + 1]) != number + 1)
    return null;
  int here = 0, after = 0;
  for (final item in items) {
    final n = episodeNumber(item);
    if (n == number) here++;
    if (n == number + 1) after++;
    if (here > 1 || after > 1) return null;
  }
  return (line: current.line, episode: items[index + 1]);
}
