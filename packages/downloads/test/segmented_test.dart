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
TransferGrant _grant(
        [String type = 'hls', bool skipAds = true, bool allowKeys = true]) =>
    TransferGrant.playback(
        skipAds: skipAds,
        allowOfflineKeys: allowKeys,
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

class _DiagnosticTransport implements SegmentTransport {
  int tried = 0;
  @override
  SegmentTransport? fork() => _DiagnosticTransport();
  @override
  void cancel() {}
  @override
  Future<TransferResponse> open(
          TransferGrant grant, int offset, String? validator) =>
      throw StateError('unexpected');
  @override
  Future<TransferResponse> fetch(TransferGrant grant, Uri uri,
      {int? start, int? end, String? validator, bool fragment = false}) async {
    if (!fragment) return _reply(utf8.encode(_vod(1)));
    return TransferResponse(tried++ == 0 ? 502 : 429, 0, const Stream.empty());
  }
}

class _Vault implements OfflineHlsVault {
  final entries = <String, String>{};
  bool broken = false;
  @override
  Future<String?> read(String id) async {
    if (broken) throw StateError('locked');
    return entries[id];
  }

  @override
  Future<void> write(String id, String value) async {
    if (broken) throw StateError('locked');
    entries[id] = value;
  }

  @override
  Future<void> remove(String id) async {
    entries.remove(id);
  }
}

TransferResponse _credential(
    {int length = 16,
    String? cache = 'max-age=600',
    String? expires,
    String? age,
    int marker = 68}) {
  return TransferResponse(
      200, length, Stream.value(List.filled(length, marker)),
      cacheControl: cache, expires: expires, age: age);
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
      {String type = 'hls',
      bool skipAds = true,
      bool allowKeys = true,
      TransferGrant? customGrant,
      RuntimeTrace? trace,
      OfflineHlsVault? vault}) async {
    final q = DownloadQueue(
        root: dir,
        hlsVault: vault,
        traceFor: (_) => trace,
        resolve: (_) async => customGrant ?? _grant(type, skipAds, allowKeys),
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

  test(
      'a playing HLS job continues during startup and a distant seek jumps the queue',
      () async {
    final calls = <int>[];
    final gates = List.generate(12, (_) => Completer<void>());
    addTearDown(() {
      for (final g in gates) {
        if (!g.isCompleted) g.complete();
      }
    });
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8')) return _reply(utf8.encode(_vod(12)));
          final i = int.parse(RegExp(r'part(\d+)').firstMatch(u.path)![1]!);
          calls.add(i);
          await gates[i].future;
          return _reply(_ts(i));
        }));
    final job = _job();
    final view =
        q.playbackFor(job.sourceId, job.videoId, job.lineId, job.episodeId);
    final entry = _grant().url;
    Uri segment(int index) => entry.resolve('part$index.ts?ticket=temporary');
    q.prioritizePlayback(true, playing: view);
    await q.enqueue(job);
    await _wait(() => calls.length == 4);
    expect(job.state, DownloadState.downloading);
    expect(await view.playlist(entry, entry), isNotNull);
    expect(await view.read(entry, segment(0), wait: Duration.zero), isNull);
    final waiting =
        view.read(entry, segment(10), wait: const Duration(seconds: 3));
    await Future<void>.delayed(const Duration(milliseconds: 5));
    gates[0].complete();
    await _wait(() => calls.length > 4);
    expect(calls[4], 10);
    gates[10].complete();
    expect((await waiting)!.bytes, _ts(10));
    expect(job.partsDone, lessThan(12));
    final first = await view.read(entry, segment(0), start: 15, end: 50);
    expect(first!.bytes, _ts(0).sublist(15, 51));
    expect(first.total, _ts(0).length);
    expect(await view.read(entry.replace(query: 'other'), segment(0)), isNull);
    expect(await view.read(entry, segment(0).replace(query: 'other')), isNull);
    expect(
        await q
            .playbackFor(job.sourceId, job.videoId, 'other', job.episodeId)
            .read(entry, segment(0)),
        isNull);
    for (final gate in gates) {
      if (!gate.isCompleted) gate.complete();
    }
    await _wait(() => q.runningCount == 0);
    expect(job.state, DownloadState.completed);
    expect(calls.toSet(), hasLength(12));
    expect(calls, hasLength(12));
    expect((await view.read(entry, segment(10)))!.bytes, _ts(10));
    expect(await q.local(job.id, verify: true), isNotNull);
    await q.remove(job.id);
    expect(await view.read(entry, segment(0)), isNull);
  });

  test(
      'byte-range HLS reads only the requested slice and never invents a resource length',
      () async {
    final body = [..._ts(10), ..._ts(11)];
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8'))
            return _reply(utf8.encode(
                '#EXTM3U\n#EXTINF:2,\n#EXT-X-BYTERANGE:2256@0\ntwo.ts\n#EXTINF:2,\n#EXT-X-BYTERANGE:2256\ntwo.ts\n#EXTINF:2,\nhold.ts\n#EXT-X-ENDLIST\n'));
          if (u.path.endsWith('/hold.ts')) {
            await gate.future;
            return _reply(_ts(12));
          }
          return _partial(body, s!, e);
        }));
    final job = _job();
    final view =
        q.playbackFor(job.sourceId, job.videoId, job.lineId, job.episodeId);
    final entry = _grant().url;
    final uri = entry.resolve('two.ts');
    await q.enqueue(job);
    await _wait(() => job.partsDone == 2);
    final block = await view.read(entry, uri, start: 2256, end: 4511);
    expect(block!.bytes, _ts(11));
    expect(block.total, 4512);
    expect(await view.read(entry, uri), isNull);
    expect(await view.read(entry, uri, start: 2200, end: 2400), isNull);
    gate.complete();
    await _wait(() => q.runningCount == 0);
    expect(
        (await view.read(entry, uri, start: 2256, end: 4511))!.bytes, _ts(11));
  });

  test(
      'pause wakes an in-flight read without resuming it or exposing temporary writes',
      () async {
    final wait = Completer<void>();
    addTearDown(() {
      if (!wait.isCompleted) wait.complete();
    });
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8')) return _reply(utf8.encode(_vod(6)));
          if (!u.path.endsWith('part0.ts')) await wait.future;
          return _reply(_ts(1));
        }));
    final job = _job();
    final entry = _grant().url;
    final view =
        q.playbackFor(job.sourceId, job.videoId, job.lineId, job.episodeId);
    await q.enqueue(job);
    await _wait(() => job.partsDone == 1);
    final reader = view.read(entry, entry.resolve('part4.ts?ticket=temporary'),
        wait: const Duration(seconds: 30));
    final paused = q.pause(job.id);
    expect(await reader.timeout(const Duration(seconds: 1)), isNull);
    wait.complete();
    await paused;
    expect(job.state, DownloadState.paused);
    expect(await view.read(entry, entry.resolve('part0.ts?ticket=temporary')),
        isNull);
  });

  test(
      'single-stream MP4 shares only the written prefix and survives a final rename',
      () async {
    final data = _mp4(80000);
    final input = StreamController<List<int>>();
    final q = await boot(
        () => _Mock((u, s, e, t) async =>
            TransferResponse(200, data.length, input.stream, etag: '"sample"')),
        type: 'mp4');
    final job = _job();
    final entry = _grant('mp4').url;
    final reader =
        q.playbackFor(job.sourceId, job.videoId, job.lineId, job.episodeId);
    await q.enqueue(job);
    input.add(data.sublist(0, 29000));
    await _wait(() => job.bytes == 29000);
    final prefix = await reader.read(entry, entry);
    expect(prefix!.bytes, data.take(29000));
    expect(prefix.total, data.length);
    expect(await reader.read(entry, entry, start: 40000, wait: Duration.zero),
        isNull);
    final suffix = reader.read(entry, entry, start: null, end: 40);
    input.add(data.sublist(29000));
    await input.close();
    await _wait(
        () => job.state == DownloadState.completed && q.runningCount == 0);
    expect((await suffix)!.bytes, data.sublist(data.length - 40));
    final finalBlock = await reader.read(entry, entry, start: 133, end: 249);
    expect(finalBlock!.bytes, data.sublist(133, 250));
    expect(finalBlock.validator, prefix.validator);
  });

  test(
      'a real isolate preserves HTTP 502 for retries and 429 on the exact failed part',
      () async {
    final events = <RuntimeEvent>[];
    final q = await boot(() => _DiagnosticTransport(),
        trace: RuntimeTrace(events.add));
    final j = await complete(q);
    expect(j.failure, 'RATE_LIMITED');
    final retry =
        events.singleWhere((e) => e.stage == RuntimeStage.fragmentRetry);
    expect(retry.status, 502);
    expect(retry.part, 1);
    expect(retry.total, 1);
    expect(retry.retry, 1);
    expect(retry.level, LogLevel.warning);
    final error =
        events.singleWhere((e) => e.stage == RuntimeStage.segmentFailed);
    expect(error.status, 429);
    expect(error.part, 1);
    expect(error.code, 'RATE_LIMITED');
    expect(error.level, LogLevel.error);
    expect(events.last.stage, RuntimeStage.downloadFailed);
  });

  const encrypted =
      '#EXT-X-KEY:METHOD=AES-128,URI="keys/first?ticket=sensitive"';
  test(
      'AES VOD keeps ciphertext, rotating keys and original IVs across a clear gap',
      () async {
    final vault = _Vault();
    final requests = <String>[];
    const list = '#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:42\n$encrypted\n'
        '#EXTINF:1,\na.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2,\nb.ts\n'
        '#EXT-X-KEY:METHOD=NONE\n#EXTINF:3,\nclear.ts\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="/k2",IV=0xA1,KEYFORMAT="identity"\n'
        '#EXTINF:4,\nc.ts\n$encrypted\n#EXTINF:5,\nd.ts\n#EXT-X-ENDLIST\n';
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              requests.add(u.path);
              if (u.path.endsWith('.m3u8')) return _reply(utf8.encode(list));
              if (u.path.contains('/keys/')) return _credential();
              if (u.path == '/k2') return _credential(marker: 90);
              if (u.path == '/clear.ts') return _reply(_ts(3));
              return _reply(List.filled(32, u.path.codeUnitAt(1)));
            }),
        vault: vault);
    final job = await complete(q);
    expect(job.failure, isNull);
    expect(job.state, DownloadState.completed);
    expect(requests.where((p) => p.contains('/keys/')), hasLength(1));
    expect(requests.where((p) => p == '/k2'), hasLength(1));
    final file = File.fromUri((await q.local(job.id, verify: true))!);
    expect(file.path, endsWith('.hlsenc'));
    expect(await file.readAsBytes(), [
      ...List.filled(32, 97),
      ...List.filled(32, 98),
      ..._ts(3),
      ...List.filled(32, 99),
      ...List.filled(32, 100)
    ]);
    final raw = await File('${file.path}.ci-index').readAsString();
    final index = jsonDecode(raw) as Map;
    expect(index['version'], 2);
    final layout = index['layout'] as List;
    expect(layout[0].sublist(3), [0, '2a'.padLeft(32, '0')]);
    expect(layout[1].sublist(3), [0, '2b'.padLeft(32, '0')]);
    expect(layout[2], hasLength(3));
    expect(layout[3].sublist(3), [1, 'a1'.padLeft(32, '0')]);
    expect(layout[4].sublist(3), [0, '2e'.padLeft(32, '0')]);
    for (final secret in [
      'ticket',
      'sensitive',
      'cdn.example.org',
      'keys/first',
      base64Encode(List.filled(16, 68))
    ]) {
      expect(raw + jsonEncode(rows), isNot(contains(secret)));
    }
    expect(vault.entries.keys, [job.id]);
    await q.remove(job.id);
    expect(vault.entries, isEmpty);
    expect(await file.exists(), isFalse);
  });

  test(
      'AES on a master playlist is advisory; validate only the selected rendition',
      () async {
    const master = '#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=AES-128,URI="session"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=10\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=20\nhigh.m3u8\n';
    final requests = <String>[];
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              requests.add(u.path);
              if (u.path == '/data.m3u8') return _reply(utf8.encode(master));
              if (u.path == '/high.m3u8')
                return _reply(utf8.encode(
                    '#EXTM3U\n$encrypted,IV=0x1\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:2,\nx.m4s\n#EXT-X-ENDLIST\n'));
              if (u.path.contains('/keys/')) return _credential();
              return _reply(List.filled(48, 5));
            }),
        vault: _Vault());
    final job = await complete(q);
    expect(job.failure, isNull);
    expect(job.partsDone, 2);
    expect(requests, isNot(contains('/session')));
    expect(requests, isNot(contains('/low.m3u8')));
  });

  for (final (label, tag) in [
    ('sample encryption', '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="x"'),
    (
      'protected URI',
      '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://opaque/asset",KEYFORMAT="com.apple.streamingkeydelivery"'
    ),
    ('DRM session', '#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI="session"'),
    (
      'mixed protection',
      '$encrypted\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="keys/drm"'
    ),
  ]) {
    test(
        '$label saves only original bytes and can verify them without a license or network',
        () async {
      final reads = <String>[];
      final vault = _Vault();
      final bytes = _ts(77);
      final q = await boot(
          () => _Mock((u, s, e, t) async {
                reads.add(u.path);
                if (u.path.endsWith('.m3u8'))
                  return _reply(utf8.encode(
                      '#EXTM3U\n$tag\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
                return _reply(bytes);
              }),
          vault: vault);
      final item = await complete(q);
      expect(item.state, DownloadState.completed);
      expect(item.failure, 'OFFLINE_ENCRYPTED_ONLY');
      expect(item.storedOnly, isTrue);
      expect(item.canPlayOffline, isFalse);
      expect(reads, ['/data.m3u8', '/clip.ts']);
      expect(vault.entries, isEmpty);
      final file = File('${dir.path}/${item.id}.mediaenc');
      expect(await file.readAsBytes(), bytes);
      final index = File('${file.path}.ci-index');
      final metadata = await index.readAsString();
      expect(jsonDecode(metadata)['rawOnly'], isTrue);
      for (final text in ['keys/', 'sensitive', 'ticket=', '://', 'session']) {
        expect(metadata, isNot(contains(text)));
      }
      await q.close();
      final restored = await boot(() => _Mock(
          (u, s, e, t) async => fail('local check must not use network')));
      expect(restored.items.single.storedOnly, isTrue);
      expect(await restored.local(item.id), isNull);
      expect(restored.completedLine(item.sourceId, item.videoId, item.lineId),
          isEmpty);
      await restored.verifySaved(item.id);
      final changed = Uint8List.fromList(bytes)..[9] = 0;
      await file.writeAsBytes(changed);
      await expectLater(
          restored.verifySaved(item.id),
          throwsA(isA<TransferFailure>()
              .having((e) => e.code, 'code', 'FILE_DAMAGED')));
      await file.writeAsBytes(bytes);
      await index.writeAsString('{}');
      await expectLater(
          restored.verifySaved(item.id),
          throwsA(isA<TransferFailure>()
              .having((e) => e.code, 'code', 'FILE_DAMAGED')));
      await restored.remove(item.id);
      expect(await file.exists(), isFalse);
      expect(await index.exists(), isFalse);
    });
  }

  test(
      'static DASH archive downloads only init and media, no license or playback',
      () async {
    const mpd =
        r"""<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" xmlns:cenc="urn:mpeg:cenc:2013" type="static" mediaPresentationDuration="PT4S">
      <Period><AdaptationSet mimeType="video/mp4">
       <ContentProtection schemeIdUri="urn:mpeg:dash:mp4protection:2011"><cenc:pssh>private-data</cenc:pssh></ContentProtection>
       <SegmentTemplate duration="4" timescale="1" startNumber="1" initialization="$RepresentationID$/init.mp4" media="$RepresentationID$/seg-$Number$.m4s"/>
       <Representation id="v" bandwidth="1000" codecs="avc1.64001E"/>
      </AdaptationSet></Period></MPD>""";
    final grant = TransferGrant.playback(
        manifest: _manifest,
        url: Uri.parse('https://cdn.example.org/data.mpd'),
        format: 'dash');
    final paths = <String>[];
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              paths.add(u.path);
              if (u.path.endsWith('.mpd')) return _reply(utf8.encode(mpd));
              return _reply(_mp4(301));
            }),
        type: 'dash',
        customGrant: grant);
    final item = await complete(q);
    expect(item.failure, 'OFFLINE_ENCRYPTED_ONLY');
    expect(
        paths, unorderedEquals(['/data.mpd', '/v/init.mp4', '/v/seg-1.m4s']));
    expect(item.bytes, 602);
    await q.verifySaved(item.id);
    expect(await q.local(item.id), isNull);
    final index = File('${dir.path}/${item.id}.mediaenc.ci-index');
    expect(await index.readAsString(), isNot(contains('private-data')));
  });

  for (final (label, directive, storage, code) in [
    ('no secure storage', '', false, 'OFFLINE_KEY_STORAGE'),
    (
      'playlist prohibits caching',
      '#EXT-X-ALLOW-CACHE:NO\n',
      true,
      'OFFLINE_KEY_NOT_CACHEABLE'
    ),
  ]) {
    test('$label saves AES ciphertext without a key request', () async {
      final reads = <String>[];
      final q = await boot(
          () => _Mock((u, s, e, t) async {
                reads.add(u.path);
                if (u.path.endsWith('.m3u8'))
                  return _reply(utf8.encode(
                      '#EXTM3U\n$directive$encrypted\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
                return _reply(List.filled(48, 19));
              }),
          vault: storage ? _Vault() : null);
      final item = await complete(q);
      expect(item.failure, code);
      expect(item.state, DownloadState.completed);
      expect(item.storedOnly, isTrue);
      expect(reads, ['/data.m3u8', '/clip.ts']);
      await q.verifySaved(item.id);
      expect(await q.local(item.id), isNull);
    });
  }

  test('restricted media response retains only original data, never a key',
      () async {
    final vault = _Vault();
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              if (u.path.endsWith('.m3u8'))
                return _reply(utf8.encode(
                    '#EXTM3U\n$encrypted\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
              if (u.path.startsWith('/keys/')) return _credential();
              return TransferResponse(200, 48, Stream.value(List.filled(48, 3)),
                  cacheControl: 'no-store');
            }),
        vault: vault);
    final item = await complete(q);
    expect(item.state, DownloadState.completed);
    expect(item.failure, 'OFFLINE_ENCRYPTED_ONLY');
    expect(vault.entries, isEmpty);
    await q.verifySaved(item.id);
    expect(await q.local(item.id), isNull);
  });

  test(
      'protected playlist cannot convert a server denial into a successful file',
      () async {
    final q = await boot(() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8'))
            return _reply(utf8.encode(
                '#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://asset"\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
          return const TransferResponse(403, 0, Stream.empty());
        }));
    final item = await complete(q);
    expect(item.state, DownloadState.failed);
    expect(item.failure, 'EXPIRED');
    expect(await File('${dir.path}/${item.id}.mediaenc').exists(), isFalse);
  });

  for (final (label, tag, code) in [
    (
      'malformed protected URI',
      '#EXT-X-KEY:METHOD=SAMPLE-AES',
      'INVALID_PLAYLIST'
    ),
    ('missing URI', '#EXT-X-KEY:METHOD=AES-128', 'INVALID_PLAYLIST'),
    ('duplicate IV', '$encrypted,IV=0x1,IV=0x2', 'INVALID_PLAYLIST'),
    (
      'oversize IV',
      '$encrypted,IV=0x100000000000000000000000000000000',
      'INVALID_PLAYLIST'
    ),
    ('bad IV', '$encrypted,IV=oops', 'INVALID_PLAYLIST'),
    (
      'encrypted MAP needs IV',
      '$encrypted\n#EXT-X-MAP:URI="map"',
      'INVALID_PLAYLIST'
    ),
    (
      'private key host',
      '#EXT-X-KEY:METHOD=AES-128,URI="https://127.0.0.1/private"',
      'POLICY_DENIED'
    ),
  ]) {
    test('Reject $label before any media or key request', () async {
      var calls = 0;
      final q = await boot(
          () => _Mock((u, s, e, t) async {
                calls++;
                return _reply(utf8.encode(
                    '#EXTM3U\n$tag\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
              }),
          vault: _Vault());
      expect((await complete(q)).failure, code);
      expect(calls, 1);
    });
  }

  for (final (label, cache, expires, age, length, code) in [
    (
      'no-store',
      'max-age=100, no-store',
      null,
      null,
      16,
      'OFFLINE_KEY_NOT_CACHEABLE'
    ),
    ('no-cache', 'no-cache', null, null, 16, 'OFFLINE_REVALIDATION'),
    ('no lifetime', null, null, null, 16, 'OFFLINE_CACHE_UNSPECIFIED'),
    ('expired age', 'max-age=5', null, '10', 16, 'OFFLINE_CACHE_EXPIRED'),
    (
      'expired date',
      null,
      'Sun, 06 Nov 1994 08:49:37 GMT',
      null,
      16,
      'OFFLINE_CACHE_EXPIRED'
    ),
    ('wrong key size', 'max-age=60', null, null, 15, 'OFFLINE_KEY_INVALID'),
    ('bad cipher length', 'max-age=60', null, null, 16, 'INVALID_FRAGMENT'),
  ]) {
    test('AES offline policy: $label', () async {
      final vault = _Vault();
      var reads = 0;
      final q = await boot(
          () => _Mock((u, s, e, t) async {
                if (u.path.endsWith('.m3u8'))
                  return _reply(utf8.encode(
                      '#EXTM3U\n$encrypted\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
                if (u.path.contains('/keys/'))
                  return _credential(
                      cache: cache, expires: expires, age: age, length: length);
                reads++;
                return _reply(
                    List.filled(code == 'INVALID_FRAGMENT' ? 17 : 32, 3));
              }),
          vault: vault);
      final item = await complete(q);
      expect(item.failure, code);
      expect(reads, 1);
      expect(vault.entries, isEmpty);
      if (code != 'INVALID_FRAGMENT') {
        expect(item.state, DownloadState.completed);
        expect(item.storedOnly, true);
        expect(item.offlineUntil, isNull);
        expect(
            q.hasCompleted(
                item.sourceId, item.videoId, item.lineId, item.episodeId),
            false);
        expect(await q.local(item.id), isNull);
        expect(
            q.completedLine(item.sourceId, item.videoId, item.lineId), isEmpty);
        expect(DownloadItem.fromJson(item.toJson()).storedOnly, true);
        final cached = File('${dir.path}/${item.id}.hlsenc');
        expect(await cached.readAsBytes(), List.filled(32, 3));
        await q.resume(item.id);
        await _wait(() => item.state == DownloadState.completed);
        expect(reads, 1);
        await q.remove(item.id);
        expect(await cached.exists(), false);
      } else {
        expect(item.state, DownloadState.failed);
      }
    });
  }

  test(
      'lack of offline key access never triggers a key request or plaintext playback',
      () async {
    final vault = _Vault();
    final reads = <String>[];
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              reads.add(u.path);
              if (u.path.endsWith('.m3u8'))
                return _reply(utf8.encode(
                    '#EXTM3U\n$encrypted\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
              return _reply(List.filled(48, 5));
            }),
        vault: vault,
        allowKeys: false);
    final j = await complete(q);
    expect(j.state, DownloadState.completed);
    expect(j.failure, 'OFFLINE_KEY_NOT_GRANTED');
    expect(j.storedOnly, true);
    expect(reads, ['/data.m3u8', '/clip.ts']);
    expect(vault.entries, isEmpty);
    expect(await q.local(j.id), isNull);
  });

  test('ordinary clear VOD can be saved without requesting key storage',
      () async {
    final q = await boot(
        () => _Mock((u, s, e, t) async => u.path.endsWith('.m3u8')
            ? _reply(utf8.encode(_vod(2)))
            : _reply(_ts(2))),
        vault: _Vault(),
        allowKeys: false);
    final j = await complete(q);
    expect(j.canPlayOffline, true);
    expect(j.storedOnly, false);
    expect(await q.local(j.id), isNotNull);
  });

  test('Expired AES grants renew without re-reading matching encrypted media',
      () async {
    final vault = _Vault();
    var reads = 0;
    var keyReads = 0;
    _Mock transport() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8'))
            return _reply(utf8.encode(
                '#EXTM3U\n$encrypted\n#EXTINF:2,\nclip.ts\n#EXT-X-ENDLIST\n'));
          if (u.path.contains('/keys/')) {
            keyReads++;
            return _credential(
                cache: null,
                expires: HttpDate.format(
                    DateTime.now().toUtc().add(const Duration(hours: 1))));
          }
          reads++;
          return _reply(List.filled(32, 7));
        });
    final q = await boot(transport, vault: vault);
    final job = await complete(q);
    expect(job.failure, isNull);
    expect(job.offlineUntil!.isAfter(DateTime.now()), isTrue);
    expect(DownloadItem.fromJson(job.toJson()).offlineUntil, job.offlineUntil);
    vault.broken = true;
    expect(await q.local(job.id), isNull);
    expect(job.state, DownloadState.completed);
    expect(job.failure, 'OFFLINE_KEY_STORAGE');
    vault.broken = false;
    expect(await q.local(job.id), isNotNull);
    expect(job.failure, isNull);
    final record = jsonDecode(vault.entries[job.id]!) as Map;
    record['expires'] = 1;
    vault.entries[job.id] = jsonEncode(record);
    await q.close();
    final restored = await boot(transport, vault: vault);
    expect(await restored.local(job.id), isNull);
    expect(restored.items.single.failure, 'OFFLINE_KEY_EXPIRED');
    await restored.resume(job.id);
    await _wait(() => restored.items.single.state == DownloadState.completed);
    expect(await restored.local(job.id, verify: true), isNotNull);
    expect(keyReads, 2);
    expect(reads, 1);
  });

  test(
      'AES pause and restart revalidate the plan and only transfer missing ciphertext',
      () async {
    final vault = _Vault();
    var second = false;
    final fetched = <int>[];
    _Mock factory() => _Mock((u, s, e, t) async {
          if (u.path.endsWith('.m3u8')) {
            return _reply(utf8.encode(
                _vod(12).replaceFirst('#EXTM3U', '#EXTM3U\n$encrypted')));
          }
          if (u.path.contains('/keys/')) return _credential();
          final part = int.parse(RegExp(r'part(\d+)').firstMatch(u.path)![1]!);
          if (second) {
            fetched.add(part);
          } else if (part >= 4) {
            await Future<void>.delayed(const Duration(milliseconds: 250));
          }
          return _reply(List.filled(32, part + 1));
        });
    final first = await boot(factory, vault: vault);
    final item = _job();
    await first.enqueue(item);
    await _wait(() => item.partsDone >= 4);
    await first.pause(item.id);
    await first.close();
    expect(vault.entries, isEmpty);
    final saved = item.partsDone;
    expect(saved, lessThan(12));
    second = true;
    final next = await boot(factory, vault: vault);
    await next.resume(item.id);
    await _wait(() => next.items.single.state == DownloadState.completed);
    expect(fetched, hasLength(12 - saved));
    expect(fetched, everyElement(greaterThanOrEqualTo(4)));
    expect(vault.entries, hasLength(1));
  });

  test(
      'authorized encrypted streams that switch to clear do not orphan device entries',
      () async {
    final vault = _Vault();
    var clear = false;
    final q = await boot(
        () => _Mock((u, s, e, t) async {
              if (u.path.endsWith('.m3u8')) {
                final list = _vod(1);
                return _reply(utf8.encode(clear
                    ? list
                    : list.replaceFirst('#EXTM3U', '#EXTM3U\n$encrypted')));
              }
              if (u.path.contains('/keys/')) return _credential();
              return _reply(clear ? _ts(1) : List.filled(48, 9));
            }),
        vault: vault);
    final item = await complete(q);
    final file = File.fromUri((await q.local(item.id))!);
    final record = vault.entries[item.id]!;
    vault.entries.clear();
    expect(await q.local(item.id), isNull);
    expect(item.failure, 'OFFLINE_KEY_MISSING');
    vault.entries[item.id] = record;
    clear = true;
    await q.resume(item.id);
    await _wait(() => item.state == DownloadState.completed);
    await q.close();
    expect(vault.entries, isEmpty);
    expect(await file.exists(), isFalse);
    expect(await File('${file.path}.ci-index').exists(), isFalse);
    final restarted = await boot(
        () => _Mock((u, s, e, t) async => fail('unexpected network')),
        vault: vault);
    expect((await restarted.local(item.id))!.path, endsWith('.ts'));
  });
  for (final changed in [false, true]) {
    test('AES checkpoint binds credential and IV, key changed=$changed',
        () async {
      final vault = _Vault()..broken = true;
      var reads = 0;
      var key = 33;
      _Mock transport() => _Mock((u, s, e, t) async {
            if (u.path.endsWith('.m3u8'))
              return _reply(utf8.encode(
                  '#EXTM3U\n$encrypted\n#EXTINF:1,\npart.ts\n#EXT-X-ENDLIST\n'));
            if (u.path.contains('/keys/')) return _credential(marker: key);
            reads++;
            return _reply(List.filled(32, key + 1));
          });
      final q = await boot(transport, vault: vault);
      final job = await complete(q);
      expect(job.failure, 'OFFLINE_KEY_STORAGE');
      expect(job.partsDone, 1);
      expect(await q.local(job.id), isNull);
      vault.broken = false;
      if (changed) key++;
      await q.resume(job.id);
      await _wait(() => job.state == DownloadState.completed);
      expect(reads, changed ? 2 : 1);
      final file = File.fromUri((await q.local(job.id))!);
      expect(await file.readAsBytes(), List.filled(32, key + 1));
    });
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
        'manual retry verifies compatible original/edited checkpoints after an unsafe key URI, oldSkip=$oldSkip',
        () async {
      final list = _vod(12).replaceFirst('#EXTINF:2.0,\npart2.ts',
          '#EXT-X-DISCONTINUITY\n#EXTINF:2,\nspot/0.ts\n#EXTINF:2,\nspot/1.ts\n#EXT-X-DISCONTINUITY\n#EXTINF:2.0,\npart2.ts');
      final requested = <int>[];
      int phase = 0;
      _Mock fixture() => _Mock((u, s, e, t) async {
            if (u.path.endsWith('.m3u8')) {
              final data = phase == 1
                  ? list.replaceFirst('#EXTM3U',
                      '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="https://127.0.0.1/access"')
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
            if (stage == 1) fail('unsafe host must not start fragment reads');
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
      expect(denied.items.single.failure, 'POLICY_DENIED');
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
