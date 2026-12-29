import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:cineisle_player/src/receive_rate.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

final _entry = MediaTarget(
  type: 'hls',
  url: Uri.parse('https://media.example.org/main.m3u8'),
);
String _index({bool encrypted = false, bool cut = false}) =>
    '#EXTM3U\n#EXT-X-TARGETDURATION:4\n'
    '${encrypted ? '#EXT-X-KEY:METHOD=AES-128,URI="key"\n' : ''}'
    '${List.generate(10, (n) => '${cut && n == 4 ? '#EXT-X-DISCONTINUITY\n' : ''}#EXTINF:4.0,\n$n.ts\n').join()}#EXT-X-ENDLIST\n';
final _payload = List.generate(940, (i) => (i % 188 == 0) ? 0x47 : i % 251);

final class _Slow extends TestBackend {
  Duration? actual;
  @override
  bool get hasPresentationClock => true;
  @override
  Future<Duration?> presentedPosition() async => actual;
  void state({Duration? position, bool? ended, Duration? end}) {
    if (position != null) this.position = position;
    if (ended != null) completed = ended;
    if (end != null) buffered = end;
    notifyListeners();
  }
}

void main() {
  late HttpClient client;
  setUp(() => client = HttpClient()..findProxy = (_) => 'DIRECT');
  tearDown(() => client.close(force: true));
  Future<HttpClientResponse> get(Uri url) async =>
      (await client.getUrl(url)).close();
  Future<(MediaGateway, List<Uri>)> open(
    MediaFetch fetch, {
    bool warm = false,
    bool encrypted = false,
    bool cut = false,
  }) async {
    final g = await MediaGateway.open(
      sourceManifest,
      fetch: (uri, hosts, r) async {
        if (uri == _entry.url)
          return MediaResponse(
            uri,
            200,
            Stream.value(utf8.encode(_index(cut: cut, encrypted: encrypted))),
          );
        return fetch(uri, hosts, r);
      },
    );
    addTearDown(g.close);
    final master = await utf8.decoder
        .bind(await get(g.expose(_entry, startNow: true)))
        .join();
    g.endStartup();
    g.beginViewing(() => warm);
    return (
      g,
      master
          .split('\n')
          .where((l) => l.startsWith('http://'))
          .map(Uri.parse)
          .toList(),
    );
  }

  Future<List<int>> read(Uri uri) async =>
      (await get(uri)).expand((b) => b).toList();
  MediaResponse data(Uri u, {bool cache = true}) => MediaResponse(
    u,
    200,
    Stream.value(_payload),
    length: _payload.length,
    canReuse: cache,
  );

  test('speed counts real response bytes only and falls to zero after two idle seconds', () {
    var now = 0;
    final rate = ReceiveRate(now: () => now);
    expect(rate.bytesPerSecond, 0);
    rate.add(512);
    expect(rate.bytesPerSecond, 1024);
    now = 750;
    rate.add(256);
    now = 1000;
    expect(ReceiveRate.format(rate.bytesPerSecond), '768 B/s');
    expect(ReceiveRate.format(2 * 1024 * 1024), '2.00 MB/s');
    now = 3010;
    expect(rate.bytesPerSecond, 0);
    expect(ReceiveRate.format(0), '0 KB/s');
  });
  test('repeated, verified segment comes from session memory; no-store and key playlists never do', () async {
    for (final mode in ['clear', 'encrypted', 'no-store']) {
      int calls = 0;
      final (g, segments) = await open((u, _, r) async {
        calls++;
        return data(u, cache: mode != 'no-store');
      }, encrypted: mode == 'encrypted');
      expect(await read(segments.first), _payload);
      final speed = g.bytesPerSecond;
      expect(await read(segments.first), _payload);
      if (mode == 'clear') expect(g.bytesPerSecond, speed);
      expect(calls, mode == 'clear' ? 1 : 2);
    }
  });
  test('one same-entity suffix repairs an interrupted TS stream without any repeated bytes', () async {
    final calls = <String?>[];
    final (_, segments) = await open((u, _, range) async {
      calls.add(range);
      if (range == null)
        return MediaResponse(
          u,
          200,
          Stream.value(_payload.sublist(0, 400)),
          length: _payload.length,
          etag: '"unchanged"',
        );
      return MediaResponse(
        u,
        206,
        Stream.value(_payload.sublist(400)),
        length: 540,
        etag: '"unchanged"',
        contentRange: 'bytes 400-939/940',
      );
    });
    expect(await read(segments.first), _payload);
    expect(calls, [null, 'bytes=400-939']);
  });
  test(
    'a changed ETag or no validator never appends a different suffix',
    () async {
      for (final tag in [null, 'W/"weak"', '"strong"']) {
        int calls = 0;
        final (_, segments) = await open((u, _, range) async {
          calls++;
          if (range == null)
            return MediaResponse(
              u,
              200,
              Stream.value(_payload.sublist(0, 400)),
              length: 940,
              etag: tag,
            );
          return MediaResponse(
            u,
            206,
            Stream.value(List.filled(540, 8)),
            length: 540,
            etag: '"other"',
            contentRange: 'bytes 400-939/940',
          );
        });
        final seen = <int>[];
        try {
          await for (final bytes in (await get(
            segments.first,
          )).timeout(const Duration(seconds: 2))) {
            seen.addAll(bytes);
          }
        } on HttpException {
        } on SocketException {}
        expect(seen.length, lessThanOrEqualTo(400));
        expect(calls, tag == '"strong"' ? 2 : 1);
      }
    },
  );
  test(
    'delayed old headers are abandoned on a distant seek, not on near moves',
    () async {
      final stalled = Completer<void>(), entered = Completer<void>();
      final calls = <String>[];
      final (g, segments) = await open((u, _, r) async {
        calls.add(u.path);
        if (u.path == '/0.ts') {
          entered.complete();
          await stalled.future;
        }
        return data(u);
      });
      final first = get(segments.first);
      await entered.future;
      g.seekTo(const Duration(seconds: 4), Duration.zero);
      await Future<void>.delayed(const Duration(milliseconds: 145));
      g.seekTo(const Duration(seconds: 23), Duration.zero);
      final abandoned = await first.timeout(const Duration(seconds: 2));
      expect(abandoned.statusCode, 204);
      await abandoned.drain<void>();
      stalled.complete();
      expect(await read(segments[5]), _payload);
      expect(calls, ['/0.ts', '/5.ts']);
    },
  );
  test('only one transient unsigned segment retry, no retries for permission and rate errors', () async {
    for (final status in [403, 404, 429, 503]) {
      int calls = 0;
      final (_, segments) = await open((u, _, r) async {
        if (calls++ == 0) return MediaResponse(u, status, const Stream.empty());
        return data(u);
      });
      final result = await get(segments.first);
      expect(result.statusCode, status == 503 ? 200 : status);
      await result.drain<void>();
      expect(calls, status == 503 ? 2 : 1);
    }
  });
  test('a VOD view starts with required decoding context and retains all subsequent segments', () async {
    final (g, segments) = await open((u, _, r) async => data(u), cut: true);
    await read(segments.first);
    expect(
      g.viewAt(
        const Duration(seconds: 7),
        currentOrigin: Duration.zero,
        duration: const Duration(seconds: 40),
      ),
      isNull,
    );
    final clip = g.viewAt(
      const Duration(seconds: 29),
      currentOrigin: Duration.zero,
      duration: const Duration(seconds: 40),
    )!;
    expect(clip.start, const Duration(seconds: 24));
    final body = await utf8.decoder.bind(await get(clip.uri)).join();
    expect(body, contains(segments[6].toString()));
    expect(body, contains(segments.last.toString()));
    expect(body, isNot(contains(segments[5].toString())));
    expect(body, isNot(contains('https://')));
  });
  test(
    'short lookahead stops at a discontinuity and respects the network gate',
    () async {
      for (final allowed in [false, true]) {
        final calls = <String>[];
        final (g, parts) = await open(
          (u, _, r) async {
            calls.add(u.path);
            return data(u);
          },
          cut: true,
          warm: allowed,
        );
        await read(parts.first);
        g.seekTo(const Duration(seconds: 12), Duration.zero);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await read(parts[3]);
        expect(calls, ['/0.ts', '/3.ts']);
        expect(calls, isNot(contains('/4.ts')));
        if (allowed) {
          await read(parts[4]);
          expect(calls, containsAll(['/5.ts', '/6.ts']));
        }
      }
    },
  );
  test('seek intent stays visible but cannot overwrite history until a matching decoded position', () async {
    final engine = _Slow(), history = <PlaybackProgress>[];
    final states = <bool>[];
    final s = PlaybackSession(
      PlayerRequest(
        detail: sample,
        lineId: fixedLine,
        episodeId: '367',
        source: FakeSource(),
        onProgress: history.add,
        onPlaybackPriority: states.add,
      ),
      factory: () => engine,
    );
    addTearDown(s.dispose);
    await s.start();
    engine.state(end: const Duration(seconds: 400));
    expect(s.bufferedPosition, s.duration);
    final initial = history.length;
    await s.seek(const Duration(seconds: 65));
    engine.state(position: const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 680));
    expect(s.position.inSeconds, 65);
    expect(s.seeking, true);
    expect(s.bufferedPosition, Duration.zero);
    expect(history.length, initial);
    expect(states.last, isTrue);
    await s.seek(const Duration(seconds: 12));
    engine.actual = const Duration(seconds: 65);
    await Future<void>.delayed(const Duration(milliseconds: 130));
    expect(s.waitingForSeek, isTrue);
    engine.actual = const Duration(seconds: 12);
    await Future<void>.delayed(const Duration(milliseconds: 140));
    expect(history.last.positionMs, 12000);
    expect(s.waitingForSeek, isFalse);
    expect(states.last, isFalse);
  });
  test(
    'unexpected EOF during an unresolved seek never marks the episode played',
    () async {
      final engine = _Slow(), history = <PlaybackProgress>[];
      final s = PlaybackSession(
        PlayerRequest(
          detail: sample,
          lineId: fixedLine,
          episodeId: '367',
          source: FakeSource(),
          onProgress: history.add,
          preferences: const PlaybackPreferences(autoNext: true),
        ),
        factory: () => engine,
      );
      await s.start();
      await s.seek(const Duration(seconds: 51));
      engine.end();
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(s.completed, isFalse);
      expect(s.advanceSeconds, isNull);
      s.dispose();
      expect(history.where((p) => p.completed), isEmpty);
    },
  );

  test(
    'a truncated reopened fragment never becomes a reusable response',
    () async {
      int calls = 0;
      final (g, segments) = await open((u, _, r) async {
        if (!u.path.endsWith('/8.ts')) return data(u);
        calls++;
        if (calls == 1)
          return MediaResponse(
            u,
            200,
            Stream.value(_payload.sublist(0, 402)),
            length: _payload.length,
          );
        return data(u);
      }, cut: true);
      await read(segments.first);
      expect(
        g.viewAt(
          const Duration(seconds: 33),
          currentOrigin: Duration.zero,
          duration: const Duration(seconds: 40),
        ),
        isNotNull,
      );
      await expectLater(read(segments[8]), throwsA(isA<HttpException>()));
      expect(await read(segments[8]), _payload);
      expect(await read(segments[8]), _payload);
      expect(calls, 2);
    },
  );

  test(
    'an aborted probe leaves its current verified transfer for the next reader',
    () async {
      final sendTail = Completer<void>();
      int count = 0;
      final (g, segments) = await open((u, _, r) async {
        if (!u.path.endsWith('/8.ts')) return data(u);
        count++;
        Stream<List<int>> chunks() async* {
          yield _payload.sublist(0, 402);
          await sendTail.future;
          yield _payload.sublist(402);
        }

        return MediaResponse(u, 200, chunks(), length: _payload.length);
      }, cut: true);
      await read(segments.first);
      expect(
        g.viewAt(
          const Duration(seconds: 33),
          currentOrigin: Duration.zero,
          duration: const Duration(seconds: 40),
        ),
        isNotNull,
      );
      final first = await get(segments[8]);
      expect(await first.first.timeout(const Duration(seconds: 2)), isNotEmpty);
      final consumer = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => consumer.close(force: true));
      final next = await (await consumer.getUrl(segments[8]))
          .close()
          .timeout(const Duration(seconds: 2));
      final reading = next.expand((x) => x).toList();
      sendTail.complete();
      expect(await reading, _payload);
      expect(count, 1);
    },
  );

  test('a second native probe joins a partially read fragment in the same VOD view', () async {
    final waiting = Completer<void>(), ready = Completer<void>();
    int gets = 0;
    final (g, segments) = await open((uri, hosts, range) async {
      if (uri.path != '/8.ts') return data(uri);
      gets++;
      Stream<List<int>> payload() async* {
        yield _payload.sublist(0, 402);
        if (!ready.isCompleted) ready.complete();
        await waiting.future;
        yield _payload.sublist(402);
      }

      return MediaResponse(uri, 200, payload(), length: _payload.length);
    }, cut: true);
    await read(segments.first);
    expect(
      g.viewAt(
        const Duration(seconds: 33),
        currentOrigin: Duration.zero,
        duration: const Duration(seconds: 40),
      ),
      isNotNull,
    );
    final one = read(segments[8]);
    await ready.future;
    final received = Completer<int>();
    final second = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => second.close(force: true));
    final two = (await second.getUrl(segments[8]))
        .close()
        .then((response) async {
          final out = <int>[];
          await for (final chunk in response) {
            out.addAll(chunk);
            if (!received.isCompleted && out.length >= 402)
              received.complete(out.length);
          }
          return out;
        });
    try {
      final size = await received.future.timeout(
        const Duration(seconds: 2),
        onTimeout: () => 0,
      );
      expect(size, 402);
      expect(gets, 1);
    } finally {
      waiting.complete();
    }
    expect(await one, _payload);
    expect(await two, _payload);
    expect(await read(segments[8]), _payload);
    expect(gets, 1);
  });
}
