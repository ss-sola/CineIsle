part of 'windows_site_check.dart';

/// The authorized transport is local to this test entrypoint. It reads a
/// silent, user-generated test pattern and never opens the network.
final class _FixtureTransport implements Transport {
  _FixtureTransport(this.clip, this.offsets, this.shouldFail);
  final File clip;
  final List<int> offsets;
  final bool Function(String) shouldFail;
  bool _closed = false;

  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) async {
    grant.validate();
    if (grant.url.host != 'media.example.org')
      throw StateError('Unexpected origin');
    if (shouldFail(grant.url.path)) throw const TransferFailure('UNAVAILABLE');
    final length = await clip.length();
    offsets.add(offset);
    const etag = '"test-pattern-v1"';
    if (offset > 0 && validator != etag)
      throw StateError('Resume without a stable tag');
    Stream<List<int>> read() async* {
      await for (final chunk in clip.openRead(offset)) {
        if (_closed) return;
        await Future<void>.delayed(const Duration(milliseconds: 145));
        if (!_closed) yield chunk;
      }
    }

    return TransferResponse(
      offset == 0 ? 200 : 206,
      length - offset,
      read(),
      etag: etag,
      range: offset == 0 ? null : 'bytes $offset-${length - 1}/$length',
    );
  }

  @override
  void cancel() {
    _closed = true;
  }
}

Future<void> exerciseDownloads(Directory profile) async {
  final source = File('${_folder.path}/transfer.mp4');
  if (!await source.exists() || await source.length() > 6 * 1024 * 1024)
    throw StateError('Missing pattern');
  const title = '离线测试片';
  const id = 'org.example.transfer';
  const video = 'pattern';
  final manifest = SourceManifest.fromJson({
    'apiVersion': 1,
    'id': id,
    'type': 'http',
    'name': '本机测试插件',
    'version': '1.0.0',
    'baseUrl': 'https://api.example.org/v1/',
    'capabilities': ['search', 'detail', 'play', 'download'],
  });
  final provider = HttpSourceProvider(
    manifest: manifest,
    post: (address, payload) async {
      if (address.path.endsWith('search'))
        return {
          'items': [
            {'id': video, 'title': title},
          ],
          'page': 1,
          'hasMore': false,
        };
      if (address.path.endsWith('detail'))
        return {
          'id': video,
          'pluginId': id,
          'complete': true,
          'title': title,
          'lines': [
            {
              'id': 'primary',
              'name': '离线测试',
              'episodes': [
                for (int n = 1; n <= 3; n++)
                  {'id': '$n', 'number': n, 'title': '第 $n 集'},
              ],
            },
          ],
        };
      return {
        'kind': 'media',
        'type': 'mp4',
        'url': 'https://media.example.org/${payload['episodeId']}.mp4',
        'downloadAllowed': true,
      };
    },
  );
  final store = CineStore.open(File('${profile.path}/cineisle.sqlite'));
  await store.ready();
  final app = AppController(
    db: store,
    directory: profile,
    webProfiles: {},
    installation: InstallFolders(_folder),
    registry: SourceRegistry(providers: [provider]),
  );
  record('offline-start', {'bytes': await source.length()});
  final offsets = <int>[];
  bool failed = false;
  bool rejectOnce(String path) {
    if (path != '/3.mp4' || failed) return false;
    failed = true;
    return true;
  }

  await app.initialize(
    monitorNetwork: false,
    downloadTransport: () => _FixtureTransport(source, offsets, rejectOnce),
  );
  runApp(
    RepaintBoundary(
      key: _root,
      child: CineIsleApp(bootstrap: () async => app),
    ),
  );
  if (!await until(() => member('keyword') != null, 6000))
    throw StateError('Offline app startup');
  final input = member('keyword')!.widget as TextField;
  input.controller!.text = title;
  input.onChanged?.call(title);
  await frame();
  await activate('submit-search');
  await until(() => member('caption-$id-$video') != null, 5000);
  await activate('caption-$id-$video');
  await until(() => member('pick-download') != null, 5000);
  await shot('download-detail');
  await activate('pick-download');
  await activate('select-all');
  await shot('download-picker');
  await activate('enqueue');
  await until(() => app.queue.items.any((j) => j.bytesPerSecond > 0), 7000);
  await shot('queue-progress');
  await activate('queue-pauseAll');
  final paused = app.queue.items
      .where((j) => j.state == DownloadState.paused)
      .length;
  final offset = app.queue.items.first.bytes;
  await shot('queue-paused');
  await activate('queue-resumePaused');
  await until(
    () => app.queue.items.any((j) => j.state == DownloadState.failed),
    20000,
  );
  await shot('queue-failed');
  await activate('queue-retryFailed');
  if (!await until(
    () => app.queue.items.every((j) => j.state == DownloadState.completed),
    20000,
  )) {
    throw StateError('Transfer did not finish');
  }
  bool verified = true;
  for (final j in app.queue.items) {
    final file = await app.queue.local(j.id, verify: true);
    if (file == null ||
        await File.fromUri(file).length() != await source.length())
      verified = false;
  }
  await activate('queue-complete');
  await shot('queue-completed');
  record('queue-verified', {
    'paused': paused,
    'offset': offset,
    'offsetReused': offset > 0 && offsets.contains(offset),
    'failedOnce': failed,
    'verified': verified,
    'count': app.queue.items.length,
  });
  await activate('download-${app.queue.items.first.id}-play');
  await until(() => visiblePlayer != null || member('retry') != null, 14000);
  final first = visiblePlayer;
  final firstPosition = first?.position.inMilliseconds ?? 0;
  await frame(1600);
  final playing =
      first != null && first.position.inMilliseconds > firstPosition;
  await shot('local-playing');
  await activate('back');
  await frame(500);
  await app.flush();
  final saved = app.history.firstOrNull?.positionMs ?? 0;
  runApp(const SizedBox.shrink());
  await frame(150);
  await app.close();
  final restored = await AppController.open(
    profile,
    installationDirectory: _folder,
  );
  runApp(
    RepaintBoundary(
      key: _root,
      child: CineIsleApp(bootstrap: () async => restored),
    ),
  );
  await until(() => member('nav-library') != null, 6000);
  await activate('nav-library');
  await frame(400);
  await shot('local-library');
  await activate('poster-$id-$video');
  await until(() => visiblePlayer != null || member('retry') != null, 18000);
  final resumed = visiblePlayer;
  final resumeAt = resumed?.position.inMilliseconds ?? 0;
  await frame(1400);
  record('offline-reopen', {
    'firstPlayback': playing,
    'sources': restored.sources.length,
    'fromMs': saved,
    'positionMs': resumeAt,
    'count': restored.queue.items.length,
    'advancing': resumed != null && resumed.position.inMilliseconds > resumeAt,
  });
  await shot('local-reopened');
}
