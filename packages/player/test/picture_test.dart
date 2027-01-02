import 'package:cineisle_core/cineisle_core.dart'
    show MediaTarget, SubtitleTrack;
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/picture.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

class _Output implements PictureOutput {
  final changes = <bool>[];
  VoidCallback? fail;

  @override
  void enable(bool value, VoidCallback onFailure) {
    changes.add(value);
    fail = onFailure;
  }

  @override
  Widget wrap(Widget video) => video;

  @override
  Future<void> close() async => fail = null;
}

class _Backend extends TestBackend {
  @override
  final _Output picture = _Output();
}

void main() {
  PlayerRequest request({
    bool probe = false,
    bool enabled = false,
    FakeSource? source,
    ValueChanged<PlaybackPreferences>? save,
  }) => PlayerRequest(
    source: source ?? FakeSource(),
    detail: sample,
    onDownload: (_, _) {},
    lineId: fixedLine,
    episodeId: episodes.first.id,
    preferences: PlaybackPreferences(enhancePicture: enabled),
    onPreferences: save,
    probe: probe,
  );

  test('enhancement defaults off for old and malformed preferences', () {
    for (final value in [null, 1, 'true', false]) {
      expect(
        PlaybackPreferences.fromJson({'enhancePicture': value}).enhancePicture,
        isFalse,
      );
    }
    final saved = const PlaybackPreferences(enhancePicture: true)
        .copyWith(rate: 1.25)
        .withVolume(.4)
        .toJson();
    expect(PlaybackPreferences.fromJson(saved).enhancePicture, isTrue);
  });

  test('MPV enlarges within the actual picture bounds and never beyond 2x', () {
    const source = Size(640, 360);
    expect(pictureSize(source, const Size(340, 200)), source);
    expect(pictureSize(source, const Size(1000, 450)), const Size(800, 450));
    expect(pictureSize(source, const Size(3840, 2160)), const Size(1280, 720));
    expect(
      pictureSize(const Size(720, 1280), const Size(2160, 3840)),
      const Size(1080, 1920),
    );
    expect(pictureSize(source, Size.zero), source);
  });

  test(
    'source switch invalidates the size cache for an unchanged target',
    () async {
      const viewport = Size(1280, 720);
      const before = Size(640, 360), after = Size(960, 540);
      final sizes = <(int?, int?)>[];
      Future<void> resize({int? width, int? height}) async =>
          sizes.add((width, height));
      await resizePicture(null, before, pictureSize(before, viewport), resize);
      await resizePicture(before, after, pictureSize(after, viewport), resize);
      expect(sizes, [(1280, 720), (null, null), (1280, 720)]);
    },
  );

  testWidgets('narrow player retains the toggle alongside all header actions', (
    t,
  ) async {
    t.view.physicalSize = const Size(320, 630);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final source = FakeSource()
      ..handler = (_) async => MediaTarget(
        type: good.type,
        url: good.url,
        subtitles: [
          SubtitleTrack(
            language: 'en',
            name: 'English',
            url: Uri.parse('https://media.example.org/test.vtt'),
          ),
        ],
      );
    final req = request(source: source, enabled: true);
    final backend = _Backend();
    final window = CinePlayerWindow(
      req,
      onClose: () {},
      factory: () => backend,
    );
    addTearDown(window.close);
    await t.pumpWidget(
      MaterialApp(
        home: CinePlayerPage(request: req, window: window, mobile: true),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byTooltip('字幕'), findsOneWidget);
    expect(find.byTooltip('悬浮播放'), findsOneWidget);
    expect(find.byTooltip('下载'), findsOneWidget);
    await t.tap(find.byTooltip('画质增强'));
    await t.pumpAndSettle();
    expect(backend.picture.changes, [true, false]);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox.shrink());
  });

  test(
    'toggle preserves playback, follows promotion and ignores retired errors',
    () async {
      final backends = <_Backend>[];
      final saved = <PlaybackPreferences>[];
      final s = PlaybackSession(
        request(save: saved.add),
        factory: () {
          final backend = _Backend();
          backends.add(backend);
          return backend;
        },
      );
      addTearDown(s.dispose);
      await s.start();
      final first = backends.single;
      expect(first.picture.changes, isEmpty);
      s.setEnhanced(true);
      expect(saved.single.enhancePicture, isTrue);
      expect(first.activations, 1);
      expect(first.picture.changes, [true]);
      expect(s.visible, same(first));
      final stale = first.picture.fail!;
      await s.next();
      expect(backends, hasLength(2));
      final second = backends.last;
      expect(second.picture.changes, [true]);
      stale();
      expect(s.enhanced, isTrue);
      second.picture.fail!();
      expect(s.enhanced, isFalse);
      expect(s.visible, same(second));
      expect(s.playing, isTrue);
      expect(s.error, isNull);
      expect(saved.last.enhancePicture, isFalse);
    },
  );

  test('speed tests never enable or persist filters', () async {
    final b = _Backend();
    final s = PlaybackSession(
      request(
        probe: true,
        enabled: true,
        save: (_) => fail('probe changed preferences'),
      ),
      factory: () => b,
    );
    addTearDown(s.dispose);
    await s.start();
    s.setEnhanced(true);
    expect(b.picture.changes, isEmpty);
    expect(s.canEnhance, isFalse);
  });

  test(
    'saved setting is applied only after genuine first-frame confirmation',
    () async {
      final b = _Backend();
      final s = PlaybackSession(request(enabled: true), factory: () => b);
      addTearDown(s.dispose);
      expect(s.canEnhance, isFalse);
      expect(b.picture.changes, isEmpty);
      await s.start();
      expect(s.enhanced, isTrue);
      expect(b.picture.changes, [true]);
      await s.toggle();
      s.setEnhanced(false);
      expect(b.playing, isFalse);
      expect(b.picture.changes, [true, false]);
    },
  );

  for (final size in [
    const Size(390, 844),
    const Size(1280, 720),
    const Size(320, 630),
  ]) {
    testWidgets('single picture switch at $size without restarting', (
      tester,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final b = _Backend();
      await tester.pumpWidget(
        MaterialApp(
          home: CinePlayerPage(
            request: request(),
            backendFactory: () => b,
            mobile: size.width < 500,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('picture-enhancement'));
      expect(toggle, findsOneWidget);
      if (size.width < 500) {
        expect(find.byTooltip('画质增强'), findsOneWidget);
        expect(find.byIcon(Icons.hd_outlined), findsOneWidget);
      } else {
        expect(find.text('画质增强'), findsOneWidget);
        expect(tester.widget<Switch>(toggle).value, isFalse);
      }
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      if (size.width < 500) {
        expect(find.byIcon(Icons.hd_rounded), findsOneWidget);
      } else {
        expect(tester.widget<Switch>(toggle).value, isTrue);
      }
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(b.picture.changes, [true, false]);
      expect(b.activations, 1);
      expect(b.releases, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
