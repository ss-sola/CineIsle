import 'protocol.dart';

/// Groups by source order. IDs are opaque and must never be used as ordinals.
final class EpisodeRanges {
  EpisodeRanges(this.episodes);
  final List<Episode> episodes;
  static const size = 30;

  bool get enabled => episodes.length > 40;
  int get count => enabled ? (episodes.length + size - 1) ~/ size : 1;
  int start(int group) => group * size;
  int end(int group) => enabled
      ? (start(group) + size).clamp(0, episodes.length)
      : episodes.length;
  int groupOf(int index) => enabled ? (index ~/ size).clamp(0, count - 1) : 0;

  /// Only describe a range as episode numbers if the plugin supplied an
  /// unbroken sequence. Extras, gaps and specials use list positions.
  String label(int group) {
    if (episodes.isEmpty) return '';
    final from = start(group);
    final to = end(group);
    final number = episodes[from].number;
    if (number != null) {
      var sequential = true;
      for (int i = from + 1; i < to; ++i) {
        if (episodes[i].number != number + i - from) {
          sequential = false;
          break;
        }
      }
      if (sequential) {
        return to == from + 1
            ? '第 $number 集'
            : '$number–${number + to - from - 1} 集';
      }
    }
    return to == from + 1 ? '第 $to 项' : '${from + 1}–$to 项';
  }
}
