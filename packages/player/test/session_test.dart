import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/attempt.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

void main() {
  test('host reports a late real first frame as played, never as timeout', () {
    final rows = <Map<String, dynamic>>[];
    final request = PlayerRequest(
      detail: sample,
      lineId: fixedLine,
      episodeId: '367',
      source: FakeSource(),
      onAttempt: rows.add,
    );
    for (final ms in [9999, 10001, 14999, 15000, 15001, 24550]) {
      final attempt = ViewingAttempt(request, false);
      attempt.firstFrameMs = ms;
      attempt.finish();
      expect(rows.last['firstFrameMs'], ms);
      expect(rows.last['slowFirstFrame'], ms > 15000);
      expect(rows.last['outcome'], 'played');
    }
    ViewingAttempt(request, true).finish(error: 'TIMEOUT');
    expect(rows.last['outcome'], 'timeout');
    expect(rows.last.containsKey('slowFirstFrame'), isFalse);
  });
  late FakeSource source;
  late List<TestBackend> engines;
  late List<bool> priority;
  late List<PlaybackProgress> progress;
  late List<Map<String, dynamic>> attempts;
  PlaybackSession make({
    bool preview = false,
    Future<Uri?> Function(Episode)? localFile,
    TestBackend Function()? backend,
  }) {
    final s = PlaybackSession(
      PlayerRequest(
        detail: sample,
        lineId: fixedLine,
        episodeId: '367',
        source: source,
        onPlaybackPriority: priority.add,
        onProgress: progress.add,
        preview: preview,
        onAttempt: attempts.add,
        localFile: localFile,
        startAt: const Duration(seconds: 35),
      ),
      factory: () {
        final item = backend?.call() ?? TestBackend();
        engines.add(item);
        return item;
      },
    );
    addTearDown(s.dispose);
    return s;
  }

  setUp(() {
    source = FakeSource();
    engines = [];
    priority = [];
    progress = [];
    attempts = [];
  });

  test(
    'first frame is required, resolution alone does not add a history record',
    () async {
      final s = make(backend: () => TestBackend(verified: false));
      await s.start();
      expect(s.ready, false);
      expect(s.error, 'MEDIA_UNPLAYABLE');
      expect(progress, isEmpty);
      expect(priority, [true, false]);
      expect(engines.single.discarded, isTrue);
      expect(attempts.single['outcome'], 'decode_error');
    },
  );

  test('real frame, hidden URI, history without address and monotonic first-frame evidence', () async {
    final s = make();
    await s.start();
    expect(s.ready, true);
    expect(s.position.inSeconds, 35);
    expect(engines.first.lastLocation!.host, '127.0.0.1');
    expect(progress.single.positionMs, 35000);
    await s.setRate(1.5);
    await s.next();
    expect(engines.last.lastRate, 1.5);
    expect(s.current.id, '377');
    expect(engines.first.discarded, isTrue);
    expect(attempts.single['framePresented'], true);
    expect(jsonEncode(attempts), isNot(contains('https')));
    expect(jsonEncode(attempts), isNot(contains(sample.title)));
    expect(attempts.single['startMode'], 'cold');
    await s.seek(const Duration(days: 1));
    expect(s.position, s.duration);
    await s.seek(const Duration(seconds: -1));
    expect(s.position, Duration.zero);
    engines.last.end();
    expect(progress.last.completed, true);
    await s.toggle();
    expect(s.position, Duration.zero);
  });

  test('user preview is offline and cannot create speed events', () async {
    final s = make(preview: true);
    await s.start();
    await s.next();
    s.dispose();
    expect(source.calls, 0);
    expect(attempts, isEmpty);
    expect(
      engines.every((item) => item.lastLocation?.scheme == 'preview'),
      true,
    );
  });

  test('cancelled resolver cannot replace a newer episode', () async {
    final first = Completer<MediaTarget>();
    source.handler = (id) => id == '367' ? first.future : Future.value(good);
    final s = make();
    final old = s.start();
    await Future<void>.delayed(Duration.zero);
    await s.select(episodes[2]);
    first.complete(good);
    await old;
    expect(s.current.id, '363');
    expect(engines.length, 1);
    expect(progress.single.episodeId, '363');
    expect(attempts, isEmpty);
  });

  test(
    'background cancels hidden candidate, never activating unsolicited audio',
    () async {
      final started = Completer<void>(), ready = Completer<void>();
      final s = make(
        backend: () => TestBackend(
          start: (_) {
            started.complete();
            return ready.future;
          },
        ),
      );
      final open = s.start();
      await started.future;
      s.background(true);
      ready.complete();
      await open;
      expect(engines.single.activations, 0);
      expect(s.loading, false);
      expect(s.error, 'CANCELLED');
      expect(engines.single.releases, 1);
      expect(priority, [true, false]);
      expect(progress, isEmpty);
      expect(attempts, isEmpty);
    },
  );

  test(
    'same selection no-op, failed switch restores original session',
    () async {
      final s = make();
      await s.start();
      await s.select(episodes.first);
      expect(source.calls, 1);
      source.handler = (_) async =>
          throw const SourceException('LOGIN_REQUIRED');
      await s.next();
      expect(s.error, 'LOGIN_REQUIRED');
      expect(s.current.id, '367');
      expect(s.playing, true);
      expect(s.ready, true);
      expect(engines.single.releases, 0);
      expect(attempts, isEmpty);
      source.handler = (_) async => good;
      await s.retry();
      expect(s.error, isNull);
      expect(s.current.id, '377');
      s.background(true);
      s.background(false);
      expect(s.playing, false);
    },
  );

  test('expired resolution retries at most once and never delivers the stale address', () async {
    final expired = MediaTarget(
      type: 'mp4',
      url: good.url,
      expiresAt: DateTime.utc(2000),
    );
    source.handler = (_) async => expired;
    final s = make();
    await s.start();
    expect(source.calls, 2);
    expect(s.error, 'ACCESS_DENIED');
    expect(engines, isEmpty);
    expect(attempts, isEmpty);
    source.handler = (_) async => source.calls == 3 ? expired : good;
    await s.retry();
    expect(source.calls, 4);
    expect(s.ready, true);
    expect(engines.length, 1);
  });

  test('media disguised as HTML never reaches the native layer', () async {
    source.handler = (_) async => MediaTarget(
      type: 'mp4',
      url: Uri.parse('https://media.example.org/details.html'),
    );
    final s = make();
    await s.start();
    expect(s.error, 'POLICY_DENIED');
    expect(engines, isEmpty);
    expect(progress, isEmpty);
    expect(attempts, isEmpty);
  });

  test(
    'trusted local MP4 bypasses resolver and is excluded from network speed',
    () async {
      final tmp = await Directory.systemTemp.createTemp('isle_player_');
      final f = File('${tmp.path}/fixture.mp4');
      addTearDown(() async {
        await f.delete();
        await tmp.delete();
      });
      await f.writeAsBytes([
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        0,
        0,
        0,
        0,
      ]);
      final s = make(localFile: (_) async => f.uri);
      await s.start();
      expect(s.ready, true);
      expect(engines.single.lastLocation, f.uri);
      expect(source.calls, 0);
      await s.next();
      expect(attempts, isEmpty);
      expect(progress.last.episodeId, '377');
    },
  );
}
