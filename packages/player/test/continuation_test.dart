import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

class _Engine extends TestBackend {
  void tick(int t, {bool wait = false}) {
    position = Duration(seconds: t);
    buffering = wait;
    notifyListeners();
  }
}

void main() {
  late List<_Engine> engines;
  late List<String> requests, warmed;
  late List<PlaybackPreferences> saved;
  late List<Map<String, dynamic>> reports;
  late int clears;
  setUp(() {
    engines = [];
    requests = [];
    warmed = [];
    reports = [];
    saved = [];
    clears = 0;
  });
  PlaybackSession create({
    bool auto = true,
    bool diagnostic = false,
    String network = 'wifi',
    VideoDetail? detail,
    PlaybackPreferences? options,
  }) {
    final d = detail ?? sample;
    final session = PlaybackSession(
      PlayerRequest(
        detail: d,
        lineId: d.lines.first.id,
        episodeId: d.lines.first.episodes.first.id,
        source: FakeSource(),
        network: network,
        probe: diagnostic,
        onAttempt: reports.add,
        preferences: options ?? PlaybackPreferences(autoNext: auto),
        onPreferences: saved.add,
        resolveLine: (l, e) async {
          requests.add(e.id);
          return good;
        },
        prepareNext: (l, e) => warmed.add(e.id),
        cancelPreparation: () => clears++,
      ),
      factory: () {
        final e = _Engine();
        engines.add(e);
        return e;
      },
    );
    addTearDown(session.dispose);
    return session;
  }

  test('auto-next starts on and respects an explicit opt-out on restart', () {
    expect(const PlaybackPreferences().autoNext, isTrue);
    for (final raw in [
      null,
      {},
      {'rate': 1.25},
      {'autoNext': 'false'},
    ]) {
      expect(PlaybackPreferences.fromJson(raw).autoNext, isTrue);
    }
    final off = PlaybackPreferences.fromJson({'autoNext': false, 'gain': .4});
    expect(off.autoNext, isFalse);
    final muted = off.withVolume(0);
    expect(muted.output, 0);
    expect(muted.gain, .4);
    final saved = PlaybackPreferences.fromJson(muted.toJson());
    expect(saved.copyWith(muted: false).output, .4);
    expect(saved.withVolume(.8).muted, isFalse);
    expect(saved.autoNext, isFalse);
  });

  test('restore volume and rate without a full-volume promotion', () async {
    final s = create(
      options: PlaybackPreferences.fromJson({
        'gain': .35,
        'rate': 1.25,
        'muted': true,
      }),
    );
    await s.start();
    expect(engines.single.levels, [0]);
    expect(engines.single.lastRate, 1.25);
    await s.toggleMute();
    expect(s.volume, .35);
    await s.setVolume(.72);
    await s.setRate(1.5);
    await s.next();
    expect(engines.last.levels, [.72]);
    expect(engines.last.lastRate, 1.5);
    await s.setVolume(0);
    await s.previous();
    expect(engines.last.levels, [0]);
    expect(saved.last.gain, .72);
    expect(saved.last.muted, true);
    expect(PlaybackPreferences.fromJson(saved.last.toJson()).rate, 1.5);
    expect(
      PlaybackPreferences.fromJson({
        'gain': double.nan,
        'rate': 33,
        'muted': 42,
      }).toJson(),
      const PlaybackPreferences().toJson(),
    );
  });
  test(
    'only stable unmetered opted-in playback prepares a single next address',
    () async {
      final s = create(auto: false);
      await s.start();
      final e = engines.single;
      e.tick(81);
      expect(warmed, isEmpty);
      s.setAutoNext(true);
      e.tick(82);
      expect(warmed, isEmpty);
      e.tick(83);
      e.tick(84);
      expect(warmed, ['377']);
      expect(engines.length, 1);
      expect(requests, ['367']);
      final before = clears;
      e.tick(85, wait: true);
      expect(clears, before + 1);
      e.tick(86);
      e.tick(88);
      expect(warmed, ['377', '377']);
      await s.toggle();
      expect(clears, before + 2);
      expect(saved.last.autoNext, true);
    },
  );
  test(
    'countdown advances once with rate and volume, no synthetic speed sample',
    () async {
      final s = create();
      await s.start();
      await s.setRate(1.5);
      await s.setVolume(.25);
      final e = engines.single;
      e.tick(80);
      e.tick(85);
      expect(warmed, ['377']);
      final before = clears;
      final ended = Completer<void>();
      s.addListener(() {
        if (s.current.id == '377' && !s.loading && !ended.isCompleted)
          ended.complete();
      });
      e.end();
      e.end();
      expect(s.advanceSeconds, 5);
      await ended.future.timeout(const Duration(seconds: 9));
      expect(engines.length, 2);
      expect(requests, ['367', '377']);
      expect(engines.last.levels, [.25]);
      expect(engines.last.lastRate, 1.5);
      expect(clears, before + 1);
      s.dispose();
      expect(reports.length, 1);
      expect(reports.single['userInitiated'], true);
    },
  );
  test(
    'cancel suppresses this end, replay rearms and background cancels',
    () async {
      final s = create();
      await s.start();
      final e = engines.single;
      e.end();
      expect(s.advanceSeconds, 5);
      s.cancelAdvance();
      e.end();
      expect(s.advanceSeconds, isNull);
      await s.toggle();
      e.end();
      expect(s.advanceSeconds, 5);
      s.background(true);
      s.background(false);
      expect(s.advanceSeconds, isNull);
      expect(requests, ['367']);
    },
  );
  test('no preparatory traffic on mobile or in a silent diagnostic', () async {
    final mobile = create(network: 'mobile');
    await mobile.start();
    engines.first.tick(80);
    engines.first.tick(87);
    expect(warmed, isEmpty);
    final probe = create(diagnostic: true);
    await probe.start();
    engines.last.tick(81);
    engines.last.tick(84);
    engines.last.end();
    await probe.setVolume(.1);
    expect(engines.last.levels, isEmpty);
    expect(probe.advanceSeconds, isNull);
    expect(warmed, isEmpty);
  });
  test(
    'jump to end can use countdown to warm, opening drawer blocks next',
    () async {
      final s = create();
      await s.start();
      s.browsing(true);
      engines.first.end();
      expect(warmed, isEmpty);
      expect(s.advanceSeconds, isNull);
      s.browsing(false);
      expect(s.advanceSeconds, 5);
      expect(warmed, ['377']);
      s.browsing(true);
      expect(s.advanceSeconds, isNull);
      s.browsing(false);
      expect(s.advanceSeconds, 5);
      expect(warmed, ['377']);
      s.cancelAdvance();
      expect(s.advanceSeconds, isNull);
    },
  );
  test(
    'last position tick does not throw away a successfully prepared address',
    () async {
      final s = create();
      await s.start();
      final e = engines.single;
      e.tick(78);
      e.tick(81);
      final before = clears;
      e.tick(90);
      e.end();
      expect(warmed, ['377']);
      expect(clears, before);
      s.cancelAdvance();
      expect(clears, before + 1);
    },
  );
  for (final list in [
    [episodes.first, episodes[2]],
    [episodes.first, const Episode(id: 'x', title: 'OAD')],
    [
      episodes.first,
      episodes[1],
      const Episode(id: 'x', title: '第2集', number: 2),
    ],
    [episodes.first],
  ]) {
    test(
      'ambiguous or final items do not advance ${list.map((e) => e.title)}',
      () async {
        final s = create(
          detail: VideoDetail(
            id: 'd',
            title: '片名',
            lines: [PlayLine(id: 'line', name: '线路', episodes: list)],
          ),
        );
        await s.start();
        engines.last.tick(86);
        engines.last.end();
        expect(s.advanceSeconds, isNull);
        expect(warmed, isEmpty);
      },
    );
  }
}
