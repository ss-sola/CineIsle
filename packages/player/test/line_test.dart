import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/line_strip.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

const a = PlayLine(
  id: 'a',
  name: 'A',
  episodes: [
    Episode(id: '1', title: '第01集', number: 1),
    Episode(id: '2', title: '第02集v2'),
  ],
);
const b = PlayLine(
  id: 'b',
  name: 'B',
  episodes: [
    Episode(id: '1', title: 'OAD'),
    Episode(id: '2', title: '第01集', number: 1),
    Episode(id: '3', title: '第02集', number: 2),
  ],
);
const c = PlayLine(
  id: 'c',
  name: 'C',
  episodes: [
    Episode(id: '1', title: '第01集', number: 1),
    Episode(id: '2', title: '第02集', number: 2),
  ],
);
const film = PlayLine(
  id: 'f',
  name: '电影版',
  episodes: [Episode(id: '1', title: 'HD国语版')],
);
const duplicate = PlayLine(
  id: 'd',
  name: 'D',
  episodes: [
    Episode(id: 'a', title: '第01集', number: 1),
    Episode(id: 'b', title: '第01集', number: 1),
  ],
);

VideoDetail title(List<PlayLine> lines) =>
    VideoDetail(id: '42', title: '测试', lines: lines);

class _OptionBackend extends TestBackend {
  @override
  Future<void> rate(double value) async =>
      throw const SourceException('UNSUPPORTED_MEDIA');
  @override
  Future<void> subtitle(Uri? location, String? label) async =>
      throw const SourceException('UNSUPPORTED_MEDIA');
}

class _FailureBackend extends TestBackend {
  void stall(int second) {
    position = Duration(seconds: second);
    buffering = true;
    notifyListeners();
  }

  void fail() {
    failure = 'MEDIA_UNPLAYABLE';
    notifyListeners();
  }
}

SpeedBadge score(int ms) => SpeedBadge(
  label: 'test',
  score: 90,
  p50: ms,
  p95: ms,
  stall: 0,
  failure: 0,
  count: 50,
);

// Account for time spent loading a detail page before the player mounted.
class _ElapsedWatch extends Stopwatch {
  _ElapsedWatch(this.initial);
  final int initial;
  @override
  int get elapsedMilliseconds => initial + super.elapsedMilliseconds;
}

void main() {
  test('line timeout captures a failed stage, the actual fallback and one decoded frame', () async {
    final events = <RuntimeEvent>[];
    final s = PlaybackSession(
      PlayerRequest(
        detail: title([a, b]),
        lineId: a.id,
        episodeId: '1',
        source: FakeSource(),
        diagnostics: RuntimeTrace(events.add),
        resolveLine: (l, e) async {
          if (l == a) throw TimeoutException('sensitive request');
          return good;
        },
      ),
      factory: () => TestBackend(),
    );
    addTearDown(s.dispose);
    await s.start();
    expect(s.ready, isTrue);
    final issue = events.singleWhere(
      (e) => e.stage == RuntimeStage.playbackError,
    );
    expect(issue.code, 'TIMEOUT');
    expect(issue.line, 1);
    expect(issue.errorType, 'TimeoutException');
    expect(issue.ms, isNonNegative);
    final fallback = events.singleWhere(
      (e) => e.stage == RuntimeStage.lineSwitch,
    );
    expect(fallback.line, 2);
    expect(fallback.value, 1);
    final frame = events.singleWhere((e) => e.stage == RuntimeStage.firstFrame);
    expect(frame.line, 2);
    expect(frame.ms, isNonNegative);
    await s.seek(const Duration(seconds: 10));
    final seek = events.singleWhere((e) => e.stage == RuntimeStage.seek);
    expect(seek.value, 10000);
    expect(seek.ms, isNonNegative);
  });

  test(
    'only unambiguous corresponding episodes on the same detail qualify',
    () {
      final first = (line: a, episode: a.episodes.first);
      expect(matchingEpisode(first, b)?.id, '2');
      expect(matchingEpisode((line: a, episode: a.episodes[1]), b)?.id, '3');
      expect(matchingEpisode(first, film), isNull);
      expect(matchingEpisode(first, duplicate), isNull);
      expect(
        matchingEpisode((
          line: duplicate,
          episode: duplicate.episodes.first,
        ), a),
        isNull,
      );
      expect(
        episodeNumber(const Episode(id: 'x', title: '第01话', number: 2)),
        isNull,
      );
      expect(
        episodeNumber(const Episode(id: 'x', title: 'SP 1', number: 1)),
        isNull,
      );
      expect(episodeNumber(const Episode(id: 'x', title: '12.5')), isNull);
      final d = title([film, a, b, c, duplicate]);
      Iterable<String> ids(SpeedBadge? Function(String) rating) =>
          playbackChoices(d, first, rating: rating).map((v) => v.line.id);
      expect(ids((_) => null), ['a', 'b', 'c']);
      expect(ids((id) => id == 'c' ? score(3500) : null), ['a', 'c', 'b']);
      expect(ids((id) => id == 'b' ? score(15001) : null), ['a', 'c', 'b']);
      expect(ids((id) => id == 'b' ? score(15000) : score(16000)), [
        'a',
        'b',
        'c',
      ]);
    },
  );

  late List<String> calls;
  late List<PlaybackProgress> history;
  late List<Map<String, dynamic>> reports;
  late List<TestBackend> engines;
  late List<bool> priority;
  late int cancelled;
  setUp(() {
    calls = [];
    history = [];
    reports = [];
    engines = [];
    priority = [];
    cancelled = 0;
  });
  PlaybackSession create({
    List<PlayLine> lines = const [a, film, b, c],
    Future<MediaTarget> Function(String)? resolve,
    TestBackend Function()? factory,
    bool probe = false,
    bool manual = false,
    Map<String, LineTiming> Function(LineChoice)? timings,
    Future<Uri?> Function(PlayLine, Episode)? local,
    void Function(PlayLine, Episode)? prepare,
    Future<MediaTarget?> Function(PlayLine, Episode)? peek,
    Duration offset = const Duration(seconds: 11),
    Stopwatch? startedAt,
    String network = 'wifi',
  }) {
    final s = PlaybackSession(
      PlayerRequest(
        detail: title(lines),
        lineId: a.id,
        episodeId: '1',
        source: FakeSource(),
        probe: probe,
        manualLine: manual,
        lineTimings: timings,
        onAttempt: reports.add,
        onProgress: history.add,
        onPlaybackPriority: priority.add,
        startAt: offset,
        preparedMedia: peek,
        network: network,
        startedAt: startedAt,
        prepareAlternative: prepare,
        localOnLine: local,
        cancelResolve: () => cancelled++,
        resolveLine: (l, e) async {
          calls.add('${l.id}${e.id}');
          return resolve == null ? good : await resolve(l.id);
        },
      ),
      factory: () {
        final engine = factory?.call() ?? _FailureBackend();
        engines.add(engine);
        return engine;
      },
    );
    addTearDown(s.dispose);
    return s;
  }

  const results = {
    'a': LineTiming(4700),
    'b': LineTiming(1390),
    'f': LineTiming(200),
    'c': LineTiming(2200),
  };
  test('fastest measured matching line starts at the saved progress, fallback is second fastest', () async {
    final s = create(
      timings: (_) => results,
      resolve: (id) async {
        if (id == 'b') throw const SourceException('NO_MEDIA');
        return good;
      },
    );
    await s.start();
    expect(calls, ['b2', 'c1']);
    expect(s.position.inSeconds, 11);
    expect(history.single.lineId, 'c');
    expect(reports.single['lineId'], 'b');
  });
  test('manual selection wins over previously measured fastest, including next episode', () async {
    final s = create(timings: (_) => results, manual: true);
    await s.start();
    await s.next();
    expect(calls, ['a1', 'a2']);
    await s.selectLine(c);
    expect(calls.last, 'c2');
  });
  test('line measurement pauses and resumes without affecting the position, next uses fastest', () async {
    var times = <String, LineTiming>{};
    final s = create(timings: (_) => times);
    await s.start();
    expect(s.playing, true);
    final points = history.length;
    await s.withLineTest(() async {
      expect(s.testing, true);
      expect(s.playing, false);
      await s.toggle();
      await s.next();
      expect(calls, ['a1']);
      times = results;
      return null;
    });
    expect(s.playing, true);
    expect(history.length, points);
    expect(reports, isEmpty);
    await s.next();
    expect(calls, ['a1', 'b3']);
  });
  test(
    'apply fastest while paused stays paused and keeps the same episode',
    () async {
      final s = create();
      await s.start();
      await s.seek(const Duration(seconds: 42));
      await s.toggle();
      await s.withLineTest(() async => b);
      expect(s.line.id, 'b');
      expect(s.current.id, '2');
      expect(s.position.inSeconds, 42);
      expect(s.playing, false);
    },
  );
  test(
    'returning from a line test after backgrounding never starts playback',
    () async {
      final s = create();
      await s.start();
      await s.withLineTest(() async {
        s.background(true);
        return b;
      });
      s.background(false);
      expect(s.playing, false);
      expect(calls, ['a1']);
    },
  );
  test(
    'failed Apply fastest action restores the original playing state',
    () async {
      final s = create(
        resolve: (id) async {
          if (id == 'b') throw const SourceException('NO_MEDIA');
          return good;
        },
      );
      await s.start();
      await s.withLineTest(() async => b);
      expect(calls, ['a1', 'b2']);
      expect(s.playing, true);
      expect(s.line.id, 'a');
    },
  );
  test('unavailable, unrelated, stale or mismatched results cannot win', () {
    final selected = (line: a, episode: a.episodes.first);
    expect(
      fastestLine(title([a, b, film]), selected, {
        'a': const LineTiming(2345),
        'b': const LineTiming(320, sameEpisode: false),
        'f': const LineTiming(5),
      })?.line.id,
      'a',
    );
    expect(
      fastestLine(title([a, b, film]), selected, {
        'a': const LineTiming(null),
        'f': const LineTiming(5),
      }),
      isNull,
    );
    expect(
      fastestLine(title([b, a]), selected, {
        'a': const LineTiming(2345),
        'b': const LineTiming(2345),
      })?.line.id,
      'a',
    );
  });

  test('voluntary skip cancels only one unresolved candidate without reporting a failure', () async {
    final pending = Completer<MediaTarget>();
    final s = create(resolve: (id) async => id == 'a' ? pending.future : good);
    final task = s.start();
    await Future<void>.delayed(Duration.zero);
    expect(s.canSkipLine, true);
    s.skipLine();
    await task.timeout(const Duration(seconds: 3));
    expect(s.line.id, 'b');
    expect(calls, ['a1', 'b2']);
    expect(cancelled, 1);
    expect(reports, isEmpty);
    pending.complete(good);
    await Future<void>.delayed(Duration.zero);
    expect(s.line.id, 'b');
  });
  test('cancelling a switch restores the existing decoder and ignores late resolution', () async {
    final delayed = Completer<MediaTarget>();
    final s = create(resolve: (id) async => id == 'b' ? delayed.future : good);
    await s.start();
    await s.seek(const Duration(seconds: 33));
    final next = s.selectLine(b);
    await Future<void>.delayed(Duration.zero);
    expect(s.canCancelSwitch, true);
    s.cancelSwitch();
    await next;
    delayed.complete(good);
    await Future<void>.delayed(Duration.zero);
    expect(s.line.id, 'a');
    expect(s.position.inSeconds, 33);
    expect(s.playing, true);
    expect(engines.single.releases, 0);
    expect(reports, isEmpty);
  });
  test(
    'manual recovery from a buffer resumes the same episode on a fresh backend',
    () async {
      final s = create();
      await s.start();
      (engines.first as _FailureBackend).stall(44);
      expect(s.canSkipLine, true);
      final ready = Completer<void>();
      s.addListener(() {
        if (s.line.id == 'b' && !s.loading && !ready.isCompleted)
          ready.complete();
      });
      s.skipLine();
      await ready.future.timeout(const Duration(seconds: 3));
      expect(s.position.inSeconds, 44);
      expect(s.current.id, '2');
      expect(s.line.id, 'b');
      expect(s.playing, true);
      expect(reports.single['outcome'], 'played');
    },
  );
  testWidgets(
    'stalled clock fails over after 15000ms only, and advancing restarts the budget',
    (t) async {
      final s = create(
        lines: [a, b],
        resolve: (id) async {
          if (id == 'b') throw const SourceException('NO_MEDIA');
          return good;
        },
      );
      await t.runAsync(s.start);
      final backend = engines.first as _FailureBackend;
      backend.stall(10);
      await t.pump(const Duration(seconds: 14));
      backend.stall(11);
      await t.pump(const Duration(milliseconds: 15000));
      expect(calls, ['a1']);
      await t.pump(const Duration(milliseconds: 1));
      expect(calls, ['a1', 'b2']);
      expect(reports.first['outcome'], 'timeout');
      expect(reports.first['framePresented'], true);
      s.dispose();
    },
  );
  testWidgets('pause, seek and background do not trigger buffer recovery', (
    t,
  ) async {
    final s = create();
    await t.runAsync(s.start);
    final backend = engines.first as _FailureBackend;
    backend.stall(10);
    await s.toggle();
    await t.pump(const Duration(seconds: 20));
    expect(calls, ['a1']);
    await s.toggle();
    await t.pump(const Duration(seconds: 14));
    await s.seek(const Duration(seconds: 25));
    await t.pump(const Duration(seconds: 2));
    s.background(true);
    await t.pump(const Duration(seconds: 20));
    expect(calls, ['a1']);
    expect(reports, isEmpty);
    s.dispose();
  });
  test('failed resolution falls through to a matching real ID and uses its line everywhere', () async {
    final local = <String>[];
    final s = create(
      resolve: (id) async {
        if (id == 'a') throw const SourceException('NO_MEDIA');
        return good;
      },
      local: (l, e) async {
        local.add(l.id);
        return null;
      },
    );
    await s.start();
    expect(calls, ['a1', 'b2']);
    expect(local, ['a', 'b']);
    expect(history.single.lineId, 'b');
    expect(history.single.episodeId, '2');
    expect(s.position.inSeconds, 11);
    expect(reports.single['lineId'], 'a');
    expect(reports.single['outcome'], 'resolve_error');
    expect(priority, [true, false]);
    await s.next();
    expect(calls.last, 'b3');
    expect(history.last.lineId, 'b');
    expect(history.last.position, Duration.zero);
    expect(reports.last['lineId'], 'b');
  });

  test(
    'a missing frame fails over and releases the broken decoder only once',
    () async {
      final s = create(
        factory: () => TestBackend(verified: engines.isNotEmpty),
      );
      await s.start();
      expect(s.line.id, 'b');
      expect(engines.first.activations, 0);
      expect(engines.first.releases, 1);
      expect(engines.last.activations, 1);
      expect(reports.single['outcome'], 'decode_error');
    },
  );
  test(
    'a failed stream recovers at the current position/rate, with no loops',
    () async {
      final s = create();
      await s.start();
      await s.setRate(1.5);
      await s.seek(const Duration(seconds: 38));
      await s.toggle();
      for (final line in [b, c]) {
        final done = Completer<void>();
        void finish() {
          if (!s.loading && s.line.id == line.id && !done.isCompleted)
            done.complete();
        }

        s.addListener(finish);
        (engines.last as _FailureBackend).fail();
        await done.future.timeout(const Duration(seconds: 2));
        s.removeListener(finish);
        expect(s.playing, false);
        expect(s.position.inSeconds, 38);
        expect(engines.last.lastRate, 1.5);
        expect(history.last.lineId, line.id);
      }
      (engines.last as _FailureBackend).fail();
      expect(s.error, 'MEDIA_UNPLAYABLE');
      expect(calls, ['a1', 'b2', 'c1']);
      expect(reports.map((e) => e['lineId']), ['a', 'b', 'c']);
    },
  );

  test('manual change retains pause, rate, progress and supports an explicit film choice', () async {
    final s = create();
    await s.start();
    await s.setRate(1.25);
    await s.seek(const Duration(seconds: 28));
    await s.toggle();
    await s.selectLine(film);
    expect(calls, ['a1']);
    await s.selectLine(b);
    expect(s.current.id, '2');
    expect(s.position.inSeconds, 28);
    expect(s.rate, 1.25);
    expect(s.playing, isFalse);
    await s.selectLine(c);
    expect(s.current.id, '1');
    expect(s.position.inSeconds, 28);
    await s.selectFromLine(film, film.episodes.single);
    expect(s.position, Duration.zero);
    expect(s.playing, true);
    expect(calls, ['a1', 'b2', 'c1', 'f1']);
  });

  test('failed manual change restores previous healthy decoder and retry keeps progress', () async {
    bool fail = true;
    final s = create(
      lines: [a, b],
      resolve: (id) async {
        if (fail && id == 'b') throw const SourceException('UNAVAILABLE');
        return good;
      },
    );
    await s.start();
    await s.seek(const Duration(seconds: 24));
    await s.selectLine(b);
    expect(s.playing, true);
    expect(s.line.id, 'a');
    expect(engines.single.discarded, false);
    expect(calls, ['a1', 'b2']);
    fail = false;
    await s.retry();
    expect(s.line.id, 'b');
    expect(s.position.inSeconds, 24);
  });

  test('superseded fallback does not promote a late completion', () async {
    final delayed = Completer<MediaTarget>();
    final loading = Completer<void>();
    final s = create(
      resolve: (id) async {
        if (id == 'a') throw const SourceException('UNAVAILABLE');
        if (id == 'b') {
          loading.complete();
          return delayed.future;
        }
        return good;
      },
    );
    final first = s.start();
    await loading.future;
    await s.selectLine(c);
    await first;
    delayed.complete(good);
    expect(calls, ['a1', 'b2', 'c1']);
    expect(cancelled, 1);
    expect(s.line.id, 'c');
    expect(engines.length, 1);
    expect(history.single.lineId, 'c');
  });

  test(
    'while changing episodes the selected line follows the pending episode',
    () async {
      bool delay = false;
      final held = Completer<MediaTarget>();
      final s = create(
        resolve: (id) async => delay && id == 'a' ? held.future : good,
      );
      await s.start();
      delay = true;
      final changing = s.next();
      await Future<void>.delayed(Duration.zero);
      await s.selectLine(b);
      await changing;
      held.complete(good);
      expect(s.line, b);
      expect(s.current.id, '3');
      expect(s.position, Duration.zero);
      expect(history.last.episodeId, '3');
    },
  );

  test('a manual change starts a new route chain that can recover to the prior line', () async {
    final s = create(lines: [a, b]);
    await s.start();
    await s.selectLine(b);
    final recovered = Completer<void>();
    s.addListener(() {
      if (!s.loading && s.line.id == 'a' && !recovered.isCompleted)
        recovered.complete();
    });
    (engines.last as _FailureBackend).fail();
    await recovered.future.timeout(const Duration(seconds: 2));
    expect(calls, ['a1', 'b2', 'a1']);
    (engines.last as _FailureBackend).fail();
    expect(s.error, 'MEDIA_UNPLAYABLE');
    expect(calls, ['a1', 'b2', 'a1']);
  });

  test(
    'unsupported speed and subtitle controls do not replace a healthy session',
    () async {
      final s = create(factory: () => _OptionBackend());
      await s.start();
      await s.setRate(1.5);
      await s.setSubtitle(null);
      expect(s.rate, 1);
      expect(s.playing, true);
      expect(s.error, isNull);
      expect(calls, ['a1']);
      expect(reports, isEmpty);
    },
  );
  for (final network in ['wifi+local-proxy', 'mobile']) {
    test(
      'deadline also covers a stalled decoder, no stale promotion on $network',
      () async {
        final delayed = Completer<void>();
        final prepared = <String>[];
        final s = create(
          lines: [a, b],
          network: network,
          startedAt: _ElapsedWatch(14500)..start(),
          prepare: (l, e) => prepared.add('${l.id}${e.id}'),
          factory: () => engines.isEmpty
              ? TestBackend(start: (_) => delayed.future)
              : TestBackend(),
        );
        await s.start().timeout(const Duration(seconds: 4));
        expect(s.line.id, 'b');
        expect(s.current.id, '2');
        expect(prepared, network == 'mobile' ? isEmpty : ['b2']);
        expect(engines.length, 2);
        expect(engines.first.releases, 1);
        expect(engines.last.activations, 1);
        expect(reports.single['outcome'], 'timeout');
        delayed.complete();
        await Future<void>.delayed(Duration.zero);
        expect(engines.first.activations, 0);
        expect(history.single.lineId, 'b');
        expect(priority, [true, false]);
      },
    );
  }
  for (final network in ['wifi', 'mobile']) {
    test(
      'one delayed backup index cannot outlive a successful foreground play on $network',
      () async {
        final pending = Completer<MediaTarget?>();
        final opened = Completer<void>();
        final peeked = <String>[];
        final s = create(
          lines: [a, b],
          network: network,
          offset: Duration.zero,
          startedAt: _ElapsedWatch(11000)..start(),
          prepare: (_, _) {},
          peek: (line, episode) {
            peeked.add('${line.id}${episode.id}');
            return pending.future;
          },
          factory: () => TestBackend(
            start: (_) async {
              await opened.future;
            },
          ),
        );
        final start = s.start();
        for (int i = 0; i < 70 && engines.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await Future<void>.delayed(const Duration(milliseconds: 40));
        opened.complete();
        await start;
        pending.complete(good);
        await Future<void>.delayed(Duration.zero);
        expect(s.line.id, 'a');
        expect(peeked, network == 'mobile' ? isEmpty : ['b2']);
        expect(calls, ['a1']);
        expect(history.single.lineId, 'a');
        expect(engines, hasLength(1));
      },
    );
  }
  test('fallback keeps total wait separate from a new line budget', () async {
    final second = Completer<MediaTarget>();
    final inSecond = Completer<void>();
    final s = create(
      lines: [a, b],
      startedAt: _ElapsedWatch(15001)..start(),
      resolve: (id) {
        if (!inSecond.isCompleted) inSecond.complete();
        return second.future;
      },
    );
    final started = s.start();
    await inSecond.future.timeout(const Duration(seconds: 2));
    expect(s.waitMs, lessThan(2000));
    expect(s.totalWaitMs, greaterThan(15000));
    expect(s.switchReason, contains('15 秒'));
    second.complete(good);
    await started;
    expect(s.totalWaitMs, 0);
    expect(s.line.id, 'b');
  });
  test('spent initial budget skips stale line before resolution and uses remaining eligible routes', () async {
    final s = create(startedAt: _ElapsedWatch(15001)..start());
    await s.start();
    expect(calls, ['b2']);
    expect(reports.single['outcome'], 'timeout');
    expect(history.single.lineId, 'b');
  });
  test('a single eligible line may still deliver a late valid frame', () async {
    final s = create(
      lines: [a, film],
      startedAt: _ElapsedWatch(15001)..start(),
    );
    await s.start();
    expect(calls, ['a1']);
    expect(s.ready, true);
    s.dispose();
    expect(reports.single['outcome'], 'played');
    expect(reports.single['slowFirstFrame'], true);
  });

  for (final code in [
    'LOGIN_REQUIRED',
    'VERIFICATION_REQUIRED',
    'CANCELLED',
    'RATE_LIMITED',
  ]) {
    test('$code stops the chain without calling another plugin line', () async {
      final s = create(resolve: (id) async => throw SourceException(code));
      await s.start();
      expect(calls, ['a1']);
      expect(s.error, code);
      expect(history, isEmpty);
      expect(reports, isEmpty);
    });
  }
  test(
    'muted diagnostic stays on one line without history or badge samples',
    () async {
      final s = create(probe: true);
      await s.start();
      expect(s.ready, true);
      expect(s.frameMs, isNotNull);
      expect(engines.single.activations, 0);
      (engines.first as _FailureBackend).fail();
      expect(calls, ['a1']);
      expect(s.error, 'MEDIA_UNPLAYABLE');
      s.dispose();
      expect(history, isEmpty);
      expect(priority, isEmpty);
      expect(reports, isEmpty);
    },
  );
  testWidgets(
    '15000ms stays on selected line, 15001ms cancels a hanging resolver and retries once',
    (t) async {
      final late = Completer<MediaTarget>();
      final s = create(
        lines: [a, b],
        resolve: (id) async {
          if (id == 'a') return late.future;
          throw const SourceException('NO_MEDIA');
        },
      );
      final task = s.start();
      await t.pump();
      expect(calls, ['a1']);
      await t.pump(const Duration(milliseconds: 15000));
      expect(cancelled, 0);
      expect(calls, ['a1']);
      await t.pump(const Duration(milliseconds: 1));
      await task;
      expect(cancelled, 1);
      expect(calls, ['a1', 'b2']);
      expect(reports.map((r) => r['outcome']), ['timeout', 'resolve_error']);
      expect(priority, [true, false]);
      late.complete(good);
      await t.pump();
      expect(engines, isEmpty);
      expect(s.error, 'NO_MEDIA');
      s.dispose();
    },
  );

  testWidgets(
    'background cancels deadline and retries only on explicit action',
    (t) async {
      final late = Completer<MediaTarget>();
      final s = create(resolve: (id) => late.future);
      final task = s.start();
      await t.pump();
      s.background(true);
      await task;
      await t.pump(const Duration(seconds: 20));
      expect(cancelled, 1);
      expect(calls, ['a1']);
      expect(reports, isEmpty);
      late.complete(good);
      await t.pump();
      s.dispose();
    },
  );
  testWidgets(
    'all six lines fit desktop, narrow strip pages to the last line',
    (t) async {
      final lines = List.generate(
        6,
        (i) => PlayLine(id: '$i', name: '$i', episodes: a.episodes),
      );
      PlayLine? selected;
      Future<void> render(double width) async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: LineStrip(
                    lines: lines,
                    selected: lines.first,
                    loading: false,
                    onSelect: (l) => selected = l,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
      }

      await render(376);
      expect(find.byTooltip('向后查看线路'), findsNothing);
      await t.tap(find.byKey(const Key('player-line-5')));
      expect(selected, lines.last);
      selected = null;
      await render(260);
      await t.tap(find.byTooltip('向后查看线路'));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('player-line-5')));
      expect(selected, lines.last);
      expect(t.takeException(), isNull);
    },
  );
  for (final size in [
    const Size(568, 320),
    const Size(640, 440),
    const Size(1280, 720),
  ]) {
    testWidgets(
      'measured line tabs, speed action, and episode grid fit at $size',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        bool opened = false;
        await t.pumpWidget(
          MaterialApp(
            home: CinePlayerPage(
              mobile: size.width < 600,
              request: PlayerRequest(
                detail: title([a, b, c]),
                lineId: a.id,
                episodeId: '1',
                preview: true,
                source: FakeSource(),
                lineTimings: (_) => results,
                captionWidth: size.width < 600 ? 0 : 138,
                measureLines: (_, selected, full, single) async {
                  opened = true;
                  return null;
                },
              ),
              backendFactory: () => TestBackend(),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.text('4.700 秒'), findsOneWidget);
        final speed = find.byKey(const Key('player-line-tests'));
        expect(speed.hitTestable(), findsOneWidget);
        await t.tap(speed);
        await t.pumpAndSettle();
        expect(opened, true);
        expect(
          find.byKey(const Key('episode-1')).hitTestable(),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  for (final size in [const Size(1440, 870), const Size(320, 568)]) {
    testWidgets(
      'choose a line, select a nonmatching episode and download from the promoted line at $size',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final mobile = size.width < 600;
        String? download;
        final choices = <String>[];
        await t.pumpWidget(
          MaterialApp(
            home: CinePlayerPage(
              request: PlayerRequest(
                detail: title([a, b, film]),
                lineId: a.id,
                episodeId: '1',
                preview: true,
                source: FakeSource(),
                onScreenMode: (_) async {},
                onEpisodeChanged: (e) => choices.add(e.id),
                onDownloadLine: (_, l, e) {
                  download = '${l.id}${e.id}';
                },
              ),
              mobile: mobile,
              backendFactory: () => TestBackend(),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> press(String k) async {
          final finder = find.byKey(Key(k));
          await t.ensureVisible(finder);
          await t.pumpAndSettle();
          await t.tap(finder);
          await t.pumpAndSettle();
        }

        if (mobile) {
          await press('fullscreen');
          await press('episodes');
        }
        await press('player-line-b');
        expect(
          t.widget<Text>(find.byKey(const Key('playing-episode'))).data,
          contains('线路 2'),
        );
        await press('download');
        expect(download, 'b2');
        if (mobile) await press('episodes');
        await press('player-line-f');
        expect(find.text('未匹配同集，请选集'), findsOneWidget);
        expect(choices, ['1', '2']);
        await press('episode-1');
        await press('download');
        expect(download, 'f1');
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
        await t.pumpAndSettle();
      },
    );
  }
}
