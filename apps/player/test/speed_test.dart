import 'dart:async';

import 'package:cineisle/src/speed_probe.dart';
import 'package:cineisle/src/line_test_dialog.dart';
import 'package:cineisle/src/speed_test.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Provider implements SourceProvider {
  _Provider(this.name);
  final String name;
  final calls = <String>[];
  String? error;
  Future<SearchPage>? pending;
  Future<void>? waitDetail;
  final lineGates = <String, Completer<void>>{};
  String detailTitle = "样片";
  Uri baseUrl = Uri.parse('https://api.example.org/');
  @override
  SourceManifest get manifest => SourceManifest(
    id: 'org.example.$name',
    name: '示例片源 $name',
    version: '1.0.0',
    type: 'http',
    baseUrl: baseUrl,
  );
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async {
    calls.add('search');
    return pending ??
        const SearchPage(
          items: [
            VideoSummary(id: 'later', title: '样片第二季'),
            VideoSummary(id: 'first', title: '样片'),
          ],
        );
  }

  @override
  Future<VideoDetail> detail(String videoId) async {
    calls.add('detail:$videoId');
    if (waitDetail != null) await waitDetail;
    return VideoDetail(
      id: videoId,
      title: detailTitle,
      lines: const [
        PlayLine(
          id: 'film',
          name: '电影',
          episodes: [Episode(id: '1', title: 'HD')],
        ),
        PlayLine(
          id: 'main',
          name: '主',
          episodes: [Episode(id: '22', title: '第02集v2')],
        ),
        PlayLine(
          id: 'backup',
          name: '备',
          episodes: [Episode(id: '1', title: '第02集', number: 2)],
        ),
      ],
    );
  }

  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    calls.add('play:$lineId:$episodeId');
    if (lineGates[lineId] case final gate?) await gate.future;
    if (error != null) throw SourceException(error!);
    return MediaTarget(
      type: 'mp4',
      url: Uri.parse('https://cdn.example.org/clip.mp4'),
    );
  }
}

class _Muted extends PlaybackBackend {
  bool released = false;
  Timer? progress;
  int activated = 0;
  @override
  bool get hasVisualFrame => true;
  @override
  Widget buildSurface() => const SizedBox.shrink();
  @override
  Future<void> open(Uri location, Duration start, double rate) async {
    playing = true;
    progress = Timer(const Duration(milliseconds: 50), () {
      position = const Duration(milliseconds: 420);
      notifyListeners();
    });
  }

  @override
  Future<void> activate({double volume = 1}) async {
    activated++;
  }

  @override
  Future<void> playback(bool play) async {}
  @override
  Future<void> seek(Duration value) async {}
  @override
  Future<void> rate(double value) async {}
  @override
  Future<void> subtitle(Uri? location, String? label) async {}
  @override
  Future<void> release() async {
    progress?.cancel();
    released = true;
    super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<_Muted> engines;
  late List<bool> priority;
  late _Provider one, two;
  setUp(() {
    engines = [];
    priority = [];
    one = _Provider('one');
    two = _Provider('two');
  });
  SourceSpeedProbe build([
    List<ProbeTarget>? targets,
    int parallelism = 3,
    Future<void> Function(ProbeTarget, Future<void>)? homepage,
  ]) {
    final p = SourceSpeedProbe(
      targets ??
          [ProbeTarget(one, website: false), ProbeTarget(two, website: false)],
      network: (_) => 'wifi',
      onBusy: priority.add,
      parallelism: parallelism,
      homepage: homepage,
      createSession: (request) {
        expect(request.probe, true);
        expect(request.automaticLines, false);
        expect(request.onProgress, isNull);
        expect(request.onAttempt, isNull);
        expect(engines.where((e) => !e.released).length, lessThan(parallelism));
        return PlaybackSession(
          request,
          factory: () {
            final b = _Muted();
            engines.add(b);
            return b;
          },
        );
      },
    );
    addTearDown(p.dispose);
    return p;
  }

  List<ProbeTarget> scopedTargets() {
    final registry = SourceRegistry(providers: [one, two]);
    addTearDown(registry.dispose);
    final corpus = [
      UiVideo(sourceId: one.manifest.id, videoId: 'selected', title: '样片'),
      UiVideo(sourceId: one.manifest.id, videoId: 'same', title: '样片'),
      UiVideo(
        sourceId: two.manifest.id,
        videoId: 'other-season',
        title: '样片第二季',
      ),
      UiVideo(sourceId: two.manifest.id, videoId: 'other', title: '样 片'),
      const UiVideo(
        sourceId: 'org.example.disabled',
        videoId: 'off',
        title: '样片',
      ),
    ];
    return resultProbeTargets(corpus, registry, {});
  }

  group('management benchmark', () {
    test('homepage rejects unsafe sites and pre-cancelled requests', () async {
      final target = ProbeTarget(one, website: false);
      final cancelled = Completer<void>();
      one.baseUrl = Uri.parse('http://api.example.org/');
      await expectLater(
        measureHomepage(target, cancelled.future),
        throwsA(
          isA<SourceException>().having((e) => e.code, 'code', 'POLICY_DENIED'),
        ),
      );
      one.baseUrl = Uri.parse('https://api.example.org/');
      cancelled.complete();
      await expectLater(
        measureHomepage(target, cancelled.future),
        throwsA(
          isA<SourceException>().having((e) => e.code, 'code', 'CANCELLED'),
        ),
      );
    });

    test(
      'prefers an exact title or samples the first result and default episode',
      () async {
        two.pending = Future.value(
          const SearchPage(
            items: [
              VideoSummary(id: 'other', title: '另一部'),
              VideoSummary(id: 'later', title: '另一部第二季'),
            ],
          ),
        );
        two.detailTitle = '另一部（高清）';
        final p = build(null, 2, (target, _) async {
          (target.provider as _Provider).calls.add('home');
        });
        await p.run('样 片', 1);
        expect(one.calls, ['home', 'search', 'detail:first', 'play:film:1']);
        expect(two.calls, ['home', 'search', 'detail:other', 'play:film:1']);
        expect(p.rows.map((r) => r.sampleTitle), ['样片', '另一部（高清）']);
        expect(p.rows.map((r) => r.exactMatches), [1, 0]);
        expect(p.rows.every((r) => r.success && r.scoreMs != null), isTrue);
        expect(engines, hasLength(2));
        expect(engines.every((e) => e.released && e.activated == 0), isTrue);
      },
    );

    test(
      'failed homepage still allows playback but cannot outrank a complete row',
      () async {
        final p = build(null, 2, (target, _) async {
          if (target.provider == one) throw TimeoutException('home');
        });
        await p.run('样片', 1);
        final partial = p.rows.first;
        expect(partial.homeProblem, '请求超时');
        expect(partial.homeMs, isNull);
        expect(partial.frameMs, isNotNull);
        expect(partial.scoreMs, isNull);
        expect(p.displayRows, [p.rows.last, partial]);
        expect(p.slowSources, [partial]);
        expect(p.fastest, same(p.rows.last));
        one.pending = Future.value(const SearchPage(items: []));
        two.error = 'VERIFICATION_REQUIRED';
        await p.run('牧神记', 1);
        expect(p.rows.map((r) => r.errorCode), [
          'NOT_FOUND',
          'VERIFICATION_REQUIRED',
        ]);
        expect(p.rows.every((r) => r.scoreMs == null), isTrue);
        expect(p.fastest, isNull);
        expect(p.slowSources, p.rows);
      },
    );

    test(
      'uses unrounded 1:3:2:4 scores and stable, completed-only ranking',
      () {
        final p = build(
          [
            for (final name in ['a', 'b', 'c', 'd', 'e'])
              ProbeTarget(_Provider(name), website: false),
          ],
          2,
          (_, _) async {},
        );
        for (final row in p.rows) {
          row
            ..stage = ProbeStage.done
            ..homeMs = 15000
            ..searchMs = 15000
            ..detailMs = 15000
            ..resolveMs = 1234
            ..frameMs = 15000;
        }
        final [missing, slow, tied, failed, fastest] = p.rows;
        missing.homeMs = null;
        slow.homeMs = 15001;
        failed
          ..stage = ProbeStage.failed
          ..frameMs = 30000;
        fastest
          ..homeMs = 1000
          ..searchMs = 2000
          ..detailMs = 3000
          ..frameMs = 16000;
        expect(fastest.scoreMs, 7700);
        expect(fastest.slowSource, isFalse);
        expect(tied.scoreMs, 15000);
        expect(tied.slowSource, isFalse);
        expect(slow.scoreMs, 15000.1);
        expect(slow.slowSource, isTrue);
        expect(failed.scoreMs, isNull);
        expect(missing.scoreMs, isNull);
        expect(p.slowSources, isEmpty);
        p.hasRun = p.running = true;
        expect(p.slowSources, isEmpty);
        expect(p.displayRows, p.rows);
        p.running = false;
        expect(p.displayRows, [fastest, tied, slow, missing, failed]);
        expect(p.slowSources, [slow, missing, failed]);
        failed.errorCode = 'CANCELLED';
        expect(p.slowSources, [slow, missing]);
        expect(p.fastest, same(fastest));
        slow.homeMs = 15000;
        expect(p.displayRows, [fastest, slow, tied, missing, failed]);
        slow.homeMs = 15001;
        var notifications = 0;
        p.addListener(() => notifications++);
        p.invalidateNetwork();
        p.invalidateNetwork();
        expect(notifications, 1);
        expect(p.interrupted, isTrue);
        expect(p.displayRows, p.rows);
        expect(p.slowSources, isEmpty);
      },
    );

    test(
      'network change cancels active homepages without starting queued work',
      () async {
        final gate = Completer<void>();
        final cancelled = <String>[];
        final p = build(null, 1, (target, token) async {
          if (gate.isCompleted) return;
          unawaited(
            token.then((_) => cancelled.add(target.provider.manifest.id)),
          );
          await gate.future;
        });
        final task = p.run('牧神记', 1);
        expect(p.rows.first.stage, ProbeStage.home);
        expect(p.rows.last.stage, ProbeStage.waiting);
        p.invalidateNetwork();
        await task.timeout(const Duration(seconds: 1));
        expect(cancelled, [one.manifest.id]);
        expect(p.interrupted, isTrue);
        expect(p.rows.every((r) => r.stage == ProbeStage.cancelled), isTrue);
        expect(one.calls, isEmpty);
        expect(two.calls, isEmpty);
        gate.complete();
        await p.run('样片', 1);
        expect(p.interrupted, isFalse);
        expect(p.rows.every((r) => r.scoreMs != null), isTrue);
        expect(priority, [true, false, true, false]);
      },
    );
  });

  test('compare uses the original video IDs directly, once per plugin, without searching', () async {
    final probe = build(scopedTargets());
    await probe.run('样片', 2);
    expect(probe.rows, hasLength(2));
    expect(one.calls, ['detail:selected', 'play:main:22']);
    expect(two.calls, ['detail:other', 'play:main:22']);
    expect(probe.rows.first.exactMatches, 2);
    expect(probe.rows.last.exactMatches, 1);
    expect(probe.rows.every((r) => r.searchMs == null && r.success), true);
    expect(probe.fastest?.resolved?.choice.episode.id, '22');
    expect(probe.fastest?.resolved?.detail.id, probe.fastest?.selectedVideoId);
    expect(engines.every((b) => b.released && b.activated == 0), isTrue);
  });
  test(
    'wrong season or missing episode cannot get a frame or hijack a result',
    () async {
      final probe = build(scopedTargets());
      one.detailTitle = '样片 第三季';
      await probe.run('样片', 1);
      expect(one.calls, ['detail:selected']);
      expect(two.calls, ['detail:other']);
      expect(probe.rows.map((r) => r.errorCode), ['NO_MATCH', 'NO_EPISODE']);
      expect(probe.fastest, isNull);
      expect(engines, isEmpty);
    },
  );
  test(
    'a failed first same-name version never falls through to a duplicate',
    () async {
      final probe = build(scopedTargets());
      one.error = 'NOT_FOUND';
      await probe.run('样片', 2);
      expect(one.calls, ['detail:selected', 'play:main:22']);
      expect(probe.fastest?.selectedVideoId, 'other');
      expect(probe.displayRows.first.stage, ProbeStage.failed);
      expect(probe.rows.first.frameMs, isNull);
    },
  );
  test(
    'stopping a result comparison cancels all concurrently pending details',
    () async {
      final probe = build(scopedTargets());
      final gate = Completer<void>();
      one.waitDetail = two.waitDetail = gate.future;
      final task = probe.run('样片', 2);
      await Future<void>.delayed(Duration.zero);
      probe.stop();
      await task.timeout(const Duration(seconds: 2));
      gate.complete();
      expect(probe.interrupted, true);
      expect(one.calls, ['detail:selected']);
      expect(two.calls, ['detail:other']);
      expect(probe.peakActive, 2);
      expect(probe.activeCount, 0);
      expect(engines, isEmpty);
      expect(probe.fastest, isNull);
      expect(priority, [true, false]);
    },
  );
  test(
    'first exact match in plugin order wins when several titles are identical',
    () async {
      final p = build();
      one.pending = Future.value(
        const SearchPage(
          items: [
            VideoSummary(id: 'related', title: '样片第二季'),
            VideoSummary(id: 'chosen', title: '样 片'),
            VideoSummary(id: 'later', title: '样片'),
          ],
        ),
      );
      await p.run('样片', 2);
      expect(one.calls, ['search', 'detail:chosen', 'play:main:22']);
      expect(p.rows.first.exactMatches, 2);
      expect(p.rows.first.selectedVideoId, 'chosen');
      expect(p.rows.first.success, true);
    },
  );
  test('direct line test uses the selected episode index, isolates failures and supports individual retest', () async {
    final d = await one.detail('selected');
    one.calls.clear();
    final changes = <String>[];
    final p = SourceSpeedProbe(
      [
        for (final l in d.lines.skip(1))
          ProbeTarget(
            one,
            website: false,
            selection: (
              detail: d,
              choice: (line: l, episode: l.episodes.first),
            ),
          ),
      ],
      network: (_) => 'wifi',
      onBusy: priority.add,
      onMeasured: (row) => changes.add(row.target.selection!.choice.line.id),
      createSession: (r) => PlaybackSession(
        r,
        factory: () {
          expect(engines.where((e) => !e.released).length, lessThan(2));
          final engine = _Muted();
          engines.add(engine);
          return engine;
        },
      ),
    );
    addTearDown(p.dispose);
    await p.runLines();
    expect(one.calls, ['play:main:22', 'play:backup:1']);
    expect(p.peakSessions, 2);
    expect(p.previews, isEmpty);
    expect(p.successful, 2);
    final first = p.rows.first;
    one.error = 'NO_MEDIA';
    await p.runLines(single: 'backup');
    expect(p.rows.first, same(first));
    expect(p.rows.last.success, false);
    expect(p.rows.last.frameMs, isNull);
    expect(changes.take(2), unorderedEquals(['main', 'backup']));
    expect(changes.last, 'backup');
    expect(p.peakActive, 1);
    expect(one.calls, ['play:main:22', 'play:backup:1', 'play:backup:1']);
    expect(engines.every((e) => e.activated == 0 && e.released), true);
    expect(priority, [true, false, true, false]);
  });
  test('missing playback page on first duplicate is reported without selecting a different work', () async {
    final p = build();
    one.pending = Future.value(
      const SearchPage(
        items: [
          VideoSummary(id: 'original', title: '样片'),
          VideoSummary(id: 'another', title: '样片'),
        ],
      ),
    );
    one.error = 'NOT_FOUND';
    await p.run('样片', 2);
    expect(p.rows.first.selectedVideoId, 'original');
    expect(p.rows.first.exactMatches, 2);
    expect(p.rows.first.problem, '播放资源不存在');
    expect(one.calls, ['search', 'detail:original', 'play:main:22']);
    expect(p.rows.last.success, true);
  });

  test('only an exact title and a unique episode qualify, no fallback on probe failure', () async {
    final p = build();
    one.error = 'NO_MEDIA';
    await p.run('样片', 2);
    for (final source in [one, two]) {
      expect(source.calls, ['search', 'detail:first', 'play:main:22']);
    }
    expect(p.completed, 2);
    expect(p.successful, 1);
    expect(p.rows.first.problem, '未取得可播放视频');
    expect(p.rows.last.line, 2);
    expect(p.rows.last.frameMs, isNotNull);
    expect(p.rows.last.searchMs, isNotNull);
    expect(p.rows.last.detailMs, isNotNull);
    expect(p.rows.last.resolveMs, isNotNull);
    expect(engines.single.activated, 0);
    expect(engines.single.released, true);
    expect(priority, [true, false]);
    expect(p.previews, isEmpty);
  });
  test(
    'different seasons and specials are excluded even if IDs are reused',
    () async {
      final p = build();
      await p.run('样', 2);
      expect(p.rows.every((r) => r.problem == '未找到同名作品'), true);
      expect(two.calls, ['search']);
      await p.run('样片', 1);
      expect(p.rows.every((r) => r.problem == '无匹配集数'), true);
      expect(one.calls, ['search', 'search', 'detail:first']);
      expect(engines, isEmpty);
    },
  );
  test(
    'stop cancels every pending search, restart gets fresh results',
    () async {
      final p = build();
      final delayed = Completer<SearchPage>();
      one.pending = two.pending = delayed.future;
      final previous = p.run('样片', 2);
      await Future<void>.delayed(Duration.zero);
      p.stop();
      await previous.timeout(const Duration(seconds: 2));
      expect(p.rows.every((r) => r.stage == ProbeStage.cancelled), true);
      expect(two.calls, ['search']);
      one.pending = two.pending = null;
      delayed.complete(const SearchPage(items: []));
      await p.run('样片', 2);
      expect(p.successful, 2);
      expect(engines.length, 2);
      expect(priority, [true, false, true, false]);
    },
  );
  test(
    'stopping during picture verification releases the silent backend',
    () async {
      final p = build();
      p.addListener(() {
        if (p.running && p.rows.first.stage == ProbeStage.verify) p.stop();
      });
      await p.run('样片', 2);
      expect(engines, isNotEmpty);
      expect(engines.every((b) => b.activated == 0 && b.released), true);
      expect(two.calls, contains('play:main:22'));
      expect(p.previews, isEmpty);
      expect(p.activeCount, 0);
      expect(p.running, false);
      expect(p.successful, 0);
      expect(priority, [true, false]);
    },
  );
  test(
    'slow source never stalls other rows, queued work refills only a free slot',
    () async {
      final third = _Provider('three'), fourth = _Provider('four');
      final firstGate = Completer<void>(), secondGate = Completer<void>();
      one.waitDetail = firstGate.future;
      two.waitDetail = secondGate.future;
      final p = build([
        for (final provider in [one, two, third, fourth])
          ProbeTarget(provider, website: false, hit: (videoId: 'v', count: 1)),
      ], 2);
      final laterDone = Completer<void>();
      p.addListener(() {
        if (p.successful == 3 && !laterDone.isCompleted) laterDone.complete();
      });
      final work = p.run('样片', 2);
      await Future<void>.delayed(Duration.zero);
      expect(one.calls, ['detail:v']);
      expect(two.calls, ['detail:v']);
      expect(third.calls, isEmpty);
      expect(fourth.calls, isEmpty);
      expect(p.activeCount, 2);
      secondGate.complete();
      await laterDone.future.timeout(const Duration(seconds: 3));
      expect(p.running, true);
      expect(p.rows.first.stage, ProbeStage.detail);
      expect(p.rows.skip(1).every((r) => r.success), true);
      expect(p.fastest, isNull);
      expect(p.peakActive, 2);
      firstGate.complete();
      await work;
      expect(p.fastest, isNotNull);
      expect(p.successful, 4);
      expect(p.activeCount, 0);
      expect(priority, [true, false]);
      expect(engines.every((b) => b.released && b.activated == 0), isTrue);
    },
  );

  test('cancel and immediately replay discard stale details and keep the new sessions alive', () async {
    final oldGate = Completer<void>();
    one.waitDetail = two.waitDetail = oldGate.future;
    final p = build(scopedTargets());
    final old = p.run('样片', 2);
    await Future<void>.delayed(Duration.zero);
    p.stop();
    final oldRows = p.rows.toList();
    one.waitDetail = two.waitDetail = null;
    final next = p.run('样片', 2);
    oldGate.complete();
    await Future.wait([old, next]).timeout(const Duration(seconds: 3));
    expect(oldRows.every((r) => r.stage == ProbeStage.cancelled), isTrue);
    expect(p.peakSessions, 2);
    expect(p.successful, 2);
    expect(engines, hasLength(2));
    expect(engines.every((e) => e.released), isTrue);
    expect(priority, [true, false, true, false]);
  });

  test('parallel line playback is isolated and site rate limits stop pending lines', () async {
    final detail = await one.detail('works');
    one.calls.clear();
    final lines = [detail.lines[1], detail.lines[2], detail.lines[0]];
    final p = build([
      for (final l in lines)
        ProbeTarget(
          one,
          website: false,
          selection: (
            detail: detail,
            choice: (line: l, episode: l.episodes.first),
          ),
        ),
    ], 2);
    final first = one.lineGates['main'] = Completer<void>();
    final second = one.lineGates['backup'] = Completer<void>();
    final task = p.runLines();
    await Future<void>.delayed(Duration.zero);
    expect(one.calls, ['play:main:22', 'play:backup:1']);
    expect(p.previews, hasLength(2));
    expect(p.peakActive, 2);
    one.error = 'RATE_LIMITED';
    second.complete();
    await task.timeout(const Duration(seconds: 2));
    first.complete();
    expect(p.interrupted, true);
    expect(p.rows[1].errorCode, 'RATE_LIMITED');
    expect(p.rows.first.stage, ProbeStage.cancelled);
    expect(p.rows.last.stage, ProbeStage.cancelled);
    expect(p.activeCount, 0);
    expect(one.calls, hasLength(2));
    expect(priority, [true, false]);
  });

  test('a site challenge does not cancel a different plugin', () async {
    one.error = 'VERIFICATION_REQUIRED';
    final p = build(scopedTargets());
    await p.run('样片', 2);
    expect(p.interrupted, isFalse);
    expect(p.rows.first.errorCode, 'VERIFICATION_REQUIRED');
    expect(p.rows.last.success, isTrue);
    expect(p.peakActive, 2);
  });

  test('successful results sort by frame time only after completion', () {
    final p = build();
    p.rows.first
      ..stage = ProbeStage.done
      ..frameMs = 16000;
    p.rows.last
      ..stage = ProbeStage.done
      ..frameMs = 1050;
    p.hasRun = true;
    expect(p.rows.first.manifest.id, one.manifest.id);
    expect(p.displayRows.first.manifest.id, two.manifest.id);
    p.interrupted = true;
    expect(p.displayRows.first.manifest.id, one.manifest.id);
  });
  test('slow results apply to first frame only, strict boundary', () {
    final result = ProbeResult(ProbeTarget(one, website: false))
      ..stage = ProbeStage.done
      ..frameMs = 15000;
    expect(result.slow, isFalse);
    result.frameMs = 15001;
    expect(result.slow, isTrue);
  });
  for (final size in [const Size(320, 568), const Size(640, 320)]) {
    testWidgets(
      'four simultaneous preview surfaces stay mounted until cancellation at $size',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final detail = VideoDetail(
          id: 'd',
          title: '四线路测试',
          lines: [
            for (final id in ['a', 'b', 'c', 'd', 'waiting'])
              PlayLine(
                id: id,
                name: id,
                episodes: const [Episode(id: '2', title: '第2集', number: 2)],
              ),
          ],
        );
        for (final l in detail.lines) {
          one.lineGates[l.id] = Completer<void>();
        }
        final p = build([
          for (final l in detail.lines)
            ProbeTarget(
              one,
              website: false,
              selection: (
                detail: detail,
                choice: (line: l, episode: l.episodes.single),
              ),
            ),
        ], 4);
        await t.pumpWidget(
          MaterialApp(
            theme: cineIsleTheme(),
            home: Scaffold(
              body: LineTestDialog(
                probe: p,
                detail: detail,
                selected: p.targets.first.selection!.choice,
                timings: () => const {},
                fullscreen: size.width > size.height,
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('line-test-all')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 160));
        expect(p.activeCount, 4);
        expect(p.peakSessions, 4);
        expect(one.calls, hasLength(4));
        expect(p.rows.last.stage, ProbeStage.waiting);
        if (size.height > 500) expect(find.text('排队中'), findsOneWidget);
        for (final item in p.previews) {
          expect(find.byKey(ObjectKey(item.session)), findsOneWidget);
        }
        expect(t.takeException(), isNull);
        await t.tap(find.byKey(const Key('line-test-stop')));
        await t.pumpAndSettle();
        for (final g in one.lineGates.values) {
          g.complete();
        }
        await t.pumpAndSettle();
        expect(p.activeCount, 0);
        expect(p.previews, isEmpty);
        expect(one.calls, hasLength(4));
        expect(p.interrupted, isTrue);
        expect(engines, isEmpty);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final size in [
    const Size(320, 568),
    const Size(568, 320),
    const Size(800, 360),
    const Size(1280, 720),
  ]) {
    testWidgets('per-line results and actions stay visible at $size', (
      t,
    ) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final d = await one.detail('selected');
      final selected = (line: d.lines[1], episode: d.lines[1].episodes.single);
      final probe = SourceSpeedProbe(
        [
          for (final l in d.lines.skip(1))
            ProbeTarget(
              one,
              website: false,
              selection: (
                detail: d,
                choice: (line: l, episode: l.episodes.first),
              ),
            ),
        ],
        network: (_) => 'wifi',
        onBusy: priority.add,
      );
      addTearDown(probe.dispose);
      await t.pumpWidget(
        MaterialApp(
          theme: cineIsleTheme(),
          home: Scaffold(
            body: LineTestDialog(
              probe: probe,
              detail: d,
              selected: selected,
              timings: () => const {
                'main': LineTiming(15001),
                'backup': LineTiming(3001),
              },
              inPlayer: true,
              fullscreen: size.width > size.height,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      for (final name in [
        'line-test-main',
        'line-test-backup',
        'line-use-best',
        'line-test-all',
      ]) {
        expect(find.byKey(Key(name)), findsOneWidget);
      }
      expect(find.text('未匹配同集'), findsOneWidget);
      expect(find.text('首帧 15.001 秒 · 缓慢'), findsOneWidget);
      expect(find.text('切到线路 3'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
  for (final size in [
    const Size(320, 568),
    const Size(640, 440),
    const Size(1280, 720),
  ]) {
    testWidgets('speed dialog validates input, runs and cancels at $size', (
      t,
    ) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final p = build(scopedTargets());
      final hold = Completer<void>();
      one.waitDetail = hold.future;
      await t.pumpWidget(
        MaterialApp(
          theme: cineIsleTheme(),
          home: Scaffold(
            body: SpeedTestDialog(
              probe: p,
              title: '样片',
              captionInset: size.width >= 600 ? 48 : 0,
            ),
          ),
        ),
      );
      await t.pump();
      Future<void> press(String id) async {
        final target = find.byKey(Key(id));
        await t.ensureVisible(target);
        await t.pump();
        await t.tap(target);
        await t.pump();
      }

      expect(find.text('样片'), findsOneWidget);
      expect(p.testedEpisode, 1);
      expect(one.calls, ['detail:selected']);
      expect(p.running, true);
      expect(find.text('停止测速'), findsOneWidget);
      await press('probe-stop');
      hold.complete();
      await t.pumpAndSettle();
      expect(p.running, false);
      expect(find.text('重新测速'), findsOneWidget);
      await t.enterText(find.byKey(const Key('probe-episode')), '0');
      await press('probe-run');
      expect(find.textContaining('请输入大于'), findsOneWidget);
      expect(one.calls, ['detail:selected']);
      expect(find.byKey(const Key('play-fastest-source')), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
}
