import 'dart:async';
import 'dart:io';

import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

import 'package:cineisle/src/source_speed_dialog.dart';
import 'package:cineisle/src/speed_probe.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Source implements SourceProvider {
  _Source(String id, {this.page})
    : manifest = SourceManifest(
        id: 'org.example.$id',
        name: '片源 $id',
        version: '1.0.0',
        type: page == null ? 'http' : 'web',
        play: const {'prefix': '/watch/', 'kind': 'media'},
        baseUrl: Uri.parse('https://api.example.org/'),
      );
  final Uri? page;
  @override
  final SourceManifest manifest;
  final searches = <String>[];
  final playing = Completer<void>();

  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async {
    searches.add(keyword);
    return const SearchPage(
      items: [VideoSummary(id: 'a', title: '实际样本')],
    );
  }

  @override
  Future<VideoDetail> detail(String videoId) async => VideoDetail(
    id: videoId,
    title: '实际样本',
    lines: [
      PlayLine(
        id: 'main',
        name: '默认',
        episodes: [Episode(id: '1', title: '第一集', number: 1, pageUrl: page)],
      ),
    ],
  );

  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    await playing.future;
    throw const SourceException('NO_MEDIA');
  }
}

SourceSpeedProbe _probe(List<_Source> sources) {
  final probe = SourceSpeedProbe(
    [for (final source in sources) ProbeTarget(source, website: false)],
    network: (_) => 'wifi',
    onBusy: (_) {},
    homepage: (_, _) async {},
  );
  addTearDown(probe.dispose);
  return probe;
}

final _dialog = find.byKey(const Key('source-speed-dialog'));
final _disable = find.byKey(const Key('disable-slow-sources'));
final _close = find.byKey(const Key('close-source-speed'));

Future<void> _open(
  WidgetTester t,
  SourceSpeedProbe probe, {
  Future<void> Function()? disableSlow,
  Future<void> Function(BuildContext, ProbeResult)? openOriginal,
  Future<bool> Function(BuildContext, ProbeResult)? verifyOriginal,
}) async {
  await t.pumpWidget(
    MaterialApp(
      theme: cineIsleTheme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => SourceSpeedDialog(
                probe: probe,
                disabled: [_Source('off').manifest],
                verifyOriginal:
                    verifyOriginal ??
                    (_, _) async => fail('unexpected verification'),
                openOriginal:
                    openOriginal ?? (_, _) async => fail('unexpected visit'),
                disableSlow:
                    disableSlow ?? () async => fail('unexpected disable'),
                captionInset: MediaQuery.sizeOf(context).width >= 600 ? 48 : 0,
              ),
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('打开'));
  await t.pumpAndSettle();
  expect(_dialog, findsOneWidget);
}

Future<void> _press(WidgetTester t, Finder target) async {
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

void main() {
  for (final size in [
    const Size(320, 568),
    const Size(568, 320),
    const Size(1280, 720),
  ]) {
    testWidgets('auto-start, attached previews, stop and retest at $size', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = size;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final sources = List.generate(8, (i) => _Source('source$i'));
      final probe = _probe(sources);
      await _open(t, probe);
      expect(sources.first.searches, ['斗']);
      expect(find.textContaining('已完成 0 / 8'), findsOneWidget);
      expect(find.text('样本：实际样本'), findsNWidgets(probe.parallelism));
      expect(t.widget<OutlinedButton>(_disable).onPressed, isNull);
      expect(probe.previews, hasLength(probe.parallelism));
      final previews = [
        for (final item in probe.previews)
          t.element(find.byKey(ObjectKey(item.session))),
      ];
      final fixed = [
        _close,
        find.byType(TextField),
        find.text('停止测速'),
        _disable,
      ];
      final before = fixed.map(t.getTopLeft).toList();
      final firstRow = t.getTopLeft(find.text('片源 source0').last);
      await t.ensureVisible(find.text('已停用'));
      await t.pumpAndSettle();
      expect(fixed.map(t.getTopLeft), orderedEquals(before));
      expect(
        t.getTopLeft(find.text('片源 source0').last).dy,
        lessThan(firstRow.dy),
      );
      expect(find.text('片源 off').hitTestable(), findsOneWidget);
      expect(previews.every((e) => e.mounted), isTrue);
      await _press(t, find.text('停止测速'));
      expect(probe.interrupted, isTrue);
      expect(probe.previews, isEmpty);
      expect(t.widget<OutlinedButton>(_disable).onPressed, isNull);
      await t.enterText(find.byType(TextField), '  ');
      await _press(t, find.text('重新测速'));
      expect(find.textContaining('请输入有效'), findsOneWidget);
      expect(probe.running, isFalse);
      await t.enterText(find.byType(TextField), ' 新关键词 ');
      await _press(t, find.text('重新测速'));
      expect(sources.first.searches, ['斗', '新关键词']);
      expect(probe.testedEpisode, 1);
      await _press(t, _close);
      expect(_dialog, findsNothing);
      expect(probe.interrupted, isTrue);
      expect(probe.previews, isEmpty);
      for (final source in sources) {
        source.playing.complete();
      }
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'visit the selected episode after playback fails, never an unrelated URL',
    (t) async {
      final page = Uri.parse(
        'https://api.example.org/watch/42-1-1.html?line=1',
      );
      final sources = [
        _Source('valid', page: page),
        _Source(
          'foreign',
          page: Uri.parse('https://other.example.org/watch/42'),
        ),
        _Source('wrong', page: Uri.parse('https://api.example.org/detail/42')),
        _Source('missing'),
      ];
      for (final source in sources) {
        source.playing.complete();
      }
      final probe = _probe(sources);
      final opened = <Uri?>[];
      await _open(
        t,
        probe,
        openOriginal: (context, row) async {
          opened.add(row.playbackPage);
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => const Scaffold(
                appBar: null,
                body: Center(child: CloseButton()),
              ),
            ),
          );
        },
      );
      expect(probe.rows.first.stage, ProbeStage.failed);
      Finder link(String id) =>
          find.byKey(ValueKey('visit-original-org.example.$id'));
      for (final id in ['foreign', 'wrong', 'missing']) {
        expect(t.widget<TextButton>(link(id)).onPressed, isNull);
      }
      await _press(t, link('valid'));
      expect(opened, [page]);
      await _press(t, find.byType(CloseButton));
      expect(_dialog, findsOneWidget);
      expect(t.widget<TextButton>(link('valid')).onPressed, isNotNull);
      expect(sources.first.searches, ['斗']);
      await _press(t, _close);
    },
  );

  testWidgets(
    'MuteFun verification retries only its original query after confirmation',
    (t) async {
      final plugin = InstalledPlugin.parse(
        File('../../plugins/mutedm/plugin.json').readAsStringSync(),
      );
      final queries = <Uri>[];
      final web = WebSourceProvider(
        manifest: plugin.manifest,
        rules: plugin.rules!,
        readPage: (request) async {
          queries.add(request.url);
          if (queries.length > 1) throw const SourceException('NOT_FOUND');
          throw SourceException('VERIFICATION_REQUIRED', pageUrl: request.url);
        },
      );
      final other = _Source('other')..playing.complete();
      final probe = SourceSpeedProbe(
        [ProbeTarget(web, website: true), ProbeTarget(other, website: false)],
        network: (_) => 'wifi',
        onBusy: (_) {},
        homepage: (_, _) async {},
      );
      addTearDown(probe.dispose);
      var confirm = false;
      final opened = <Uri?>[];
      await _open(
        t,
        probe,
        verifyOriginal: (_, row) async {
          opened.add(row.verificationPage);
          return confirm;
        },
      );
      final original = probe.rows.first;
      final untouched = probe.rows.last;
      final button = find.byKey(const Key('verify-original-com.mutedm.web'));
      expect(queries.single.queryParameters['q'], '斗');
      expect(probe.slowSources, contains(original));
      await _press(t, button);
      expect(opened, [queries.single]);
      expect(probe.rows.first, same(original));
      confirm = true;
      await _press(t, button);
      expect(queries, [queries.first, queries.first]);
      expect(probe.rows.first.errorCode, 'NOT_FOUND');
      expect(probe.rows.last, same(untouched));
      expect(other.searches, ['斗']);
      expect(original.verificationPage, isNull);
      expect(button, findsNothing);
      await probe.retryVerified(original);
      expect(queries, hasLength(2));
      await _press(t, _close);
    },
  );

  testWidgets('backgrounding the app stops active sessions', (t) async {
    final source = _Source('one');
    final probe = _probe([source]);
    await _open(t, probe);
    expect(probe.running, isTrue);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    source.playing.complete();
    await t.pumpAndSettle();
    expect(probe.interrupted, isTrue);
    expect(probe.previews, isEmpty);
    expect(t.widget<OutlinedButton>(_disable).onPressed, isNull);
    await _press(t, _close);
  });

  testWidgets(
    'ranked rows and guarded bulk action with safe failure and retry',
    (t) async {
      final probe = _probe([
        _Source('slow'),
        _Source('fast'),
        _Source('failed'),
      ]);
      probe.hasRun = true;
      for (final row in probe.rows.take(2)) {
        final ms = row == probe.rows.first ? 15000 : 400;
        row
          ..stage = ProbeStage.done
          ..homeMs = ms + 1
          ..searchMs = ms
          ..detailMs = ms
          ..frameMs = ms;
      }
      probe.rows.last
        ..stage = ProbeStage.failed
        ..homeProblem = '请求超时'
        ..problem = '需要验证';
      var calls = 0;
      final gate = Completer<void>();
      await _open(
        t,
        probe,
        disableSlow: () async {
          if (++calls == 1) throw StateError('private details');
          await gate.future;
        },
      );
      expect(find.textContaining('已完成 3 / 3'), findsOneWidget);
      expect(find.textContaining('15000.1 ms'), findsOneWidget);
      expect(find.textContaining('首页：请求超时 · 需要验证'), findsOneWidget);
      final positions = [
        for (final id in ['fast', 'slow', 'failed', 'off'])
          t.getTopLeft(find.text('片源 $id')).dy,
      ];
      expect(positions, orderedEquals([...positions]..sort()));
      expect(find.textContaining('将停用：片源 slow、片源 failed。'), findsOneWidget);
      expect(find.text('停用慢片源（2）'), findsOneWidget);
      await _press(t, _disable);
      expect(find.textContaining('未能停用慢片源'), findsOneWidget);
      expect(find.textContaining('private details'), findsNothing);
      await _press(t, _disable);
      await _press(t, _disable);
      expect(calls, 2);
      expect(t.widget<IconButton>(_close).onPressed, isNull);
      expect(_dialog, findsOneWidget);
      gate.complete();
      await t.pumpAndSettle();
      expect(_dialog, findsNothing);
    },
  );
}
