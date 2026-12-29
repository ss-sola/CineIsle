part of 'windows_site_check.dart';

/// A separate, entirely local transport for release-mode multi-isolate tests.
final class _FilePieces implements SegmentTransport {
  _FilePieces(this.root, this.stats);
  final String root;
  final SendPort stats;
  bool closed = false;
  @override
  SegmentTransport fork() => _FilePieces(root, stats);
  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) => throw StateError('Segment transport required');
  @override
  void cancel() => closed = true;
  @override
  Future<TransferResponse> fetch(
    TransferGrant grant,
    Uri uri, {
    int? start,
    int? end,
    String? validator,
    bool fragment = false,
  }) async {
    final name = uri.pathSegments.last;
    if (!RegExp(r'^(movie\.m3u8|part\d{3}\.ts|movie\.mp4)$').hasMatch(name))
      throw StateError('Unknown test file');
    final file = File('$root/$name');
    final length = await file.length();
    final a = start ?? 0, b = (end ?? length - 1).clamp(0, length - 1);
    if (name.endsWith('ts') || validator != null) {
      stats.send((Isolate.current.controlPort, name, a));
    }
    await Future<void>.delayed(
      Duration(milliseconds: name.endsWith('ts') ? 190 : 120),
    );
    if (closed) throw const TransferFailure('CANCELLED');
    Stream<List<int>> bytes() async* {
      await for (final data in file.openRead(a, b + 1)) {
        if (closed) throw const TransferFailure('CANCELLED');
        await Future<void>.delayed(const Duration(milliseconds: 30));
        yield data;
      }
    }

    return TransferResponse(
      start == null ? 200 : 206,
      b - a + 1,
      bytes(),
      effective: uri,
      range: start == null ? null : 'bytes $a-$b/$length',
      etag: '"clip-v1"',
    );
  }
}

Future<void> exercisePieces(Directory profile) async {
  final stats = ReceivePort();
  final workers = <SendPort>{};
  final calls = <String, int>{};
  stats.listen((msg) {
    if (msg is (SendPort, String, int)) {
      workers.add(msg.$1);
      calls.update('${msg.$2}/${msg.$3}', (n) => n + 1, ifAbsent: () => 1);
    }
  });
  final dir = '${_folder.path}/fixture';
  const title = '分片测试片', id = 'org.example.pieces', vid = 'clip';
  final endpoint = HttpSourceProvider(
    manifest: SourceManifest.fromJson({
      'apiVersion': 1,
      'id': id,
      'type': 'http',
      'name': '本机播放插件',
      'version': '1.0.0',
      'baseUrl': 'https://api.example.org/v1/',
      'capabilities': ['search', 'detail', 'play'],
    }),
    post: (uri, payload) async {
      if (uri.path.endsWith('search'))
        return {
          'items': [
            {'id': vid, 'title': title},
          ],
          'page': 1,
          'hasMore': false,
        };
      if (uri.path.endsWith('detail'))
        return {
          'id': vid,
          'pluginId': id,
          'complete': true,
          'title': title,
          'lines': [
            {
              'id': 'a',
              'name': '主线路',
              'episodes': [
                for (int i = 1; i <= 2; i++)
                  {'id': '$i', 'number': i, 'title': '第 $i 集'},
              ],
            },
          ],
        };
      final hls = payload['episodeId'] == '1';
      return {
        'kind': 'media',
        'type': hls ? 'hls' : 'mp4',
        'url': 'https://dynamic.example.org/movie.${hls ? 'm3u8' : 'mp4'}',
      };
    },
  );
  Future<AppController> create() async {
    final data = CineStore.open(File('${profile.path}/cineisle.sqlite'));
    await data.ready();
    final app = AppController(
      db: data,
      directory: profile,
      webProfiles: {},
      installation: InstallFolders(_folder),
      registry: SourceRegistry(providers: [endpoint]),
    );
    await app.initialize(
      monitorNetwork: false,
      downloadTransport: () => _FilePieces(dir, stats.sendPort),
    );
    return app;
  }

  void show(AppController app) => runApp(
    RepaintBoundary(
      key: _root,
      child: CineIsleApp(bootstrap: () async => app),
    ),
  );
  try {
    final app = await create();
    show(app);
    await until(() => member('keyword') != null, 6000);
    final input = member('keyword')!.widget as TextField;
    input.controller!.text = title;
    input.onChanged?.call(title);
    await frame();
    await activate('submit-search');
    await until(() => member('caption-$id-$vid') != null, 5500);
    await activate('caption-$id-$vid');
    await until(() => member('pick-download') != null, 5500);
    await shot('parts-detail');
    await activate('pick-download');
    await activate('select-all');
    await shot('parts-picker');
    await activate('enqueue');
    await until(
      () =>
          app.queue.items.firstOrNull?.state == DownloadState.failed ||
          (app.queue.items.firstOrNull?.partsDone ?? 0) >= 8,
      13000,
    );
    final initial = app.queue.items.first;
    record('parts-start', {
      'jobs': app.queue.items.length,
      'lanes': initial.workers,
      'workers': workers.length,
      'parts': initial.partCount,
      'finished': initial.partsDone,
      'error': initial.failure,
    });
    await shot('parts-progress');
    await activate('queue-pauseAll');
    final paused = initial.partsDone;
    record('parts-paused', {'count': paused, 'bytes': initial.bytes});
    await shot('parts-paused');
    runApp(const SizedBox.shrink());
    await frame(160);
    await app.close();
    final next = await create();
    show(next);
    await until(() => member('nav-downloads') != null, 6000);
    await activate('nav-downloads');
    await activate('queue-resumePaused');
    await until(
      () => next.queue.items.every(
        (j) => const {
          DownloadState.completed,
          DownloadState.failed,
        }.contains(j.state),
      ),
      38000,
    );
    final done = next.queue.items;
    final verified = <bool>[];
    for (final item in done) {
      verified.add(await next.queue.local(item.id, verify: true) != null);
    }
    record('parts-complete', {
      'passes': verified,
      'parts': done.map((j) => j.partCount).toList(),
      'bytes': done.map((j) => j.bytes).toList(),
      'errors': done.map((j) => j.failure).toList(),
      'unique': calls.length,
      'repeated': calls.values.where((c) => c > 1).length,
      'preserved': paused > 0 && calls['part000.ts/0'] == 1,
    });
    if (verified.contains(false)) return;
    await activate('queue-complete');
    await shot('parts-completed');
    runApp(const SizedBox.shrink());
    await frame(180);
    await next.close();
    final local = await AppController.open(
      profile,
      installationDirectory: _folder,
    );
    show(local);
    await until(() => member('nav-downloads') != null, 6000);
    await activate('nav-downloads');
    await activate('queue-complete');
    for (final item in done) {
      await activate('download-${item.id}-play');
      await until(
        () => visiblePlayer != null || member('retry') != null,
        20000,
      );
      final playing = visiblePlayer;
      final from = playing?.position.inMilliseconds ?? 0;
      await frame(1450);
      await _revealControls();
      record('parts-local', {
        'id': item.episodeId,
        'otherProfiles': local.sources.length,
        'fixtureRemoved': local.sources.every((s) => s.id != id),
        'remoteRate': member('network-rate') != null,
        'duration': playing?.duration.inMilliseconds,
        'frame': playing?.hasVisualFrame,
        'advanced': playing != null && playing.position.inMilliseconds > from,
      });
      await shot('parts-local-${item.episodeId}');
      if (item.episodeId == '1' && playing != null)
        await exerciseSeeks('67,26');
      await activate('back');
      await frame(650);
    }
  } finally {
    stats.close();
  }
}
