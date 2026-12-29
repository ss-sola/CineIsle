import 'dart:async';

import 'package:cineisle_player/cineisle_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

class _AudioBackend extends TestBackend {
  _AudioBackend({super.start, this.activation});

  final Completer<void>? activation;
  final activating = Completer<void>();
  final playbackCalls = <bool>[];
  bool failPause = false;
  bool? playingAtActivation;

  @override
  Future<void> activate({double volume = 1}) async {
    playingAtActivation = playing;
    activating.complete();
    await activation?.future;
    await super.activate(volume: volume);
  }

  @override
  Future<void> playback(bool play) async {
    playbackCalls.add(play);
    if (failPause && !play) throw StateError('pause failed');
    await super.playback(play);
  }

  void latePlay() {
    playing = true;
    notifyListeners();
  }
}

void main() {
  late List<_AudioBackend> engines;
  late List<PlaybackProgress> history;
  late FakeSource source;
  setUp(() {
    source = FakeSource();
    engines = [];
    history = [];
  });

  PlayerRequest request({
    bool enabled = true,
    bool probe = false,
    bool preview = false,
  }) => PlayerRequest(
    detail: sample,
    lineId: fixedLine,
    episodeId: '367',
    source: source,
    preferences: PlaybackPreferences(gain: .43, pauseOnHeadphoneLoss: enabled),
    onProgress: history.add,
    probe: probe,
    preview: preview,
  );

  PlaybackSession create({
    bool enabled = true,
    bool probe = false,
    bool preview = false,
    _AudioBackend Function()? make,
  }) {
    final session = PlaybackSession(
      request(enabled: enabled, probe: probe, preview: preview),
      factory: () {
        final backend = make?.call() ?? _AudioBackend();
        engines.add(backend);
        return backend;
      },
    );
    addTearDown(session.dispose);
    return session;
  }

  test('existing profiles opt in by default and an opt-out survives edits', () {
    for (final raw in [
      null,
      {},
      {'gain': .7},
      {'pauseOnHeadphoneLoss': 'false'},
    ]) {
      expect(PlaybackPreferences.fromJson(raw).pauseOnHeadphoneLoss, isTrue);
    }
    final saved = const PlaybackPreferences().copyWith(
      pauseOnHeadphoneLoss: false,
    );
    final updated = PlaybackPreferences.fromJson(saved.toJson()).withVolume(.7);
    expect(updated.pauseOnHeadphoneLoss, isFalse);
  });

  test(
    'loss pauses once, saves progress and keeps the original volume',
    () async {
      final session = create();
      await session.start();
      final audio = engines.single;
      audio.position = const Duration(seconds: 37);
      await Future.wait([
        session.headphonesDisconnected(),
        session.headphonesDisconnected(),
      ]);
      expect(audio.playbackCalls, [false]);
      expect(audio.playing, isFalse);
      expect(session.playing, isFalse);
      expect(session.notice, '耳机已断开，播放已暂停');
      expect(history.last.position, audio.position);
      expect(session.volume, .43);
      expect(audio.levels, [.43]);
      session.background(true);
      session.background(false);
      expect(audio.playing, isFalse);
      await session.toggle();
      expect(audio.playing, isTrue);
      expect(session.notice, isNull);
      expect(session.position, const Duration(seconds: 37));
    },
  );

  test('loss on the first frame pauses before audio is activated', () async {
    final ready = Completer<void>();
    final opened = Completer<void>();
    final session = create(
      make: () => _AudioBackend(
        start: (_) async {
          opened.complete();
          await ready.future;
        },
      ),
    );
    final opening = session.start();
    await opened.future;
    await session.headphonesDisconnected();
    ready.complete();
    await opening;
    expect(session.ready, isTrue);
    expect(engines.single.playingAtActivation, isFalse);
    expect(session.playing, isFalse);
    await session.toggle();
    expect(engines.single.playing, isTrue);
  });

  test('unplug during promotion pauses the replacement, including a late play event', () async {
    final gate = Completer<void>();
    final second = _AudioBackend(activation: gate);
    final session = create(
      make: () => engines.isEmpty ? _AudioBackend() : second,
    );
    await session.start();
    final switching = session.select(episodes[1]);
    await second.activating.future;
    await session.headphonesDisconnected();
    expect(second.playing, isFalse);
    gate.complete();
    await switching;
    expect(session.current.id, episodes[1].id);
    expect(engines.first.discarded, isTrue);
    second.latePlay();
    await Future<void>.delayed(Duration.zero);
    expect(second.playing, isFalse);
    await session.toggle();
    expect(second.playing, isTrue);
    expect(session.error, isNull);
  });

  test('a cancelled parallel line test must not undo the pause', () async {
    final session = create();
    await session.start();
    await session.withLineTest(() async {
      await session.headphonesDisconnected();
      return null;
    });
    expect(engines.single.playing, isFalse);
    expect(engines.single.playbackCalls, isNot(contains(true)));
    await session.toggle();
    expect(session.playing, isTrue);
  });

  test(
    'seeking after loss keeps the media paused at the new timestamp',
    () async {
      final session = create();
      await session.start();
      await session.headphonesDisconnected();
      await session.seek(const Duration(seconds: 52));
      expect(engines.single.playing, isFalse);
      expect(session.position, const Duration(seconds: 52));
      await session.toggle();
      expect(session.playing, isTrue);
    },
  );

  test('loss cancels the next episode countdown', () async {
    final session = create();
    await session.start();
    engines.single.end();
    expect(session.advanceSeconds, 5);
    await session.headphonesDisconnected();
    expect(session.advanceSeconds, isNull);
    expect(session.autoNext, isTrue);
    expect(source.calls, 1);
  });

  test('an existing manual pause is never toggled by a loss event', () async {
    final session = create();
    await session.start();
    await session.toggle();
    await session.headphonesDisconnected();
    expect(engines.single.playbackCalls, [false]);
    expect(session.notice, isNull);
  });

  test('disabled, preview and speed test players ignore route loss', () async {
    for (final session in [
      create(enabled: false),
      create(preview: true),
      create(probe: true),
    ]) {
      await session.start();
      await session.headphonesDisconnected();
      expect(engines.last.playbackCalls, isEmpty);
      expect(session.notice, isNull);
    }
  });

  test(
    'a rejected pause mutes the failed backend without changing preferences',
    () async {
      final session = create();
      await session.start();
      engines.single.failPause = true;
      await session.headphonesDisconnected();
      expect(engines.single.levels.last, 0);
      expect(session.volume, .43);
      expect(session.error, 'MEDIA_UNPLAYABLE');
    },
  );

  testWidgets('route subscription is scoped to the actual playback page', (
    tester,
  ) async {
    final events = StreamController<void>.broadcast(sync: true);
    addTearDown(events.close);
    final audio = _AudioBackend();
    Widget player({required bool enabled}) => MaterialApp(
      home: CinePlayerPage(
        key: ValueKey(enabled),
        request: request(enabled: enabled),
        backendFactory: () => audio,
        headphoneEvents: events.stream,
      ),
    );
    await tester.pumpWidget(player(enabled: true));
    await tester.pumpAndSettle();
    expect(events.hasListener, isTrue);
    expect(audio.playing, isTrue);
    events.add(null);
    await tester.pump();
    expect(audio.playing, isFalse);
    expect(find.text('耳机已断开，播放已暂停'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(events.hasListener, isFalse);
    events.add(null);
    expect(tester.takeException(), isNull);
  });
}
