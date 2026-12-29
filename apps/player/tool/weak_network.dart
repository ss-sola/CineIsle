part of 'windows_site_check.dart';

/// Only linked into the opt-in, muted QA executable. All data originates from
/// an offline FFmpeg test pattern. The transport never contacts any host.
final class _PatternSource implements SourceProvider {
  @override
  final manifest = SourceManifest(
    id: 'org.example.seekpattern',
    name: '本机弱网测试',
    version: '1.0.0',
    type: 'http',
    baseUrl: Uri.parse('https://api.example.org/'),
  );
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async =>
      const SearchPage(items: []);
  @override
  Future<VideoDetail> detail(String videoId) async => const VideoDetail(
    id: 'pattern',
    title: '弱网恢复测试',
    lines: [
      PlayLine(
        id: 'a',
        name: '测试线路',
        episodes: [Episode(id: '1', title: '第 1 集', number: 1)],
      ),
    ],
  );
  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async => MediaTarget(
    type: 'hls',
    url: Uri.parse('https://media.example.org/movie.m3u8'),
  );
}

Future<void> exerciseWeakNetwork(String test) async {
  final source = _PatternSource();
  final attempts = <int, int>{};
  var transferred = 0;
  var stalls = 0;
  var stallMs = 0;
  final clock = Stopwatch()..start();
  final files = Directory('${_folder.path}/fixture');
  if (!await files.exists()) throw StateError('Missing offline test pattern');
  final injected = <int>{};
  Future<MediaResponse> fetch(
    Uri url,
    List<String> hosts,
    String? header,
  ) async {
    if (url.path.contains('/intermission/')) {
      record('unexpected-spot-request');
      throw const SourceException('NOT_FOUND');
    }
    final name = url.pathSegments.last;
    final match = RegExp(r'^part([0-9]{3})\.ts$').firstMatch(name);
    if (match == null && name != 'movie.m3u8')
      throw const SourceException('INVALID_RESPONSE');
    final part = match == null ? -1 : int.parse(match[1]!);
    final count = attempts.update(part, (v) => v + 1, ifAbsent: () => 1);
    final body = await File('${files.path}/$name').readAsBytes();
    if (part < 0 && test == 'splice') {
      final raw = utf8.decode(body).replaceAll('\r\n', '\n');
      const next = '#EXTINF:2.000000,\npart025.ts';
      if (!raw.contains(next)) throw StateError('Test fixture shape');
      final scripted = utf8.encode(
        raw.replaceFirst(
          next,
          '#EXT-X-DISCONTINUITY\n#EXTINF:2,\nintermission/spot000.ts\n'
          '#EXTINF:2,\nintermission/spot001.ts\n#EXT-X-DISCONTINUITY\n$next',
        ),
      );
      return MediaResponse(
        url,
        200,
        Stream.value(scripted),
        length: scripted.length,
      );
    }
    if (part < 0)
      return MediaResponse(url, 200, Stream.value(body), length: body.length);
    record('fixture-get', {'part': part, 'count': count});
    final release = _log.where((e) => e['event'] == 'seek-start').length;
    final fault = release > 0 && part >= 8 && injected.add(release);
    final lag = (test == 'blocked' && part == 3 && count == 1)
        ? 6400
        : test == 'local'
        ? 5
        : 650;
    await Future<void>.delayed(Duration(milliseconds: lag));
    if (fault && test == 'temporary') {
      record('fixture-503', {'part': part});
      return MediaResponse(url, 503, const Stream.empty(), length: 0);
    }
    final range = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(header ?? '');
    if (header != null && range == null) throw StateError('Unexpected range');
    final start = range == null ? 0 : int.parse(range[1]!);
    final end = range == null || range[2]!.isEmpty
        ? body.length - 1
        : int.parse(range[2]!);
    if (start > end || end >= body.length)
      return MediaResponse(url, 416, const Stream.empty());
    Stream<List<int>> bytes() async* {
      for (int at = start; at <= end; at += 16384) {
        if (test != 'local')
          await Future<void>.delayed(const Duration(milliseconds: 42));
        if (test == 'broken' && fault && at >= start + 32768) {
          record('fixture-disconnect', {'part': part, 'bytes': at - start});
          throw const HttpException('Interrupted test response');
        }
        final out = body.sublist(at, (at + 16384).clamp(0, end + 1));
        transferred += out.length;
        yield out;
      }
    }

    return MediaResponse(
      url,
      header == null ? 200 : 206,
      bytes(),
      length: end - start + 1,
      contentRange: header == null ? null : 'bytes $start-$end/${body.length}',
      mimeType: 'video/mp2t',
      etag: '"fragment-$part"',
    );
  }

  record('fixture-start', {'case': test});
  final saved = int.tryParse(_settings['CINE_SITE_BOOKMARK'] ?? '') ?? 0;
  final request = PlayerRequest(
    source: source,
    detail: await source.detail('pattern'),
    lineId: 'a',
    episodeId: '1',
    network: 'wifi',
    startAt: Duration(milliseconds: saved),
    savedDuration: Duration(
      milliseconds: int.tryParse(_settings['CINE_SITE_DURATION'] ?? '') ?? 0,
    ),
    onProgress: (p) => record('checkpoint', {'at': p.position.inMilliseconds}),
  );
  runApp(
    RepaintBoundary(
      key: _root,
      child: MaterialApp(
        theme: cineIsleTheme(),
        home: CinePlayerPage(request: request, mediaFetch: fetch),
      ),
    ),
  );
  await until(() => visiblePlayer != null || member('retry') != null, 36000);
  final active = visiblePlayer;
  if (active == null) throw StateError('Fixture open failed');
  record('fixture-ready', {
    'elapsedMs': clock.elapsedMilliseconds,
    'durationMs': active.duration.inMilliseconds,
  });
  int? bufferingSince;
  void listen() {
    if (active.buffering) {
      if (bufferingSince == null) stalls++;
      bufferingSince ??= clock.elapsedMilliseconds;
    } else if (bufferingSince != null) {
      stallMs += clock.elapsedMilliseconds - bufferingSince!;
      bufferingSince = null;
    }
  }

  active.addListener(listen);
  await frame(1150);
  if (saved > 0)
    record('bookmark-check', {
      'saved': saved,
      'at': active.position.inMilliseconds,
      'pts': (await active.presentedPosition())?.inMilliseconds,
    });
  if (_settings['CINE_SITE_EDGE'] case final at?) {
    await exerciseEdgeTimeline(int.parse(at));
  } else {
    await exerciseSeeks(_settings['CINE_SITE_SEEK'] ?? '26,67,26,95');
  }
  active.removeListener(listen);
  record('fixture-result', {
    'mode': test,
    'bytes': transferred,
    'distinct': attempts.length - 1,
    'reads': attempts.values.fold<int>(-1, (a, b) => a + b),
    'stalls': stalls,
    'bufferMs':
        stallMs +
        (bufferingSince == null
            ? 0
            : clock.elapsedMilliseconds - bufferingSince!),
    'error': active.failure != null,
  });
  runApp(const SizedBox.shrink());
  await frame(300);
}
