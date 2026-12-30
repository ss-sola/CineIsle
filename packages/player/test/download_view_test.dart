import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

class _Local implements SegmentTransport {
  _Local(this.load);
  final Future<TransferResponse> Function(Uri, int?, int?) load;
  @override
  SegmentTransport? fork() => null;
  @override
  void cancel() {}
  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) => throw StateError('single');
  @override
  Future<TransferResponse> fetch(
    TransferGrant grant,
    Uri uri, {
    int? start,
    int? end,
    String? validator,
    bool fragment = false,
  }) => load(uri, start, end);
}

TransferResponse _reply(List<int> data) =>
    TransferResponse(200, data.length, Stream.value(data));
Uint8List _segment(int n) {
  final data = Uint8List(188 * 12)..fillRange(0, 188 * 12, n);
  for (int i = 0; i < data.length; i += 188) {
    data[i] = 0x47;
  }
  return data;
}

void main() {
  late Directory root;
  late DownloadQueue q;
  late MediaGateway gateway;
  late DownloadPlayback reader;
  late DownloadItem job;
  late HttpClient player;
  late Completer<void> hold;
  const timeout = Duration(seconds: 5);
  final hls = MediaTarget(
    url: Uri.parse('https://media.example.org/a.m3u8?signature=private'),
    type: 'hls',
  );
  final data = Uint8List(3200000)..setAll(4, ascii.encode('ftypisom'));
  for (int i = 16; i < data.length; i++) {
    data[i] = i % 245;
  }
  Future<void> until(bool Function() ok) async {
    final timer = Stopwatch()..start();
    while (!ok()) {
      if (timer.elapsed > timeout) fail('queue wait expired');
      await Future<void>.delayed(const Duration(milliseconds: 8));
    }
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cine-read-');
    player = HttpClient()..findProxy = (_) => 'DIRECT';
    hold = Completer<void>();
  });

  Future<Uri> begin(
    MediaTarget media,
    _Local transport, {
    MediaFetch? remote,
    bool enqueue = true,
  }) async {
    job = DownloadItem(
      sourceId: sourceManifest.id,
      videoId: sample.id,
      lineId: fixedLine,
      episodeId: episodes.first.id,
      title: 'Local sample',
      episodeLabel: '1',
      sourceName: 'Example',
    );
    q = DownloadQueue(
      root: root,
      resolve: (_) async => TransferGrant.playback(
        manifest: sourceManifest,
        url: media.url,
        format: media.type,
        media: media,
      ),
      save: (_, _) async {},
      delete: (_) async {},
      enabled: (_) => true,
      transportFactory: () => transport,
    );
    await q.initialize([]);
    reader = q.playbackFor(
      job.sourceId,
      job.videoId,
      job.lineId,
      job.episodeId,
    );
    q.prioritizePlayback(true, playing: reader);
    if (enqueue) {
      await q.enqueue(job);
      expect(await reader.target(), same(media));
    }
    gateway = await MediaGateway.open(
      sourceManifest,
      fetch:
          remote ?? (_, _, _) async => fail('unexpected second media request'),
    );
    return gateway.expose(media, download: reader);
  }

  tearDown(() async {
    if (!hold.isCompleted) hold.complete();
    player.close(force: true);
    await gateway.close();
    await q.close();
    await root.delete(recursive: true);
  });
  Future<HttpClientResponse> get(Uri url, [String? range]) async {
    final r = await player.getUrl(url);
    if (range != null) r.headers.set('range', range);
    return r.close().timeout(timeout);
  }

  Future<Uint8List> bytes(HttpClientResponse response) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  test('HLS plays a verified segment while later workers are blocked, then reads the final file', () async {
    const list =
        '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\n1.ts\n#EXTINF:2,\n2.ts\n#EXT-X-ENDLIST\n';
    final reads = <String>[];
    final uri = await begin(
      hls,
      _Local((u, _, _) async {
        reads.add(u.path);
        if (u == hls.url) return _reply(utf8.encode(list));
        if (u.path == '/2.ts') await hold.future;
        return _reply(_segment(u.path == '/1.ts' ? 1 : 2));
      }),
    );
    final text = utf8.decode(await bytes(await get(uri)));
    expect(text, isNot(contains('private')));
    expect(text, isNot(contains('media.example.org')));
    final parts = const LineSplitter()
        .convert(text)
        .where((v) => v.startsWith('http:'))
        .map(Uri.parse)
        .toList();
    expect(parts, hasLength(2));
    expect(await bytes(await get(parts[0])), _segment(1));
    expect(job.state, DownloadState.downloading);
    expect(job.partsDone, 1);
    expect(gateway.currentDownload, same(job));
    hold.complete();
    await until(() => q.runningCount == 0);
    expect(job.state, DownloadState.completed);
    expect(
      await bytes(await get(parts[1], 'bytes=9-31')),
      _segment(2).sublist(9, 32),
    );
    expect(gateway.currentDownload, isNull);
    expect(reads, unorderedEquals(['/a.m3u8', '/1.ts', '/2.ts']));
  });

  test('a download starting after playback also serves HLS, while pause restores network reads', () async {
    const list =
        '#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\n1.ts\n#EXTINF:2,\n2.ts\n#EXT-X-ENDLIST\n';
    final remote = <String>[];
    final uri = await begin(
      hls,
      _Local((u, _, _) async {
        if (u == hls.url) return _reply(utf8.encode(list));
        if (u.path == '/2.ts') await hold.future;
        return _reply(_segment(1));
      }),
      enqueue: false,
      remote: (u, _, _) async {
        remote.add(u.path);
        return MediaResponse(
          u,
          200,
          Stream.value(u == hls.url ? utf8.encode(list) : _segment(2)),
        );
      },
    );
    final text = utf8.decode(await bytes(await get(uri)));
    final parts = const LineSplitter()
        .convert(text)
        .where((v) => v.startsWith('http:'))
        .map(Uri.parse)
        .toList();
    await q.enqueue(job);
    await until(() => job.partsDone == 1);
    expect(await bytes(await get(parts[0])), _segment(1));
    expect(remote, ['/a.m3u8']);
    final paused = q.pause(job.id);
    hold.complete();
    await paused;
    expect(await bytes(await get(parts[1])), _segment(2));
    expect(job.state, DownloadState.paused);
    expect(remote, ['/a.m3u8', '/2.ts']);
  });

  test('MP4 handles short probe, range crossing two pieces, suffix and completed reads', () async {
    final downloads = <int>[];
    final url = await begin(
      good,
      _Local((u, s, e) async {
        if (e != 65535) downloads.add(s!);
        if (s == 1600000) await hold.future;
        return TransferResponse(
          206,
          e! - s! + 1,
          Stream.value(data.sublist(s, e + 1)),
          etag: '"same"',
          range: 'bytes $s-$e/${data.length}',
        );
      }),
    );
    await until(() => job.partsDone == 3);
    final probe = await get(url, 'bytes=0-1');
    expect(probe.statusCode, 206);
    expect(probe.headers.value('content-range'), 'bytes 0-1/3200000');
    expect(await bytes(probe), data.sublist(0, 2));
    final joined = await get(url, 'bytes=799860-1410000');
    expect(
      joined.headers.value('content-range'),
      'bytes 799860-1410000/3200000',
    );
    expect(await bytes(joined), data.sublist(799860, 1410001));
    expect(
      await bytes(await get(url, 'bytes=-34')),
      data.sublist(data.length - 34),
    );
    expect(job.state, DownloadState.downloading);
    hold.complete();
    await until(() => q.runningCount == 0);
    expect(
      await bytes(await get(url, 'bytes=1600120-1600150')),
      data.sublist(1600120, 1600151),
    );
    expect(downloads, unorderedEquals([0, 800000, 1600000, 2400000]));
  });

  for (final ranges in [true, false]) {
    test(
      'a growing MP4 falls back after pause without duplicating the prefix, ranges=$ranges',
      () async {
        final input = StreamController<List<int>>();
        final requests = <String?>[];
        final url = await begin(
          good,
          _Local(
            (u, s, e) async => TransferResponse(
              200,
              data.length,
              input.stream,
              etag: '"same"',
            ),
          ),
          remote: (u, _, range) async {
            requests.add(range);
            if (!ranges)
              return MediaResponse(
                u,
                200,
                Stream.fromIterable([
                  data.sublist(0, 2700),
                  data.sublist(2700, 4500),
                  data.sublist(4500),
                ]),
                length: data.length,
                etag: '"same"',
              );
            final remaining = data.sublist(4000, 8000);
            return MediaResponse(
              u,
              206,
              Stream.value(remaining),
              length: remaining.length,
              etag: '"same"',
              contentRange: 'bytes 4000-7999/${data.length}',
            );
          },
        );
        input.add(data.sublist(0, 4000));
        await until(() => job.bytes == 4000);
        final r = await get(url, 'bytes=0-7999');
        expect(r.statusCode, 206);
        expect(requests, isEmpty);
        await q.pause(job.id);
        await input.close();
        expect(await bytes(r), data.sublist(0, 8000));
        expect(requests, ['bytes=4000-7999']);
        expect(job.state, DownloadState.paused);
      },
    );
  }
}
