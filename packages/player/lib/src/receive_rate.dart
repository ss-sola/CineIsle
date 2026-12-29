/// Memory-only moving average. Samples actual response payload bytes and
/// uses a monotonic clock, independent of play speed or UI refresh rate.
final class ReceiveRate {
  ReceiveRate({int Function()? now}) : _now = now;
  final int Function()? _now;
  final _clock = Stopwatch()..start();
  final List<int> _ticks = List.filled(8, -1), _bytes = List.filled(8, 0);
  int? _first;
  int get _time => _now?.call() ?? _clock.elapsedMilliseconds;
  void add(int bytes) {
    if (bytes <= 0) return;
    final ms = _time, tick = ms ~/ 250, index = tick % 8;
    _first ??= ms;
    if (_ticks[index] != tick) {
      _ticks[index] = tick;
      _bytes[index] = 0;
    }
    _bytes[index] += bytes;
  }

  int get bytesPerSecond {
    final first = _first;
    if (first == null) return 0;
    final ms = _time, tick = ms ~/ 250;
    var sum = 0;
    for (int i = 0; i < 8; i++) {
      final age = tick - _ticks[i];
      if (age >= 0 && age < 8) sum += _bytes[i];
    }
    return (sum * 1000 / (ms - first).clamp(500, 2000)).round();
  }

  static String format(int bytes) {
    if (bytes <= 0) return '0 KB/s';
    if (bytes < 1024) return '$bytes B/s';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB/s';
    final mb = kb / 1024;
    return '${mb.toStringAsFixed(mb < 10 ? 2 : 1)} MB/s';
  }
}
