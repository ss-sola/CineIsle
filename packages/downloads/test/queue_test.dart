import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:test/test.dart';

final bytes = [
  0,
  0,
  0,
  20,
  ...ascii.encode('ftypisom'),
  ...List.generate(512, (i) => i % 256),
];
TransferGrant grant({
  bool plugin = true,
  bool video = true,
  String type = 'mp4',
}) =>
    TransferGrant(
      url:
          Uri.parse('https://media.example.org/signed.mp4?auth=MustNotPersist'),
      allowedHosts: ['media.example.org'],
      pluginAllowsDownload: plugin,
      itemAllowsDownload: video,
      format: type,
    );
DownloadItem job([String episode = '1']) => DownloadItem(
      sourceId: 'a',
      videoId: 'b',
      lineId: 'l',
      episodeId: episode,
      title: 'Demo',
      sourceName: 'demo provider',
      episodeLabel: episode,
    );

class _Transport implements Transport {
  final Future<TransferResponse> Function(int, String?) serve;
  _Transport(this.serve);
  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) =>
      serve(offset, validator);
  @override
  void cancel() {}
}

TransferResponse success() =>
    TransferResponse(200, bytes.length, Stream.value(bytes), etag: '"v1"');
Future<void> waitFor(bool Function() check) async {
  for (int i = 0; i < 300; i++) {
    if (check()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Timed out waiting for queue state');
}

void main() {
  late Directory dir;
  late Map<String, Map<String, dynamic>> rows;
  late List<DownloadQueue> queues;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('isle-offline-');
    rows = {};
    queues = [];
  });
  tearDown(() async {
    for (final q in queues) {
      await q.close();
    }
    await dir.delete(recursive: true);
  });
  Future<DownloadQueue> boot({
    GrantResolver? resolve,
    Directory? root,
    Directory? legacyRoot,
    Future<TransferResponse> Function(int, String?)? serve,
  }) async {
    final q = DownloadQueue(
      root: root ?? dir,
      legacyRoot: legacyRoot,
      save: (k, v) async {
        rows[k] = v;
      },
      delete: (k) async {
        rows.remove(k);
      },
      enabled: (s) => s == 'a',
      resolve: resolve ?? (j) async => grant(),
      transportFactory: () =>
          _Transport(serve ?? (offset, tag) async => success()),
    );
    queues.add(q);
    await q.initialize(rows.values.toList());
    return q;
  }

  test(
      'a directory occupying the partial path is left intact, other jobs proceed',
      () async {
    final q = await boot();
    final blocked = job('folder'), normal = job('other');
    final folder = await Directory('${dir.path}/${blocked.id}.part').create();
    final marker = await File('${folder.path}/marker').writeAsString('owner');
    await q.enqueue(blocked);
    await q.enqueue(normal);
    await waitFor(() => normal.state == DownloadState.completed);
    expect(blocked.failure, 'FILE_IO');
    await q.remove(blocked.id);
    expect(await marker.readAsString(), 'owner');
    expect(await q.local(normal.id, verify: true), isNotNull);
  });
  test(
      'replacing the download folder with a link cannot redirect playback, resume or deletion',
      () async {
    final root = Directory('${dir.path}/download');
    final q = await boot(root: root);
    final first = job('first');
    await q.enqueue(first);
    await waitFor(() => first.state == DownloadState.completed);
    final elsewhere = await root.rename('${dir.path}/moved');
    final f = File('${elsewhere.path}/${first.id}.mp4');
    final link = Link(root.path);
    if (Platform.isWindows) {
      // A junction exercises directory redirection without developer mode
      // or the Windows privilege required to create symbolic links.
      final result = await Process.run('powershell.exe', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r'New-Item -ItemType Junction -Path $env:CINE_TEST_LINK -Target $env:CINE_TEST_TARGET -ErrorAction Stop'
      ], environment: {
        'CINE_TEST_LINK': root.absolute.path,
        'CINE_TEST_TARGET': elsewhere.absolute.path
      });
      expect(result.exitCode, 0, reason: result.stderr.toString());
    } else {
      await link.create(elsewhere.path);
    }
    try {
      expect(await q.local(first.id), isNull);
      expect(first.failure, 'FILE_MISSING');
      await q.remove(first.id);
      expect(await f.readAsBytes(), bytes);
      final second = job('second');
      await q.enqueue(second);
      await waitFor(() => second.state == DownloadState.failed);
      expect(second.failure, 'DOWNLOAD_FOLDER_UNWRITABLE');
      expect(await elsewhere.list().toList(), hasLength(1));
    } finally {
      await link.delete();
    }
  });
  test(
      'pause all stops the reader before the next job, then resume honors playback priority',
      () async {
    final started = <String>[];
    final q = await boot(resolve: (j) async {
      started.add(j.episodeId);
      if (started.length == 1) return Completer<TransferGrant>().future;
      return grant();
    });
    final jobs = [job('a'), job('b'), job('c')];
    for (final j in jobs) {
      await q.enqueue(j);
    }
    await waitFor(() => started.isNotEmpty);
    expect(await q.pauseAll(), 3);
    expect(started, ['a']);
    expect(rows.values.every((v) => v['status'] == 'paused'), true);
    q.prioritizePlayback(true);
    expect(await q.resumePaused(), 3);
    expect(await q.resumePaused(), 0);
    expect(started, ['a']);
    expect(jobs.every((j) => j.state == DownloadState.queued), true);
    q.prioritizePlayback(false);
    await waitFor(() => jobs.every((j) => j.state == DownloadState.completed));
    expect(started, ['a', 'a', 'b', 'c']);
    expect(await q.pauseAll(), 0);
    expect(await q.retryFailed(), 0);
    expect(q.items.every((j) => j.bytesPerSecond == 0 && j.secondsLeft == null),
        true);
  });
  test('retry failed leaves disabled and manually paused jobs untouched',
      () async {
    final disabled = DownloadItem(
        sourceId: 'disabled',
        videoId: 'x',
        lineId: '1',
        episodeId: '1',
        title: 'Test',
        sourceName: 'offline',
        episodeLabel: '1');
    final paused = job('manual'), failed = job('failed');
    rows[disabled.id] = disabled.toJson()..['status'] = 'failed';
    rows[paused.id] = paused.toJson()..['status'] = 'paused';
    rows[failed.id] = failed.toJson()..['status'] = 'failed';
    final q = await boot();
    q.prioritizePlayback(true);
    expect(await q.retryFailed(), 1);
    expect(rows[failed.id]!['status'], 'queued');
    expect(rows[paused.id]!['status'], 'paused');
    expect(rows[disabled.id]!['status'], 'failed');
    expect(await q.pauseAll(), 1);
    expect(rows[failed.id]!['status'], 'paused');
    expect(await q.resumePaused(), 2);
  });
  test('malformed record cannot prevent recovering unrelated jobs', () async {
    final ok = job();
    rows[ok.id] = ok.toJson();
    rows['bad'] = {'id': 'bad', 'title': 'x', 'bytes': -1};
    final q = await boot();
    expect(q.items.single.id, ok.id);
    expect(q.unreadableRows, 1);
    expect(rows.containsKey('bad'), true);
  });
  test(
      'rolling byte rate and estimate clear at completion and never enter checkpoints',
      () async {
    final end = Completer<void>();
    Stream<List<int>> body() async* {
      await Future<void>.delayed(const Duration(milliseconds: 720));
      yield bytes.sublist(0, 100);
      await end.future;
      yield bytes.sublist(100);
    }

    final q = await boot(
        serve: (o, t) async => TransferResponse(200, bytes.length, body()));
    final j = job();
    await q.enqueue(j);
    await waitFor(() => j.bytesPerSecond > 0);
    expect(j.secondsLeft, greaterThan(0));
    expect(j.toJson().containsKey('bytesPerSecond'), false);
    end.complete();
    await waitFor(() => j.state == DownloadState.completed);
    expect(j.bytesPerSecond, 0);
    expect(j.secondsLeft, isNull);
  });

  test(
      'new downloads land directly in install/download, old offline items remain usable',
      () async {
    final legacy = Directory('${dir.path}/user-data/offline');
    final current = Directory('${dir.path}/install/download');
    final old = await boot(root: legacy);
    final j = job('old');
    await old.enqueue(j);
    await waitFor(() => j.state == DownloadState.completed);
    await old.close();
    final q = await boot(root: current, legacyRoot: legacy);
    expect(File.fromUri((await q.local(j.id))!).parent.uri, legacy.uri);
    final added = job('new');
    await q.enqueue(added);
    await waitFor(() => added.state == DownloadState.completed);
    final out = File.fromUri((await q.local(added.id, verify: true))!);
    expect(out.parent.uri, current.uri);
    expect(await out.readAsBytes(), bytes);
    expect(current.listSync().where((f) => f.path.endsWith('.part')), isEmpty);
  });
  test(
      'a blocked download folder cannot prevent startup or save in another location',
      () async {
    final file =
        await File('${dir.path}/download').writeAsString('belongs to user');
    final q = await boot(root: Directory(file.path));
    final j = job();
    await q.enqueue(j);
    await waitFor(() => j.state == DownloadState.failed);
    expect(j.failure, 'DOWNLOAD_FOLDER_UNWRITABLE');
    expect(await file.readAsString(), 'belongs to user');
  });
  test('MP4 write, deduplication, restart and corruption detection', () async {
    final q = await boot();
    final j = job();
    expect(await q.enqueue(j), isTrue);
    expect(await q.enqueue(job()), isFalse);
    await waitFor(() => j.state == DownloadState.completed);
    final f = File.fromUri((await q.local(j.id, verify: true))!);
    expect(await f.readAsBytes(), bytes);
    expect(jsonEncode(rows), isNot(contains('MustNotPersist')));
    await q.close();
    final q2 = await boot();
    expect(await q2.local(j.id, verify: true), isNotNull);
    await f.writeAsBytes(List.filled(bytes.length, 0));
    await f
        .setLastModified(DateTime.now().subtract(const Duration(seconds: 10)));
    expect(await q2.local(j.id), isNull);
    await q2.remove(j.id);
    expect(rows, isEmpty);
    expect(f.existsSync(), isFalse);
  });
  test(
    'priority blocks new transfers and resumes partial file with matching ETag',
    () async {
      final offsets = <int>[];
      final q = await boot(
        serve: (offset, tag) async {
          offsets.add(offset);
          if (offset == 0) {
            final stream = StreamController<List<int>>();
            stream.add(bytes.sublist(0, 64));
            return TransferResponse(
              200,
              bytes.length,
              stream.stream,
              etag: '"v1"',
            );
          }
          expect(tag, '"v1"');
          return TransferResponse(
            206,
            bytes.length - offset,
            Stream.value(bytes.sublist(offset)),
            range: 'bytes $offset-${bytes.length - 1}/${bytes.length}',
            etag: tag,
          );
        },
      );
      final j = job();
      q.prioritizePlayback(true);
      await q.enqueue(j);
      expect(offsets, isEmpty);
      q.prioritizePlayback(false);
      await waitFor(() => j.bytes == 64);
      q.prioritizePlayback(true);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(j.state, DownloadState.queued);
      q.prioritizePlayback(false);
      await waitFor(() => j.state == DownloadState.completed);
      expect(offsets, [0, 64]);
      expect(await File.fromUri((await q.local(j.id))!).readAsBytes(), bytes);
    },
  );
  test(
    'discard stale range rather than combining different versions',
    () async {
      final j = job();
      rows[j.id] = {
        ...j.toJson(),
        'validator': '"old"',
        'total': bytes.length,
        'status': 'paused',
      };
      await File('${dir.path}/${j.id}.part').writeAsBytes([1, 2, 3]);
      final offsets = <int>[];
      final q = await boot(
        serve: (offset, v) async {
          offsets.add(offset);
          if (offset == 0) return success();
          return TransferResponse(
            206,
            bytes.length - 3,
            Stream.value(bytes.sublist(3)),
            etag: '"new"',
            range: 'bytes 3-${bytes.length - 1}/${bytes.length}',
          );
        },
      );
      await q.resume(j.id);
      await waitFor(() => q.items.single.state == DownloadState.completed);
      expect(offsets, [3, 0]);
    },
  );
  test('manual pause during resolution prevents stale writes', () async {
    final gate = Completer<TransferGrant>();
    final q = await boot(resolve: (j) => gate.future);
    final j = job();
    await q.enqueue(j);
    await waitFor(() => j.state == DownloadState.resolving);
    await q.pause(j.id);
    gate.complete(grant());
    expect(j.state, DownloadState.paused);
    expect(dir.listSync(), isEmpty);
  });
  test('explicit dual authorization, media format and type sniffing', () async {
    for (final g in [
      grant(plugin: false),
      grant(video: false),
      grant(type: 'hls'),
    ]) {
      expect(g.validate, throwsA(isA<TransferFailure>()));
    }
    final q = await boot(
      serve: (_, __) async =>
          TransferResponse(200, 16, Stream.value(List.filled(16, 0))),
    );
    final j = job();
    await q.enqueue(j);
    await waitFor(() => j.state == DownloadState.failed);
    expect(j.failure, 'INVALID_MP4');
    expect(await q.local(j.id), isNull);
  });
  test('one expired address refresh, no endless retry', () async {
    var count = 0;
    final q = await boot(
      serve: (_, __) async {
        count++;
        throw const TransferFailure('EXPIRED');
      },
    );
    final j = job();
    await q.enqueue(j);
    await waitFor(() => j.state == DownloadState.failed);
    expect(count, 2);
  });
  test('public network address filters', () {
    for (final ip in [
      '::1',
      '::ffff:127.0.0.1',
      '127.0.0.1',
      '169.254.2.5',
      '10.1.2.1',
      '192.168.1.1',
      'fd00::f',
      '198.51.100.1',
      '192.0.2.1',
      '192.88.99.1',
    ]) {
      expect(PublicHttp.isGlobal(InternetAddress(ip)), isFalse);
    }
    for (final ip in ['1.1.1.1', '198.51.101.1', '192.88.100.1', '192.0.3.1']) {
      expect(PublicHttp.isGlobal(InternetAddress(ip)), isTrue);
    }
    for (final url in [
      'https://example.org@media.example.org/a',
      'https://media.example.org:999/a',
      'https://localhost/a',
      'http://media.example.org/a',
    ]) {
      expect(
        () => PublicHttp.check(Uri.parse(url), ['media.example.org']),
        throwsA(isA<TransferFailure>()),
      );
    }
  });
  test('direct and proxied playback reject non-public or ambiguous DNS results',
      () {
    final public = InternetAddress('1.1.1.1');
    final local = InternetAddress('127.0.0.1');
    final fake = InternetAddress('198.18.5.6');
    final fake6 = InternetAddress('2001:2::ab');
    expect(PublicHttp.canConnect([fake, fake6], viaLocalProxy: true), isTrue);
    expect(PublicHttp.canConnect([fake, fake6]), isFalse);
    expect(
        PublicHttp.canConnect([fake6, InternetAddress('fd00::3')],
            viaLocalProxy: true),
        isFalse);
    expect(PublicHttp.isProxyAddress(InternetAddress('2001:2:1::8')), isFalse);
    expect(PublicHttp.isProxyAddress(InternetAddress('2001:db8::1')), isFalse);
    expect(PublicHttp.canConnect([public]), isTrue);
    expect(PublicHttp.canConnect([fake]), isFalse);
    expect(PublicHttp.canConnect([fake], viaLocalProxy: true), isTrue);
    for (final list in <List<InternetAddress>>[
      [],
      [local],
      [public, local],
      [fake, local],
      [fake, public],
      [InternetAddress('::1')],
      [InternetAddress('169.254.169.254')]
    ]) {
      expect(PublicHttp.canConnect(list), isFalse);
      expect(PublicHttp.canConnect(list, viaLocalProxy: true), isFalse);
    }
  });
  test('dynamic playback permit is per request, separate from download hosts',
      () {
    const allowed = ['old.example.org'];
    final cdn = Uri.parse('https://other.example.org/movie.mp4');
    PublicHttp.check(cdn, allowed, playbackUrl: (u) => u.host == cdn.host);
    expect(
        () => PublicHttp.check(cdn, allowed), throwsA(isA<TransferFailure>()));
    for (final entry in [
      'http://other.example.org/movie.mp4',
      'https://other.example.org:80/movie.mp4',
      'https://user@other.example.org/movie.mp4',
      'https://127.0.0.1/a.mp4',
      'https://[::1]/a.mp4',
      'https://bad.local/v.mp4'
    ]) {
      expect(
          () => PublicHttp.check(Uri.parse(entry), allowed,
              playbackUrl: (_) => true),
          throwsA(isA<TransferFailure>()));
    }
  });
  test(
      'loopback proxy is opt-in, isolated and restricted to exact built-in hosts',
      () {
    final site = PublicHttp(builtIn: true);
    final other = PublicHttp();
    addTearDown(() {
      PublicHttp.localProxyHosts = const {};
      site.close();
      other.close();
    });
    final endpoint = Uri.parse('https://media.example.org/video.mp4');
    expect(site.useLocalProxy(endpoint), isFalse);
    PublicHttp.localProxyHosts = const {'media.example.org'};
    expect(site.useLocalProxy(endpoint), isTrue);
    expect(other.useLocalProxy(endpoint), isFalse);
    for (final raw in [
      'http://media.example.org/a',
      'https://media.example.org.evil.example/a',
      'https://media.example.org:123/a',
      'https://user@media.example.org/a'
    ]) {
      expect(site.useLocalProxy(Uri.parse(raw)), isFalse);
    }
  });
}
