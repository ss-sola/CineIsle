import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

void main() {
  final cdn = Uri.parse('https://cdn.example.org/videos/master.m3u8');
  final main = MediaTarget(
    type: 'hls',
    url: Uri.parse('https://media.example.org/main.m3u8'),
  );
  final mp4 = <int>[0, 0, 0, 24, ...ascii.encode('ftypisom'), 0, 0, 0, 0];
  late HttpClient viewer;
  setUp(() => viewer = HttpClient()..findProxy = ((uri) => 'DIRECT'));
  tearDown(() => viewer.close(force: true));
  Future<MediaGateway> start(
    MediaFetch source, {
    void Function(String)? report,
  }) async {
    final broker = await MediaGateway.open(
      sourceManifest,
      fetch: source,
      onFailure: report,
    );
    addTearDown(broker.close);
    return broker;
  }

  Future<HttpClientResponse> get(
    Uri uri, {
    String? range,
    String? origin,
  }) async {
    final request = await viewer.getUrl(uri);
    if (range != null) request.headers.set('range', range);
    if (origin != null) request.headers.set('origin', origin);
    return request.close();
  }

  Future<String> read(Uri uri) async {
    final response = await get(uri);
    expect(response.statusCode, 200);
    return utf8.decoder.bind(response).join();
  }

  test('gateway records real HTTP status without leaking signed paths or emitting every healthy segment', () async {
    final events = <RuntimeEvent>[];
    final g = await start(
      (u, hosts, range) async =>
          MediaResponse(u, 403, const Stream.empty(), length: 0),
    );
    final entry = g.expose(
      main,
      diagnostics: RuntimeTrace(events.add).forLine(3),
    );
    final response = await get(entry);
    await response.drain<void>();
    expect(response.statusCode, 403);
    expect(events.single.stage, RuntimeStage.playlist);
    expect(events.single.line, 3);
    expect(events.single.status, 403);
    expect(events.single.code, 'ACCESS_DENIED');
    expect(events.single.level, LogLevel.error);
  });

  const shortVod =
      '#EXTM3U\n#EXTINF:3,\nfirst.ts\n#EXTINF:3,\nsecond.ts\n#EXTINF:3,\nthird.ts\n#EXT-X-ENDLIST\n';
  const masterOne = '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=700000\nchild.m3u8\n';

  const withBreak =
      '#EXTM3U\n#EXT-X-TARGETDURATION:5\n#EXTINF:5,\nshow/p72.ts?v=72\n#EXTINF:4,\nshow/p73.ts\n'
      '#EXT-X-DISCONTINUITY\n#EXTINF:3,\nspot/b0.ts\n#EXTINF:4,\nspot/b1.ts\n'
      '#EXT-X-DISCONTINUITY\n#EXTINF:2,\nshow/p74.ts\n#EXTINF:5,\nshow/p75.ts\n#EXT-X-ENDLIST\n';

  for (final skip in [true, false]) {
    for (final master in [false, true]) {
      test(
        'resume reads each required manifest once (master=$master skip=$skip)',
        () async {
          final calls = <String>[];
          final g = await MediaGateway.open(
            sourceManifest,
            skipAds: skip,
            fetch: (uri, hosts, range) async {
              calls.add(uri.path);
              return MediaResponse(
                uri,
                200,
                Stream.value(
                  utf8.encode(
                    master && uri == main.url ? masterOne : withBreak,
                  ),
                ),
              );
            },
          );
          addTearDown(g.close);
          final entry = g.expose(main, startNow: true);
          final saved = skip ? 21 : 14;
          final adjusted = await g.resumeAt(
            Duration(seconds: saved),
            Duration(seconds: skip ? 23 : 16),
          );
          expect(adjusted, Duration(seconds: skip ? 14 : 21));
          final root = await read(entry);
          final body = master
              ? await read(
                  Uri.parse(
                    root.split('\n').singleWhere((e) => e.startsWith('http:')),
                  ),
                )
              : root;
          expect('#EXTINF:'.allMatches(body), hasLength(skip ? 4 : 6));
          expect(calls, ['/main.m3u8', if (master) '/child.m3u8']);
        },
      );
    }
  }

  for (final skip in [true, false]) {
    test('filtered child index and playback agree, skip=$skip', () async {
      final calls = <String>[];
      final g = await MediaGateway.open(
        sourceManifest,
        skipAds: skip,
        fetch: (uri, hosts, range) async {
          calls.add(uri.path);
          final body = uri == main.url
              ? masterOne
              : uri.path.endsWith('m3u8')
              ? withBreak
              : uri.path;
          return MediaResponse(uri, 200, Stream.value(utf8.encode(body)));
        },
      );
      addTearDown(g.close);
      expect(await g.prepareVodIndex(main), isTrue);
      expect(calls, ['/main.m3u8', '/child.m3u8']);
      final root = await read(g.expose(main, startNow: true));
      final child = Uri.parse(
        root.split('\n').singleWhere((s) => s.startsWith('http:')),
      );
      final list = await read(child);
      expect(list.contains('DISCONTINUITY'), !skip);
      expect(list, isNot(contains('example.org')));
      expect(list, isNot(contains('?v=')));
      final urls = list
          .split('\n')
          .where((s) => s.startsWith('http:'))
          .map(Uri.parse);
      expect(urls, hasLength(skip ? 4 : 6));
      final names = <String>[];
      for (final url in urls) {
        names.add(await read(url));
      }
      expect(names, [
        '/show/p72.ts',
        '/show/p73.ts',
        if (!skip) ...['/spot/b0.ts', '/spot/b1.ts'],
        '/show/p74.ts',
        '/show/p75.ts',
      ]);
      expect(
        calls.where((v) => v.startsWith('/spot/')),
        hasLength(skip ? 0 : 2),
      );
      expect(calls.where((v) => v.endsWith('m3u8')), hasLength(2));
    });
  }
  test(
    'multiple variants and separate audio cannot independently shorten a track',
    () async {
      final g = await start((uri, hosts, range) async {
        final root =
            '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="sound",NAME="main",URI="snd.m3u8"\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=800000,AUDIO="sound"\nvid.m3u8\n';
        return MediaResponse(
          uri,
          200,
          Stream.value(utf8.encode(uri == main.url ? root : withBreak)),
        );
      });
      final root = await read(g.expose(main));
      final list = await read(
        Uri.parse(root.split('\n').singleWhere((s) => s.startsWith('http:'))),
      );
      expect('#EXTINF:'.allMatches(list), hasLength(6));
    },
  );
  test('countdown only reads the two lists, playback reuses both', () async {
    final calls = <String>[];
    final g = await start((uri, hosts, range) async {
      calls.add(uri.path);
      final body = uri == main.url
          ? masterOne
          : shortVod.replaceFirst(
              '#EXTM3U',
              '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXT-X-KEY:METHOD=AES-128,URI="sample.key"',
            );
      return MediaResponse(uri, 200, Stream.value(utf8.encode(body)));
    });
    expect(await g.prepareVodIndex(main), isTrue);
    expect(calls, ['/main.m3u8', '/child.m3u8']);
    final root = await read(
      g.expose(main, startNow: true, parallelStart: true),
    );
    final child = Uri.parse(
      root.split('\n').singleWhere((s) => s.startsWith('http:')),
    );
    expect(await read(child), contains('#EXT-X-ENDLIST'));
    expect(calls, ['/main.m3u8', '/child.m3u8']);
  });
  test('never guesses decoder stream selection or issues a speculative live reload', () async {
    final calls = <String>[];
    final g = await start((uri, hosts, range) async {
      calls.add(uri.path);
      return MediaResponse(
        uri,
        200,
        Stream.value(
          utf8.encode(
            '${masterOne}#EXT-X-STREAM-INF:BANDWIDTH=300000\nother.m3u8\n',
          ),
        ),
      );
    });
    expect(await g.prepareVodIndex(main), isTrue);
    expect(calls, ['/main.m3u8']);
    final live = await start((uri, hosts, range) async {
      calls.add('live');
      return MediaResponse(
        uri,
        200,
        Stream.value(utf8.encode(shortVod.replaceFirst('#EXT-X-ENDLIST', ''))),
      );
    });
    expect(await live.prepareVodIndex(main), isFalse);
    expect(calls, ['/main.m3u8', 'live']);
  });
  test(
    'countdown ignores expiring targets, direct files, and closed gateways',
    () async {
      int count = 0;
      final g = await start((uri, hosts, range) async {
        count++;
        throw const SourceException('UNAVAILABLE');
      });
      expect(
        await g.prepareVodIndex(
          MediaTarget(
            type: 'hls',
            url: main.url,
            expiresAt: DateTime.now().add(const Duration(seconds: 4)),
          ),
        ),
        isFalse,
      );
      expect(
        await g.prepareVodIndex(
          MediaTarget(type: 'mp4', url: main.url.resolve('movie.mp4')),
        ),
        isFalse,
      );
      await g.close();
      expect(await g.prepareVodIndex(main), isFalse);
      expect(count, 0);
    },
  );
  test(
    'closing during list preparation cannot leave a reusable result',
    () async {
      final blocked = Completer<void>();
      final began = Completer<void>();
      final g = await start((uri, hosts, range) async {
        began.complete();
        await blocked.future;
        return MediaResponse(uri, 200, Stream.value(utf8.encode(shortVod)));
      });
      final preparing = g.prepareVodIndex(main);
      await began.future;
      await g.close();
      blocked.complete();
      expect(await preparing, isFalse);
    },
  );
  test(
    'play joins the countdown variant still in flight exactly once',
    () async {
      final calls = <String>[];
      final blocked = Completer<void>(), began = Completer<void>();
      final g = await start((uri, hosts, range) async {
        calls.add(uri.path);
        if (uri != main.url) {
          if (!began.isCompleted) began.complete();
          await blocked.future;
        }
        return MediaResponse(
          uri,
          200,
          Stream.value(utf8.encode(uri == main.url ? masterOne : shortVod)),
        );
      });
      final warm = g.prepareVodIndex(main);
      await began.future;
      final root = await read(
        g.expose(main, startNow: true, parallelStart: true),
      );
      final child = Uri.parse(
        root.split('\n').singleWhere((s) => s.startsWith('http:')),
      );
      final actual = read(child);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      blocked.complete();
      expect(await actual, contains('#EXT-X-ENDLIST'));
      expect(await warm, isTrue);
      expect(calls, ['/main.m3u8', '/child.m3u8']);
    },
  );
  test('playing while the root is loading delegates variant selection to the decoder', () async {
    final calls = <String>[];
    final blocked = Completer<void>(), began = Completer<void>();
    final g = await start((uri, hosts, range) async {
      calls.add(uri.path);
      if (!began.isCompleted) began.complete();
      await blocked.future;
      return MediaResponse(uri, 200, Stream.value(utf8.encode(masterOne)));
    });
    final warm = g.prepareVodIndex(main);
    await began.future;
    final actual = read(g.expose(main, startNow: true, parallelStart: true));
    blocked.complete();
    expect(await actual, contains('#EXT-X-STREAM-INF'));
    expect(await warm, isTrue);
    expect(calls, ['/main.m3u8']);
  });
  for (final code in [401, 403, 429]) {
    test(
      'countdown variant refusal $code cannot cause a duplicate request at playback',
      () async {
        final calls = <String>[];
        final g = await start((uri, hosts, range) async {
          calls.add(uri.path);
          return MediaResponse(
            uri,
            uri == main.url ? 200 : code,
            Stream.value(utf8.encode(masterOne)),
          );
        });
        expect(await g.prepareVodIndex(main), isFalse);
        expect(g.preparedRefusal, isTrue);
        final root = await read(
          g.expose(main, startNow: true, parallelStart: true),
        );
        final child = Uri.parse(
          root.split('\n').singleWhere((s) => s.startsWith('http:')),
        );
        final playback = await get(child);
        expect(playback.statusCode, code);
        await playback.drain<void>();
        expect(calls, ['/main.m3u8', '/child.m3u8']);
      },
    );
  }
  test('one adjacent short fragment opens with the requested first part, exactly once', () async {
    final requests = <String>[];
    final blocked = Completer<void>();
    final ready = Completer<void>();
    final gateway = await start((uri, hosts, range) async {
      if (uri == main.url)
        return MediaResponse(
          uri,
          200,
          Stream.value(
            utf8.encode(
              shortVod
                  .replaceFirst('#EXTM3U', '#EXTM3U\n#EXT-X-DISCONTINUITY')
                  .replaceFirst('third.ts', '#EXT-X-DISCONTINUITY\nthird.ts'),
            ),
          ),
        );
      requests.add(uri.path);
      if (uri.path.endsWith('first.ts')) await blocked.future;
      if (uri.path.endsWith('second.ts')) ready.complete();
      return MediaResponse(uri, 200, Stream.value(mp4));
    });
    final list = await read(
      gateway.expose(main, startNow: true, parallelStart: true),
    );
    final parts = list
        .split('\n')
        .where((s) => s.startsWith('http:'))
        .map(Uri.parse)
        .toList();
    expect(requests, isEmpty);
    final first = get(parts[0]);
    await ready.future.timeout(const Duration(seconds: 2));
    expect(requests, ['/first.ts', '/second.ts']);
    blocked.complete();
    await (await first).drain<void>();
    final second = await get(parts[1]);
    expect(await second.expand((e) => e).toList(), mp4);
    expect(requests, ['/first.ts', '/second.ts']);
    gateway.endStartup();
    await (await get(parts[2])).drain<void>();
    expect(requests.last, '/third.ts');
  });
  test(
    'no extra requests on live, long, ranged, discontinuous or non-start reads',
    () async {
      for (final row in [
        (shortVod, false, null, 0),
        (shortVod, true, 'bytes=1-', 0),
        (shortVod, true, null, 1),
        (shortVod.replaceFirst('#EXT-X-ENDLIST', ''), true, null, 0),
        (shortVod.replaceFirst('#EXTINF:3,', '#EXTINF:12,'), true, null, 0),
        (
          shortVod.replaceFirst(
            '#EXTINF:3,\nsecond.ts',
            '#EXTINF:12,\nsecond.ts',
          ),
          true,
          null,
          0,
        ),
        (
          shortVod.replaceFirst('first.ts', '#EXT-X-GAP\nfirst.ts'),
          true,
          null,
          0,
        ),
        (
          shortVod.replaceFirst(
            'first.ts',
            '#EXT-X-START:TIME-OFFSET=3\nfirst.ts',
          ),
          true,
          null,
          0,
        ),
        (
          shortVod.replaceFirst('first.ts', '#EXT-X-BYTERANGE:400@0\nfirst.ts'),
          true,
          null,
          0,
        ),
        (
          shortVod.replaceFirst('second.ts', '#EXT-X-DISCONTINUITY\nsecond.ts'),
          true,
          null,
          0,
        ),
      ]) {
        int hits = 0;
        final gateway = await start((uri, hosts, range) async {
          if (uri == main.url)
            return MediaResponse(uri, 200, Stream.value(utf8.encode(row.$1)));
          hits++;
          return MediaResponse(uri, 200, Stream.value(mp4));
        });
        final list = await read(
          gateway.expose(main, startNow: true, parallelStart: row.$2),
        );
        final parts = list
            .split('\n')
            .where((s) => s.startsWith('http:'))
            .map(Uri.parse)
            .toList();
        await (await get(parts[row.$4], range: row.$3)).drain<void>();
        expect(hits, 1, reason: '$row');
      }
    },
  );
  test('speculative response still passes origin checks and an unused read gets cancelled', () async {
    for (final use in [true, false]) {
      var calls = 0;
      final cancelled = Completer<void>();
      final gateway = await start((uri, hosts, range) async {
        if (uri == main.url)
          return MediaResponse(uri, 200, Stream.value(utf8.encode(shortVod)));
        if (uri.path == '/second.ts') {
          calls++;
          final content = StreamController<List<int>>(
            onCancel: () {
              if (!cancelled.isCompleted) cancelled.complete();
            },
          );
          return MediaResponse(
            Uri.parse('https://private.internal/hidden.ts'),
            200,
            content.stream,
          );
        }
        return MediaResponse(uri, 200, Stream.value(mp4));
      });
      final list = await read(
        gateway.expose(main, startNow: true, parallelStart: true),
      );
      final parts = list
          .split('\n')
          .where((s) => s.startsWith('http:'))
          .map(Uri.parse)
          .toList();
      await (await get(parts.first)).drain<void>();
      if (use) {
        final resp = await get(parts[1]);
        expect(resp.statusCode, 403);
        await resp.drain<void>();
      } else {
        gateway.giveWay();
      }
      await cancelled.future.timeout(const Duration(seconds: 2));
      expect(calls, 1);
    }
  });

  test(
    'a repeated decoder probe cannot repeat a denied entry request',
    () async {
      for (final code in [401, 403, 429]) {
        int count = 0;
        final broker = await start((uri, hosts, range) async {
          count++;
          return MediaResponse(uri, code, const Stream.empty());
        });
        final local = broker.expose(main, startNow: true);
        for (int i = 0; i < 3; i++) {
          final resp = await get(local);
          expect(resp.statusCode, code);
          await resp.drain<void>();
        }
        expect(count, 1);
        expect(broker.deniedEntry, code == 429 ? null : main.url);
      }
    },
  );

  const vod = '#EXTM3U\n#EXTINF:8,\nvideo.ts\n#EXT-X-ENDLIST\n';
  test('startup and simultaneous probes share a checked list but never segment bytes', () async {
    final ready = Completer<void>();
    var requests = 0, segments = 0;
    final gateway = await start((uri, hosts, range) async {
      if (uri == main.url) {
        requests++;
        await ready.future;
        return MediaResponse(uri, 200, Stream.value(utf8.encode(vod)));
      }
      segments++;
      return MediaResponse(uri, 200, Stream.value(mp4));
    });
    final url = gateway.expose(main, startNow: true);
    expect(requests, 1);
    final a = read(url), b = read(url);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(requests, 1);
    ready.complete();
    final lists = await Future.wait([a, b, read(url)]);
    expect(lists.toSet(), hasLength(1));
    expect(lists.first, isNot(contains('video.ts')));
    expect(requests, 1);
    expect(segments, 0);
    final part = Uri.parse(lists.first.split('\n')[2]);
    for (int n = 0; n < 2; n++) {
      final response = await get(part);
      await response.drain<void>();
    }
    expect(segments, 2);
  });

  test('master probes share responses, live media and temporary failures do not get cached', () async {
    var attempts = 0;
    final gateway = await start((uri, hosts, range) async {
      ++attempts;
      if (attempts == 1) return MediaResponse(uri, 503, const Stream.empty());
      return MediaResponse(
        uri,
        200,
        Stream.value(
          utf8.encode(
            uri == main.url
                ? '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=8000\nlive.m3u8\n'
                : '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:$attempts\n#EXTINF:3,\npart.ts\n',
          ),
        ),
      );
    });
    final parent = gateway.expose(main, startNow: true);
    final denied = await get(parent);
    expect(denied.statusCode, 503);
    await denied.drain<void>();
    expect(attempts, 1);
    final list = await read(parent);
    expect(await read(parent), list);
    expect(attempts, 2);
    final child = Uri.parse(list.split('\n')[2]);
    final first = await read(child);
    expect(await read(child), isNot(first));
    expect(attempts, 4);
  });

  test('bad nested URL fails both primed and subsequent requests without reaching the foreign origin', () async {
    final errors = <String>[];
    var requests = 0;
    final gateway = await start((uri, hosts, range) async {
      requests++;
      expect(uri, main.url);
      return MediaResponse(
        uri,
        200,
        Stream.value(
          utf8.encode(vod.replaceFirst('video.ts', 'https://router.lan/x.ts')),
        ),
      );
    }, report: errors.add);
    final url = gateway.expose(main, startNow: true);
    for (final _ in [0, 1]) {
      final reply = await get(url);
      expect(reply.statusCode, 403);
      await reply.drain<void>();
    }
    // Both local requests must fail, with only one fetch of the bad
    // document. Never turn a policy rejection into an expiring URL retry.
    expect(requests, 1);
    expect(gateway.deniedEntry, isNull);
    expect(errors, ['POLICY_DENIED', 'POLICY_DENIED']);
    await gateway.close();
    final retry = await start((uri, hosts, range) async {
      expect(uri, main.url);
      requests++;
      return MediaResponse(uri, 200, Stream.value(utf8.encode(vod)));
    });
    final corrected = await read(retry.expose(main, startNow: true));
    expect(corrected, contains('#EXT-X-ENDLIST'));
    expect(requests, 2);
  });

  test('a custom HTTPS segment port works on a rotating CDN only for segments', () {
    final base = Uri.parse('https://media.example.org/clip.m3u8');
    final allowed = {'https://cdn.example.org:65'};
    final calls = <Resource>[];
    Uri local(Resource r) {
      calls.add(r);
      return Uri.parse('http://127.0.0.1/test.ts');
    }

    const data =
        '#EXTM3U\n#EXTINF:4,\nhttps://cdn.example.org:65/x.ts\n#EXT-X-ENDLIST\n';
    expect(
      () => rewritePlaylist(data, base, local),
      throwsA(isA<SourceException>()),
    );
    expect(
      rewritePlaylist(data, base, local, segmentOrigins: allowed),
      contains('test.ts'),
    );
    expect(calls.single.uri.port, 65);
    expect(
      rewritePlaylist(
        data.replaceFirst('cdn.', 'different.'),
        base,
        local,
        segmentOrigins: allowed,
      ),
      contains('test.ts'),
    );
    expect(calls.last.uri.host, 'different.example.org');
    for (final bad in [
      data.replaceFirst(':65/', ':66/'),
      data.replaceFirst('https:', 'file:'),
      data.replaceFirst('https:', 'http:'),
      data.replaceFirst('cdn.', 'x@cdn.'),
      data.replaceFirst('#EXTINF:4,', '#EXT-X-STREAM-INF:BANDWIDTH=32'),
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="https://cdn.example.org:65/k"\nx.ts\n',
    ]) {
      expect(
        () => rewritePlaylist(bad, base, local, segmentOrigins: allowed),
        throwsA(isA<SourceException>()),
      );
    }
    expect(calls, hasLength(2));
  });

  test('a reviewed replica can replace a failed first connection and retain the same range', () async {
    final calls = <(String, String?)>[];
    final broker = await MediaGateway.open(
      sourceManifest,
      builtIn: true,
      replicaFor: (url) => url.replace(host: 'cdn.example.org'),
      fetch: (uri, allowed, range) async {
        calls.add((uri.host, range));
        if (uri.host == 'media.example.org')
          throw const SocketException('offline');
        return MediaResponse(
          uri,
          206,
          Stream.value(mp4),
          length: mp4.length,
          contentRange: 'bytes 0-15/16',
        );
      },
    );
    addTearDown(broker.close);
    final local = broker.expose(good);
    for (var i = 0; i < 2; i++) {
      final result = await get(local, range: 'bytes=0-15');
      expect(result.statusCode, 206);
      await result.drain<void>();
    }
    expect(calls, [
      ('media.example.org', 'bytes=0-15'),
      ('cdn.example.org', 'bytes=0-15'),
      ('cdn.example.org', 'bytes=0-15'),
    ]);
  });
  test('no retry on authentication, throttling, signed URLs or an untrusted manifest', () async {
    for (final row in [
      (401, true, false),
      (403, true, false),
      (429, true, false),
      (503, false, false),
      (502, true, true),
    ]) {
      final seen = <String>[];
      final broker = await MediaGateway.open(
        sourceManifest,
        builtIn: row.$2,
        replicaFor: (url) => url.replace(host: 'cdn.example.org'),
        fetch: (uri, allowed, range) async {
          seen.add(uri.host);
          return MediaResponse(uri, row.$1, const Stream.empty());
        },
      );
      addTearDown(broker.close);
      final url = row.$3 ? good.url.replace(query: 'x=synthetic') : good.url;
      final result = await get(
        broker.expose(MediaTarget(url: url, type: 'mp4')),
      );
      await result.drain<void>();
      expect(seen, ['media.example.org']);
    }
  });
  test(
    'a mirror must preserve the original path and use a public HTTPS origin',
    () async {
      for (final alt in [
        good.url.replace(host: 'other.local'),
        good.url.replace(host: '127.0.0.1'),
        good.url.replace(path: '/different.mp4'),
      ]) {
        var called = false;
        final broker = await MediaGateway.open(
          sourceManifest,
          builtIn: true,
          replicaFor: (url) => alt,
          fetch: (uri, hosts, range) async {
            called = true;
            throw StateError('unexpected');
          },
        );
        addTearDown(broker.close);
        final r = await get(broker.expose(good));
        await r.drain<void>();
        expect(r.statusCode, 403);
        expect(called, isFalse);
      }
    },
  );

  test(
    'redirected HLS base and child playlists rewrite every external URL',
    () async {
      final hits = <Uri>[];
      final broker = await start((uri, hosts, range) async {
        hits.add(uri);
        if (uri == main.url)
          return MediaResponse(
            cdn,
            200,
            Stream.value(
              utf8.encode(
                '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,URI="audio.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=200000\nvideo.m3u8?sig=temporary\n',
              ),
            ),
          );
        if (uri.path.endsWith('.m3u8'))
          return MediaResponse(
            uri,
            200,
            Stream.value(
              utf8.encode(
                '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\nclip.ts\n#EXT-X-ENDLIST\n',
              ),
            ),
          );
        return MediaResponse(uri, 200, Stream.value(mp4));
      });
      final local = broker.expose(main);
      expect(local.host, '127.0.0.1');
      final parent = await read(local);
      expect(parent, isNot(contains('temporary')));
      expect(parent, isNot(contains('example.org')));
      expect(RegExp('127.0.0.1').allMatches(parent).length, 2);
      final child = Uri.parse(
        parent.split('\n').firstWhere((v) => v.startsWith('http:')),
      );
      final body = await read(child);
      expect(hits.last, cdn.resolve('video.m3u8?sig=temporary'));
      expect(body, isNot(contains('init.mp4')));
      final segment = Uri.parse(
        body.split('\n').firstWhere((v) => v.startsWith('http:')),
      );
      final data = await (await get(segment)).expand((chunk) => chunk).toList();
      expect(data, mp4);
      expect(hits.last, cdn.resolve('clip.ts'));
    },
  );
  test('refuse local files, private endpoints and disguised nested playlist resources', () async {
    for (final entry in [
      'file:///unauthorized.ts',
      'data:application/octet-stream,invalid',
      'https://other.local/clip.ts',
      'https://127.0.0.1/clip.ts',
      'https://[::1]/clip.ts',
      'https://192.168.1.1/clip.ts',
      'https://host.home.arpa/clip.ts',
      'https://example.net:8123/clip.ts',
      '#EXT-X-MAP:URI="http://127.0.0.1/clip.ts"',
      '#EXT-X-MEDIA:TYPE=AUDIO,URI="https://other.internal/sub.m3u8"',
      '#EXT-X-DEFINE:NAME="target",VALUE="nested"',
      '#EXT-X-KEY:METHOD=AES-128,URI="file:///not-a-key"',
    ]) {
      var calls = 0;
      final broker = await start((uri, hosts, range) async {
        calls++;
        return MediaResponse(
          uri,
          200,
          Stream.value(utf8.encode('#EXTM3U\n$entry\n')),
        );
      });
      final response = await get(broker.expose(main));
      await response.drain<void>();
      expect(response.statusCode, 403);
      expect(calls, 1);
    }
  });
  test(
    'a redirect cannot turn an approved stream into a private target',
    () async {
      final broker = await start(
        (uri, hosts, range) async => MediaResponse(
          Uri.parse('https://other.local/v.mp4'),
          200,
          Stream.value(mp4),
        ),
      );
      final r = await get(broker.expose(good));
      await r.drain<void>();
      expect(r.statusCode, 403);
    },
  );
  test('a rotating MP4 host and a public cross-host redirect play through the gateway', () async {
    final url = Uri.parse('https://first.example.net/a.mp4?session=synthetic');
    final redirected = Uri.parse('https://second.example.net/b.mp4');
    final broker = await start((uri, hosts, range) async {
      expect(uri, url);
      expect(hosts, [url.host]);
      return MediaResponse(redirected, 200, Stream.value(mp4));
    });
    final local = broker.expose(MediaTarget(type: 'mp4', url: url));
    expect(local.host, '127.0.0.1');
    expect(local.toString(), isNot(contains('synthetic')));
    final result = await get(local);
    expect(result.statusCode, 200);
    expect(await result.expand((chunk) => chunk).toList(), mp4);
  });

  test('unlisted master, variants, init files, keys and segments stay inside one session', () async {
    final requested = <Uri>[];
    final target = MediaTarget(
      type: 'hls',
      url: Uri.parse('https://first.public.example.net/m.m3u8'),
    );
    final broker = await start((uri, hosts, range) async {
      requested.add(uri);
      final data = switch (uri.host) {
        'first.public.example.net' => utf8.encode(
          '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=240000\nhttps://level.public.example.org/m.m3u8\n',
        ),
        'level.public.example.org' => utf8.encode(
          '#EXTM3U\n#EXT-X-MAP:URI="https://init.public.example.com/v.m4s"\n#EXT-X-KEY:METHOD=AES-128,URI="https://keys.public.example.net/data"\n#EXTINF:4,\nhttps://part.public.example.org/v.ts\n#EXT-X-ENDLIST\n',
        ),
        _ => mp4,
      };
      return MediaResponse(uri, 200, Stream.value(data));
    });
    final parent = await read(broker.expose(target));
    final child = await read(Uri.parse(parent.split('\n')[2]));
    expect(child, isNot(contains('public.example')));
    final resources = RegExp(
      r'http://127\.0\.0\.1:[0-9]+/[A-Za-z0-9_-]+/[0-9]+\.[a-z0-9]+',
    ).allMatches(child);
    expect(resources, hasLength(3));
    for (final m in resources) {
      final resp = await get(Uri.parse(m[0]!));
      expect(resp.statusCode, 200);
      await resp.drain<void>();
    }
    expect(requested, hasLength(5));
    expect(
      () => broker.subtitle(
        Uri.parse('https://new.public.example.org/track.vtt'),
      ),
      throwsA(isA<SourceException>()),
    );
  });
  test(
    'a subtitle redirect is still isolated from dynamic video delivery',
    () async {
      final broker = await start(
        (uri, hosts, range) async => MediaResponse(
          Uri.parse('https://fresh.example.org/other.vtt'),
          200,
          Stream.value(utf8.encode('WEBVTT\n')),
        ),
      );
      final track = Uri.parse('https://sub.example.org/one.vtt');
      broker.expose(
        MediaTarget(
          url: good.url,
          type: good.type,
          subtitles: [
            SubtitleTrack(language: 'en', name: 'English', url: track),
          ],
        ),
      );
      expect(
        () => broker.subtitle(Uri.parse('https://sub.example.org/other.vtt')),
        throwsA(isA<SourceException>()),
      );
      final r = await get(broker.subtitle(track));
      await r.drain<void>();
      expect(r.statusCode, 403);
    },
  );
  test(
    'first bytes validate MP4 even across chunks, preserve valid ranges',
    () async {
      final broker = await start((uri, hosts, range) async {
        expect(range, 'bytes=0-15');
        return MediaResponse(
          uri,
          206,
          Stream.fromIterable([mp4.take(3).toList(), mp4.skip(3).toList()]),
          length: 16,
          contentRange: 'bytes 0-15/32',
          mimeType: 'video/mp4',
        );
      });
      final r = await get(broker.expose(good), range: 'bytes=0-15');
      expect(r.statusCode, 206);
      expect(r.headers.value('content-range'), 'bytes 0-15/32');
      expect(await r.expand((chunk) => chunk).toList(), mp4);
    },
  );
  test('MP4 start probes verify all 12 bytes before returning the exact requested range', () async {
    final upstream = <String?>[], errors = <String>[];
    final broker = await start((uri, hosts, range) async {
      upstream.add(range);
      return MediaResponse(
        uri,
        206,
        Stream.fromIterable([mp4.sublist(0, 4), mp4.sublist(4, 12)]),
        length: 12,
        contentRange: 'bytes 0-11/16',
      );
    }, report: errors.add);
    for (final end in [0, 1, 7, 10, 11]) {
      final r = await get(broker.expose(good), range: 'bytes=0-$end');
      expect(r.statusCode, 206);
      expect(r.headers.value('content-range'), 'bytes 0-$end/16');
      expect(r.contentLength, end + 1);
      expect(await r.expand((x) => x).toList(), mp4.sublist(0, end + 1));
    }
    expect(upstream, List.filled(5, 'bytes=0-11'));
    expect(errors, isEmpty);
  });
  test('a 200 origin can still serve a short, checked probe without reading the whole movie', () async {
    int reads = 0;
    Stream<List<int>> origin() async* {
      reads++;
      yield mp4;
      reads++;
      yield [0, 1, 2, 3];
    }

    final broker = await start(
      (uri, hosts, range) async =>
          MediaResponse(uri, 200, origin(), length: 20),
    );
    final r = await get(broker.expose(good), range: 'bytes=0-1');
    expect(r.statusCode, 206);
    expect(r.contentLength, 2);
    expect(r.headers.value('content-range'), 'bytes 0-1/20');
    expect(await r.expand((x) => x).toList(), [0, 0]);
    expect(reads, 1);
  });
  test('reject invalid MP4 signatures despite tiny probe', () async {
    final broker = await start(
      (uri, hosts, range) async => MediaResponse(
        uri,
        206,
        Stream.value(List.filled(12, 0)),
        length: 12,
        contentRange: 'bytes 0-11/16',
      ),
    );
    final r = await get(broker.expose(good), range: 'bytes=0-1');
    await r.drain<void>();
    expect(r.statusCode, 415);
  });
  test(
    'reject shifted, missing, truncated, and contradictory partial headers',
    () async {
      for (final entry in <(String, String?, int)>[
        ('bytes=0-1', 'bytes 1-12/50', 12),
        ('bytes=0-1', null, 12),
        ('bytes=0-1', 'bytes 0-10/50', 11),
        ('bytes=12-15', 'bytes 0-3/50', 4),
        ('bytes=12-15', 'bytes 12-15/50', 3),
        ('bytes=12-15', 'bytes 12-15/13', 4),
        ('bytes=12-', 'bytes 13-15/16', 3),
        ('bytes=-4', 'bytes 0-3/16', 4),
      ]) {
        final b = await start(
          (uri, hosts, range) async => MediaResponse(
            uri,
            206,
            Stream.value(mp4.sublist(0, entry.$3)),
            length: entry.$3,
            contentRange: entry.$2,
          ),
        );
        final r = await get(b.expose(good), range: entry.$1);
        await r.drain<void>();
        expect(r.statusCode, 502);
      }
    },
  );
  test(
    'do not forward arbitrary paths, browser origins or malformed ranges',
    () async {
      final broker = await start(
        (uri, hosts, range) async => throw StateError('must not fetch'),
      );
      final uri = broker.expose(good);
      for (final item in [
        (await get(uri.replace(path: '/')), 404),
        (await get(uri, origin: 'https://other.example.org'), 404),
        (await get(uri, range: 'invalid'), 416),
        (await get(uri, range: 'bytes=-0'), 416),
        (await get(uri, range: 'bytes=3-1'), 416),
        (await get(uri, range: 'bytes=0-1,5-7'), 416),
        (await get(uri.replace(query: 'unexpected=1')), 404),
      ]) {
        await item.$1.drain<void>();
        expect(item.$1.statusCode, item.$2);
      }
    },
  );
  test(
    'HTML, misleading MP4 header and media access errors produce safe codes',
    () async {
      final codes = <String>[];
      for (final status in [200, 401, 403]) {
        final broker = await start(
          (uri, hosts, range) async => MediaResponse(
            uri,
            status,
            Stream.value(utf8.encode('<html>not media</html>')),
          ),
          report: codes.add,
        );
        final r = await get(broker.expose(good));
        await r.drain<void>();
        expect(r.statusCode, status == 200 ? 415 : status);
      }
      expect(codes, ['UNSUPPORTED_MEDIA', 'ACCESS_DENIED', 'ACCESS_DENIED']);
    },
  );
}
