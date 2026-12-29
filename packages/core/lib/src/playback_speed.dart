/// A frame exactly at the boundary is still within the requested budget.
const slowFirstFrameMs = 15000;
bool isSlowFirstFrame(num elapsedMs) => elapsedMs > slowFirstFrameMs;

/// Mirrors sdk/javascript/playback-speed.mjs. Only the host records samples.
/// Unknown or inadequate evidence returns null. Never draw a placeholder.
final class SpeedBadge {
  const SpeedBadge({
    required this.label,
    required this.score,
    required this.p50,
    required this.p95,
    required this.stall,
    required this.failure,
    required this.count,
  });
  final String label;
  final int score, count;
  final num p50, p95;
  final double stall, failure;

  Map<String, dynamic> toJson() => {
        'label': label,
        'score': score,
        'p50': p50,
        'p95': p95,
        'stall': stall,
        'failure': failure,
        'count': count,
      };
}

typedef _Event = Map<String, dynamic>;
const _bucket = [
  'sourceId',
  'version',
  'network',
  'platform',
  'quality',
  'startMode',
];
const _day = 86400000;
const _failures = {'timeout', 'decode_error', 'network_error', 'resolve_error'};

bool _present(dynamic s) => s is String && s.trim().isNotEmpty;
bool _validNumber(dynamic v) => v is num && v.isFinite && v >= 0;
bool _eligible(_Event record, int now) {
  if (!_present(record['lineId']) ||
      !_present(record['attemptId']) ||
      !_validNumber(record['at']) ||
      record['at'] > now ||
      now - record['at'] > 7 * _day ||
      record['origin'] != 'host' ||
      record['userInitiated'] != true ||
      record['kind'] != 'media') return false;
  if (_failures.contains(record['outcome'])) return true;
  return record['outcome'] == 'played' &&
      record['framePresented'] == true &&
      _validNumber(record['firstFrameMs']) &&
      record['firstFrameMs'] > 0 &&
      _validNumber(record['watchMs']) &&
      _validNumber(record['stallMs']) &&
      record['stallMs'] <= record['watchMs'];
}

SpeedBadge? speedBadge(
  Iterable<Map<String, dynamic>> history,
  Map<String, dynamic> scope, {
  int? nowMs,
}) {
  final now = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final lineFilter = scope.containsKey('lineId');
  if (!_bucket.every((key) => _present(scope[key])) ||
      lineFilter && !_present(scope['lineId'])) return null;

  // Preserve input order at equal timestamps just as ECMAScript stable sort does.
  final records = history.indexed.where((pair) {
    final event = pair.$2;
    return _eligible(event, now) &&
        _bucket.every((key) => scope[key] == event[key]) &&
        (!lineFilter || scope['lineId'] == event['lineId']);
  }).toList()
    ..sort((l, r) {
      final byTime = (r.$2['at'] as num).compareTo(l.$2['at'] as num);
      return byTime == 0 ? l.$1.compareTo(r.$1) : byTime;
    });
  final ids = <String>{};
  final attempts = records
      .map((pair) => pair.$2)
      .where((event) => ids.add(event['attemptId'] as String))
      .take(50)
      .toList();
  if (attempts.length < 10 || now - attempts.first['at'] > 2 * _day)
    return null;
  final played = attempts.where((e) {
    // v0.4 classified a real frame above 10 s as a timeout. Recover only
    // records carrying all the original presentation and watch evidence.
    if (e['outcome'] == 'played') return true;
    return e['outcome'] == 'timeout' &&
        !e.containsKey('slowFirstFrame') &&
        _validNumber(e['firstFrameMs']) &&
        e['firstFrameMs'] > 10000 &&
        _eligible({...e, 'outcome': 'played'}, now);
  }).toList();
  if (played.length < 8) return null;
  num sum(String key) => played.fold<num>(0, (a, s) => a + (s[key] as num));
  final watch = sum('watchMs');
  if (watch < 120000) return null;
  final times = played.map((e) => e['firstFrameMs'] as num).toList()..sort();
  num rank(double q) => times[(q * times.length).ceil() - 1];
  final p50 = rank(.50), p95 = rank(.95);
  final stall = sum('stallMs') / watch;
  final failure = (attempts.length - played.length) / attempts.length;
  double clip(double value) => value.clamp(0.0, 1.0).toDouble();
  final score = (50 * clip((8000 - p50) / 7000) +
          20 * clip((12000 - p95) / 10000) +
          20 * clip(1 - failure / .20) +
          10 * clip(1 - stall / .05))
      .round();
  String label;
  if (failure >= .15 || stall >= .05) {
    label = '不稳定';
  } else if (isSlowFirstFrame(p95)) {
    label = '缓慢';
  } else if (score >= 90 &&
      p50 <= 1500 &&
      p95 <= 3000 &&
      failure <= .03 &&
      stall <= .01) {
    label = '极速';
  } else if (score >= 75 &&
      p50 <= 3000 &&
      p95 <= 6000 &&
      failure <= .08 &&
      stall <= .02) {
    label = '流畅';
  } else {
    label = '一般';
  }
  return SpeedBadge(
    label: label,
    score: score,
    p50: p50,
    p95: p95,
    stall: stall,
    failure: failure,
    count: attempts.length,
  );
}

String badgeText(
  Iterable<Map<String, dynamic>> history,
  Map<String, dynamic> scope, {
  int? nowMs,
}) =>
    speedBadge(history, scope, nowMs: nowMs)?.label ?? '';
