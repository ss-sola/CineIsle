import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

final _manifest = SourceManifest(
    id: 'org.example.web',
    name: '网站',
    version: '1.0.0',
    type: 'web',
    baseUrl: Uri.parse('https://www.example.org'),
);
DownloadItem _job() => DownloadItem(
    sourceId: 'org.example.web',
    videoId: 'v',
    lineId: 'a',
    episodeId: 'ep',
    title: '示例',
    sourceName: '网站',
    episodeLabel: '第一集');
TransferGrant _grant([String type = 'hls', bool skipAds = true]) =>
    TransferGrant.playback(
        skipAds: skipAds,
        manifest: _manifest,
        url: Uri.parse(
            'https://cdn.example.org/data.${type == 'hls' ? 'm3u8' : type == 'dash' ? 'mpd' : 'mp4'}?token=must-not-persist'),
        format: type);
String _vod(int count) =>
    '#EXTM3U\n#EXT-X-TARGETDURATION:2\n' +
    List.generate(count, (i) => '#EXTINF:2.0,\npart$i.ts?ticket=temporary\n')
        .join() +
    '#EXT-X-ENDLIST\n';
Uint8List _ts(int i) {
  final bytes = Uint8List(188 * 12)..fillRange(0, 188 * 12, i);
  for (int x = 0; x < bytes.length; x += 188) {
    bytes[x] = 0x47;
  }
  return bytes;
}

Uint8List _mp4(int size) {
  final bytes = Uint8List.fromList(List.generate(size, (i) => i % 199));
  bytes.setAll(4, ascii.encode('ftypisom'));
  return bytes;
}

TransferResponse _reply(List<int> bytes, {String? tag}) =>
    TransferResponse(200, bytes.length, Stream.value(bytes), etag: tag);
TransferResponse _partial(List<int> bytes, int start, int? end,
    {String? tag = '"v1"', int error = 0}) {
  final at = end ?? bytes.length - 1;
  return TransferResponse(
      206, at - start + 1, Stream.value(bytes.sublist(start, at + 1)),
      etag: tag, range: 'bytes ${start + error}-$at/${bytes.length}');
}

typedef _Serve = Future<TransferResponse> Function(Uri, int?, int?, String?);

class _Mock implements SegmentTransport {
  _Mock(this.serve);
  final _Serve serve;
  @override
  SegmentTransport? fork() => null;
  @override
  Future<TransferResponse> open(
          TransferGrant grant, int offset, String? validator) =>
      throw StateError('unexpected single stream');
  @override
  Future<TransferResponse> fetch(TransferGrant grant, Uri uri,
          {int? start, int? end, String? validator, bool fragment = false}) =>
      serve(uri, start, end, validator);
  @override
  void cancel() {}
}

/// A sendable transport used to prove the same four real worker isolates
/// used by HTTPS can write disjoint pieces out of order.
class _Isolated implements SegmentTransport {
  _Isolated(this.events);
  final SendPort events;
  @override
  SegmentTransport fork() => _Isolated(events);
  @override
  Future<TransferResponse> fetch(TransferGrant grant, Uri uri,
      {int? start, int? end, String? validator, bool fragment = false}) async {
    if (!fragment) return _reply(utf8.encode(_vod(12)));
    final i = int.parse(RegExp(r'part(\d+)').firstMatch(uri.path)![1]!);
    events.send([Isolate.current.debugName, i]);
    await Future<void>.delayed(Duration(milliseconds: i == 0 ? 120 : 20));
    return _reply(_ts(i));
  }

  @override
  Future<TransferResponse> open(
          TransferGrant grant, int offset, String? validator) =>
      throw StateError('unexpected single stream');
  @override
  void cancel() {}
}

Future<void> _wait(bool Function() ready) async {
  for (int i = 0; i < 800; i++) {
    if (ready()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('queue timeout');
}

void main() {
  late Directory dir;
  late Map<String, Map<String, dynamic>> rows;
  late List<DownloadQueue> queues;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cine-parallel-');
    rows = {};
    queues = [];
  });
  tearDown(() async {
    for (final q in queues) await q.close();
    await dir.delete(recursive: true);
  });
  Future<DownloadQueue> boot(SegmentTransport Function() create,
      {String type = 'hls', bool skipAds = true}) async {
    final q = DownloadQueue(
        root: dir,
        resolve: (_) async => _grant(type, skipAds),
        save: (k, json) async {
          rows[k] = json;
        },
        delete: (k) async {
          rows.remove(k);
        },
        enabled: (_) => true,
        transportFactory: create);
    queues.add(q);
    await q.initialize(rows.values.toList());
    return q;
  }

  Future<DownloadItem> complete(DownloadQueue q) async {
    final item = _job();
    await q.enqueue(item);
    await _wait(() =>
        item.state == DownloadState.completed ||
        item.state == DownloadState.failed);
    return item;
  }

  for (final skip in [true, false]) {
    test('new HLS jobs match the playback timeline, skip=$skip', () async {
      final calls = <String>[];
      const list = '#EXTM3U\n#EXTINF:4,\nshow/001.ts\n#EXTINF:4,\nshow/002.ts\n'
          '#EXT-X-DISCONTINUITY\n#EXTINF:2,\nad/000.ts\n#EXT-X-DISCONTINUITY\n'
          '#EXTINF:4,\nshow/003.ts\n#EXTINF:4,\nshow/004.ts\n#EXT-X-ENDLIST\n';
      final q = await boot(
          () => _Mock((u, s, e, t) async {
                calls.add(u.path);
                if (u.path.endsWith('.m3u8')) return _reply(utf8.encode(list));
                return _reply(
                    _ts(int.parse(u.pathSegments.last.split('.').first)));
              }),
          skipAds: skip);
      final item = await complete(q);
      expect(item.failure, isNull);
      expect(item.partsDone, skip ? 4 : 5);
      expect(calls.contains('/ad/000.ts'), !skip);
      final ordered = [1, 2, if (!skip) 0, 3, 4].expand(_ts).toList();
      expect(item.digest, sha256.convert(ordered).toString());
    });
  }
  for (final oldSkip in [false, true]) {
    test(
        'manual retry verifies compatible original/edited checkpoints after a protected reply, oldSkip=$oldSkip',
        () async {
      final list = _vod(12).replaceFirst('#EXTINF:2.0,\npart2.ts',
          '#EXT-X-DISCONTINUITY\n#EXTINF:2,\nspot/0.ts\n#EXTINF:2,\nspot/1.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2.0,\npart2.ts');
      final requested = <int>[];
      int phase = 0;
      _Mock fixture() => _Mock((u, s, e, t) async {
            if (u.path.endsWith('.m3u8')) {
              final data = phase == 1
                  ? list.replaceFirst('#EXTM3U',
                      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="access"')
                  : list;
              return _reply(utf8.encode(data));
            }
            final idx = u.path.contains('spot/')
                ? 100 + int.parse(u.pathSegments.last.split('.').first)
                : int.parse(RegExp(r'part(\d+)\.ts').firstMatch(u.path)![1]!);
            final stage = phase;
            if (stage == 0 && idx >= 6 && idx < 100) {
              await Future<void>.delayed(const Duration(milliseconds: 350));
            }
            if (stage == 1)
              fail('protected manifest must not start fragment reads');
            if (stage == 2) requested.add(idx);
            return _reply(_ts(idx));
          });
      final first = await boot(fixture, skipAds: oldSkip);
      final job = _job();
      await first.enqueue(job);
      await _wait(() => job.partsDone >= (oldSkip ? 6 : 8));
      await first.pause(job.id);
      await first.close();
      final folder = Directory('${dir.path}/.${job.id}.parts');
      final files = await folder
          .list()
          .where((f) => f.path.endsWith('.chunk'))
          .map((f) => f.path)
          .toSet();
      final saved = job.partsDone;
      expect(files, hasLength(saved));
      // A worker can finish its current part while pause is being applied.
      // Read the actual payload identifiers, independent of the new indexes.
      final present = <int>{};
      for (final path in files) {
        final b = await File(path).readAsBytes();
        present.add(b[1]);
      }
      expect(present, containsAll([0, 1, 2, 3, 4, 5]));
      expect(present.length, saved);
      phase = 1;
      final denied = await boot(fixture, skipAds: !oldSkip);
      await denied.resume(job.id);
      await _wait(() => denied.items.single.state == DownloadState.failed);
      expect(denied.items.single.failure, 'PROTECTED_MEDIA');
      expect(denied.items.single.partsDone, saved);
      expect(
          await folder
              .list()
              .where((f) => f.path.endsWith('.chunk'))
              .map((f) => f.path)
              .toSet(),
          files);
      await denied.close();
      phase = 2;
      final next = await boot(fixture, skipAds: !oldSkip);
      expect(next.items.single.state, DownloadState.failed);
      expect(requested, isEmpty);
      await next.resume(job.id);
      await _wait(() => next.items.single.state == DownloadState.completed);
      final item = next.items.single;
      final content = [
        0,
        1,
        if (oldSkip) ...[100, 101],
        for (int i = 2; i < 12; i++) i
      ];
      expect(
          item.digest, sha256.convert(content.expand(_ts).toList()).toString());
      expect(item.partCount, content.length);
      expect(requested,
          unorderedEquals(content.where((i) => !present.contains(i))));
      expect(requested, isNotEmpty);
      expect(requested.any(present.contains), isFalse);
      expect(await next.local(item.id, verify: true), isNotNull);
    });
  }

  test('4 isolates save a web source with no download API in playlist order',
      () async {
    final messages = ReceivePort();
    addTearDown(messages.close);
    final workers = <String>{};
    final indices = <int>[];
    messages.listen((m) {
      workers.add(m[0] as String);
      indices.add(m[1] as int);
    });
    final q = await boot(() => _Isolated(messages.sendPort));
    final item = await complete(q);
    expect(item.failure, isNull);
    expect(item.partsDone, 12);
    expect(workers, hasLength(4));
    expect(indices.toSet(), hasLength(12));
    final file = File.fromUri((await q.local(item.id, verify: true))!);
    expect(file.path, endsWith('.ts'));
    final bytes = List.generate(12, _ts).expand((b) => b).toList();
    expect(sha256.convert(await file.readAsBytes()).toString(),
        sha256.convert(bytes).toString());
    final meta = File('${file.path}.ci-index');
    final serialized = jsonEncode(rows) + await meta.readAsString();
    expect(serialized, isNot(contains('temporary')));
    expect(serialized, isNot(contains('https:')));
    await q.close();
    final next = await boot(() => _Isolated(messages.sendPort));
    expect(await next.local(item.id, verify: true), isNotNull);
    await next.remove(item.id);
    expect(await dir.list().toList(), isEmpty);
  });
  test(
      'manual pause persists completed pieces, damaged part is the only saved piece fetched again',
      () async {
    final counts = <int, int>{};
    int active = 0, peak = 0;
    var resumed = false;
    _Mock client() => _Mock((url, a, b, tag) async {
          if (url.path.endsWith('m3u8')) return _reply(utf8.encode(_vod(16)));
          final i = int.parse(RegExp(r'part(\d+)').firstMatch(url.path)![1]!);
          counts[i] = (counts[i] ?? 0) + 1;
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(
              Duration(milliseconds: !resumed && i >= 4 ? 200 : 6));
          active--;
          return _reply(_ts(i));
        });
    final first = await boot(client);
    final job = _job();
    await first.enqueue(job);
    await _wait(() => job.partsDone >= 4);
    await first.pause(job.id);
    await first.close();
    expect(peak, 4);
    expect(job.state, DownloadState.paused);
    final saved = job.partsDone;
    final folder = Directory('${dir.path}/.${job.id}.parts');
    final chunks =
        await folder.list().where((e) => e.path.endsWith('.chunk')).toList();
    expect(chunks, hasLength(saved));
    final damaged = File(chunks.first.path);
    final n = int.parse(damaged.uri.pathSegments.last.split('-')[1]);
    await damaged.writeAsBytes(_ts(39));
    final prior = Map.of(counts);
    resumed = true;
    final q = await boot(client);
    expect(q.items.single.partsDone, saved);
    await q.resume(job.id);
    await _wait(() => q.items.single.state == DownloadState.completed);
    expect(counts[n], prior[n]! + 1);
    for (final chunk in chunks.skip(1)) {
      final i = int.parse(chunk.uri.pathSegments.last.split('-')[1]);
      expect(counts[i], prior[i]);
    }
    expect(await q.local(job.id, verify: true), isNotNull);
  });
  test(
      'range probe selects four disjoint ranges for MP4 and reorders them before publishing',
      () async {
    final all = _mp4(3 * 1024 * 1024);
    final ranges = <int>[];
    int calls = 0;
    final q = await boot(
        () => _Mock((url, start, end, tag) async {
              calls++;
              if (tag != null) {
                ranges.add(start!);
                await Future<void>.delayed(
                    Duration(milliseconds: start == 0 ? 120 : 20));
              }
              return _partial(all, start!, end);
            }),
        type: 'mp4');
    final result = await complete(q);
    expect(result.failure, isNull);
    expect(calls, 5);
    expect(ranges, unorderedEquals([0, 786432, 1572864, 2359296]));
    expect(result.digest, sha256.convert(all).toString());
    expect((await q.local(result.id, verify: true))!.path, endsWith('.mp4'));
  });
  test(
      'a full 200 reply is used immediately instead of making duplicate requests',
      () async {
    int calls = 0;
    final data = _mp4(131072);
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              calls++;
              return _reply(data);
            }),
        type: 'mp4');
    final result = await complete(q);
    expect(result.failure, isNull);
    expect(result.partCount, 0);
    expect(calls, 1);
    expect(result.digest, sha256.convert(data).toString());
  });
  test('wrong Content-Range and changed validators cannot publish an MP4',
      () async {
    final bytes = _mp4(750000);
    final q = await boot(
        () => _Mock((u, s, e, t) async =>
            _partial(bytes, s!, e, error: t == null ? 0 : 1)),
        type: 'mp4');
    final result = await complete(q);
    expect(result.failure, 'STALE_RANGE');
    expect(await q.local(result.id), isNull);
  });
  for (final (name, text, code) in [
    ('live', '#EXTM3U\n#EXTINF:3,\na.ts\n', 'LIVE_MEDIA'),
    (
      'protected',
      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key"\n#EXTINF:3,\na.ts\n#EXT-X-ENDLIST\n',
      'PROTECTED_MEDIA'
    ),
    (
      'private',
      '#EXTM3U\n#EXTINF:2,\nhttps://127.0.0.1/secret\n#EXT-X-ENDLIST\n',
      'POLICY_DENIED'
    ),
    ('html', '<html>no data</html>', 'INVALID_PLAYLIST'),
  ]) {
    test('rejects $name before opening a fragment', () async {
      var calls = 0;
      final q = await boot(() => _Mock((u, s, e, t) async {
            calls++;
            return _reply(utf8.encode(text));
          }));
      final result = await complete(q);
      expect(result.failure, code);
      expect(calls, 1);
      expect(result.partsDone, 0);
    });
  }
  test(
      'master uses selected VOD variant and respects explicit and implicit byte ranges',
      () async {
    final bytes = [..._ts(1), ..._ts(2)];
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path == '/data.m3u8')
            return _reply(utf8.encode(
                '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=120\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=600\nhigh.m3u8\n'));
          if (u.path == '/high.m3u8')
            return _reply(utf8.encode(
                '#EXTM3U\n#EXTINF:2.0,\n#EXT-X-BYTERANGE:2256@0\npart.ts\n#EXTINF:2.0,\n#EXT-X-BYTERANGE:2256\npart.ts\n#EXT-X-ENDLIST\n'));
          expect(u.path, '/part.ts');
          return _partial(bytes, s!, e);
        }));
    final result = await complete(q);
    expect(result.failure, isNull);
    expect(result.partsDone, 2);
    expect(result.digest, sha256.convert(bytes).toString());
  });

  test('playback interrupts all four connections and resumes a valid task once',
      () async {
    int opened = 0, active = 0;
    _Mock client() => _Mock((url, a, b, tag) async {
          if (url.path.endsWith('m3u8')) return _reply(utf8.encode(_vod(16)));
          final i = int.parse(RegExp(r'part(\d+)').firstMatch(url.path)![1]!);
          active++;
          opened++;
          await Future<void>.delayed(const Duration(milliseconds: 45));
          active--;
          return _reply(_ts(i));
        });
    final q = await boot(client);
    final j = _job();
    await q.enqueue(j);
    await _wait(() => j.partsDone >= 4 && active > 0);
    q.prioritizePlayback(true);
    await _wait(() => active == 0);
    await Future<void>.delayed(const Duration(milliseconds: 110));
    final before = opened;
    expect(j.state, DownloadState.queued);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(opened, before);
    q.prioritizePlayback(false);
    await _wait(() => j.state == DownloadState.completed);
    expect(j.partsDone, 16);
    expect(await q.local(j.id, verify: true), isNotNull);
  });
  test('invalid fragment and rate limit never become a local movie', () async {
    final q = await boot(() => _Mock((u, s, e, t) async =>
        u.path.endsWith('m3u8')
            ? _reply(utf8.encode(_vod(1)))
            : _reply(utf8.encode('<html>blocked</html>'))));
    final j = await complete(q);
    expect(j.failure, 'INVALID_FRAGMENT');
    expect(await q.local(j.id), isNull);
  });
  test(
      'separate audio and fMP4 initializations produce a URL-free ordered local index',
      () async {
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path == '/data.m3u8')
            return _reply(utf8.encode(
                '#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="fr",DEFAULT=YES,URI="fr.m3u8"\n#EXT-X-STREAM-INF:BANDWIDTH=120,AUDIO="fr"\nv.m3u8\n'));
          if (u.path.endsWith('.m3u8'))
            return _reply(utf8.encode(
                '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:2,\n1.m4s\n#EXT-X-ENDLIST\n'));
          if (u.path.endsWith('.mp4')) return _reply(_mp4(128));
          return _reply(
              [0, 0, 0, 100, ...ascii.encode('moof'), ...List.filled(92, 3)]);
        }));
    final j = await complete(q);
    expect(j.failure, isNull);
    expect(j.partsDone, 4);
    final file = File.fromUri((await q.local(j.id, verify: true))!);
    final index = File('${file.path}.ci-index');
    final raw = await index.readAsString();
    expect(raw, isNot(contains('https://')));
    expect(jsonDecode(raw)['layout'], [
      [128, 0, 1],
      [100, 2000000, 0],
      [128, 0, 5],
      [100, 2000000, 4]
    ]);
    await index.writeAsString('{"version":1}');
    expect(await q.local(j.id), isNull);
  });

  test(
      'accepts static DASH video and audio as separate ordered fragment tracks',
      () async {
    final grant = TransferGrant.playback(
        manifest: _manifest,
        url: Uri.parse('https://cdn.example.org/movie.mpd'),
        format: 'dash');
    const xml =
        r'<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT6S"><Period>'
        '<AdaptationSet mimeType="video/mp4">'
        r'<SegmentTemplate duration="3000" timescale="1000" startNumber="1" initialization="$RepresentationID$/init.mp4" media="$RepresentationID$/seg-$Number$.m4s"/>'
        '<Representation bandwidth="1000" id="movie" codecs="avc1.4d401f"/></AdaptationSet>'
        '<AdaptationSet mimeType="audio/mp4">'
        r'<SegmentTemplate duration="3000" timescale="1000" startNumber="1" initialization="$RepresentationID$/init.mp4" media="$RepresentationID$/seg-$Number$.m4s"/>'
        '<Representation bandwidth="128000" id="sound" codecs="mp4a.40.2"/></AdaptationSet></Period></MPD>';
    final q = DownloadQueue(
        root: dir,
        resolve: (_) async => grant,
        save: (id, v) async {},
        delete: (_) async {},
        enabled: (_) => true,
        transportFactory: () => _Mock((u, s, e, t) async {
              if (u.path == '/movie.mpd') return _reply(utf8.encode(xml));
              if (u.path.endsWith('/init.mp4')) return _reply(_mp4(128));
              return _reply([
                0,
                0,
                0,
                100,
                ...ascii.encode('moof'),
                ...List.filled(92, 5)
              ]);
            }));
    queues.add(q);
    await q.initialize([]);
    final result = await complete(q);
    expect(result.failure, isNull);
    expect(result.partsDone, 6);
    expect(await q.local(result.id, verify: true), isNotNull);
  });
  test('a transient 503 retries only the individual failed segment', () async {
    int failures = 0;
    final seen = <String, int>{};
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('m3u8')) return _reply(utf8.encode(_vod(5)));
          seen.update(u.path, (n) => n + 1, ifAbsent: () => 1);
          if (u.path.endsWith('2.ts') && failures++ == 0)
            return const TransferResponse(503, 0, Stream.empty());
          return _reply(_ts(3));
        }));
    final j = await complete(q);
    expect(j.failure, isNull);
    expect(seen.values, unorderedEquals([1, 1, 1, 1, 2]));
  });
  test('HTTP 429 stops the segment job without a retry storm', () async {
    int count = 0;
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('m3u8')) return _reply(utf8.encode(_vod(1)));
          count++;
          return const TransferResponse(429, 0, Stream.empty());
        }));
    final j = await complete(q);
    expect(j.failure, 'RATE_LIMITED');
    expect(count, 1);
  });
}
