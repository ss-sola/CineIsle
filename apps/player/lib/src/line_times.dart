import 'package:cineisle_core/cineisle_core.dart';

typedef _TimeKey = ({
  String source,
  String version,
  String network,
  String video,
  String line,
  String episode,
  int? number,
});
typedef _Reading = ({int at, int? frame});

/// A short-lived local record of explicit, successful or failed line tests.
/// Never store addresses, captions, cookies, search terms or viewing points.
final class LineTimes {
  LineTimes({DateTime Function()? now}) : _now = now ?? DateTime.now;
  static const setting = 'line-tests-v1';
  static const limit = 256;
  final DateTime Function() _now;
  final _records = <_TimeKey, _Reading>{};

  void _expire() {
    final now = _now().millisecondsSinceEpoch;
    _records.removeWhere(
      (_, v) =>
          v.at > now ||
          now - v.at >=
              (v.frame == null
                      ? const Duration(minutes: 10)
                      : const Duration(hours: 24))
                  .inMilliseconds,
    );
    while (_records.length > limit) {
      _records.remove(_records.keys.first);
    }
  }

  void load(Object? saved) {
    _records.clear();
    if (saved is! List) return;
    for (final raw in saved.skip(
      saved.length > limit ? saved.length - limit : 0,
    )) {
      if (raw is! Map) continue;
      final ids = [
        for (final k in [
          'source',
          'version',
          'network',
          'video',
          'line',
          'episode',
        ])
          raw[k],
      ];
      if (!ids.every(isSafeCatalogId)) continue;
      final frame = raw['ms'], at = raw['at'], n = raw['n'];
      if (at is! int ||
          !raw.containsKey('ms') ||
          (frame != null && (frame is! int || frame < 0 || frame > 30000)) ||
          (n != null && (n is! int || n <= 0)))
        continue;
      final key = (
        source: ids[0] as String,
        version: ids[1] as String,
        network: ids[2] as String,
        video: ids[3] as String,
        line: ids[4] as String,
        episode: ids[5] as String,
        number: n as int?,
      );
      if (key.network.startsWith('unknown')) continue;
      _records[key] = (at: at, frame: frame as int?);
    }
    _expire();
  }

  List<Map<String, dynamic>> snapshot() {
    _expire();
    return [
      for (final e in _records.entries)
        if (!e.key.network.startsWith('unknown'))
          {
            'source': e.key.source,
            'version': e.key.version,
            'network': e.key.network,
            'video': e.key.video,
            'line': e.key.line,
            'episode': e.key.episode,
            'n': e.key.number,
            'at': e.value.at,
            'ms': e.value.frame,
          },
    ];
  }

  void forget(String source) =>
      _records.removeWhere((k, _) => k.source == source);

  /// A failed real playback must not keep winning on a stale measurement.
  /// Do not create a measurement for a line the user has never tested.
  bool invalidate(
    SourceManifest manifest,
    String network,
    VideoDetail detail,
    LineChoice failed,
  ) {
    final before = _records.length;
    _records.removeWhere(
      (key, reading) =>
          key.source == manifest.id &&
          key.version == manifest.version &&
          key.network == network &&
          key.video == detail.id &&
          key.line == failed.line.id &&
          reading.frame != null,
    );
    return before != _records.length;
  }

  void record(
    SourceManifest manifest,
    String network,
    VideoDetail detail,
    LineChoice choice,
    int? ms,
  ) {
    if (ms != null && (ms < 0 || ms > 30000)) return;
    if (detail.pluginId != null && detail.pluginId != manifest.id) return;
    if (![
      manifest.id,
      manifest.version,
      network,
      detail.id,
      choice.line.id,
      choice.episode.id,
    ].every(isSafeCatalogId))
      return;
    final key = (
      source: manifest.id,
      version: manifest.version,
      network: network,
      video: detail.id,
      line: choice.line.id,
      episode: choice.episode.id,
      number: episodeNumber(choice.episode),
    );
    _records.remove(key);
    _records[key] = (at: _now().millisecondsSinceEpoch, frame: ms);
    _expire();
  }

  Map<String, LineTiming> values(
    SourceManifest manifest,
    String network,
    VideoDetail detail,
    LineChoice selected,
  ) {
    _expire();
    final result = <String, LineTiming>{};
    final recent = <String, LineTiming>{};
    final candidates = <String, Episode?>{};
    for (final e in _records.entries) {
      final k = e.key;
      if (k.source != manifest.id ||
          k.version != manifest.version ||
          k.network != network ||
          k.video != detail.id)
        continue;
      final match = candidates.putIfAbsent(k.line, () {
        final line = detail.lines.where((l) => l.id == k.line).firstOrNull;
        return line == null ? null : matchingEpisode(selected, line);
      });
      if (match == null) continue;
      final number = episodeNumber(match);
      if (match.id == k.episode && number == k.number) {
        result[k.line] = LineTiming(e.value.frame, number: number);
      } else if (number != null &&
          k.number != null &&
          number != k.number &&
          e.value.frame != null) {
        // A prior measured episode is a fallback only on the same series
        // and only if the original episode still exists on this line.
        final original = detail.lines.firstWhere((v) => v.id == k.line);
        if (original.episodes.any(
          (ep) => ep.id == k.episode && episodeNumber(ep) == k.number,
        )) {
          recent[k.line] = LineTiming(
            e.value.frame,
            sameEpisode: false,
            number: k.number,
          );
        }
      }
    }
    return {...recent, ...result};
  }
}
