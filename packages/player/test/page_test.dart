import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;

import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

final full = find.byKey(const Key('fullscreen'));
final panel = find.byKey(const Key('episodes'));
final now = find.byKey(const Key('playing-episode'));
final next = find.byKey(const Key('next'));
final rotate = find.byKey(const Key('orientation'));
Finder episode(String id) => find.byKey(ValueKey('episode-$id'));

Future<void> press(WidgetTester t, Finder f) async {
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> boot(
  WidgetTester t, {
  ScreenModeCallback? mode,
  GlobalKey? capture,
  Size size = const Size(390, 844),
  bool mobile = true,
  Widget? child,
  String initialId = '367',
  VideoDetail? detail,
  TestBackend Function()? make,
  List<String>? selection,
  bool previewSource = true,
  void Function(BuildContext context)? onDownload,
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.pumpWidget(
    MaterialApp(
      builder: capture == null
          ? null
          : (_, child) => RepaintBoundary(key: capture, child: child),
      home: CinePlayerPage(
        mobile: mobile,
        request: PlayerRequest(
          detail: detail ?? sample,
          lineId: fixedLine,
          episodeId: initialId,
          preview: previewSource,
          source: FakeSource(),
          onEpisodeChanged: (ep) => selection?.add(ep.id),
          onScreenMode: mode ?? (flag) async {},
          onDownload: onDownload == null
              ? null
              : (context, e) => onDownload(context),
        ),
        backendFactory: make ?? () => TestBackend(surface: child),
      ),
    ),
  );
  await t.pumpAndSettle();
}

class _BufferedBackend extends TestBackend {
  @override
  Future<void> open(Uri location, Duration resume, double rate) async {
    await super.open(location, resume, rate);
    position = const Duration(seconds: 45);
    buffered = const Duration(seconds: 72);
  }
}

void main() {
  final bar = find.byKey(const Key('timeline'));
  final strip = find.byKey(const Key('edge-progress'));
  final play = find.byKey(const Key('play'));

  testWidgets(
    'fullscreen paints exactly half of the track and thumb at the last pixel',
    (t) async {
      final key = GlobalKey();
      final engine = _BufferedBackend();
      await boot(
        t,
        mobile: false,
        size: const Size(1000, 480),
        previewSource: false,
        make: () => engine,
        capture: key,
      );
      expect(t.getCenter(bar).dy, lessThan(t.getCenter(play).dy));
      expect(strip, findsNothing);
      await press(t, full);
      expect(t.getRect(bar).bottom, lessThanOrEqualTo(t.getRect(play).top));
      expect(strip, findsNothing);
      expect(find.text('00:45'), findsOneWidget);
      expect(find.text('01:30'), findsOneWidget);
      expect(find.text('缓冲 27s'), findsOneWidget);
      expect(t.widget<Slider>(bar).secondaryTrackValue, 72000);
      await t.pump(const Duration(seconds: 5));
      expect(t.getRect(strip), const Rect.fromLTWH(0, 474, 1000, 6));
      expect(bar, findsNothing);
      expect(play, findsNothing);
      expect(find.text('00:45'), findsNothing);
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        try {
          final pixels = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          int pixel(int x, int y) =>
              pixels.getUint32((y * image.width + x) * 4);
          const mint = 0x7ae5ceff;
          // A 4 px track exposes its top two pixels and the 12 px thumb its top six.
          for (final x in [0, 250, 492]) {
            expect(pixel(x, 479), mint);
            expect(pixel(x, 478), mint);
            expect(pixel(x, 477), isNot(mint));
          }
          // The circle's uppermost scanline is antialiased.
          expect((pixel(500, 474) >> 16) & 255, greaterThan(180));
          expect(pixel(500, 475), mint);
          expect(pixel(500, 473), isNot(mint));
          expect(pixel(500, 479), mint);
          expect(pixel(650, 479), isNot(mint));
          expect(pixel(650, 479), isNot(pixel(900, 479)));
          for (final shift in [24, 16, 8]) {
            // The background gradient can dither by a single color level.
            expect(
              (pixel(999, 479) >> shift) & 255,
              closeTo((pixel(900, 479) >> shift) & 255, 1),
            );
          }
        } finally {
          image.dispose();
        }
      });
      expect(t.takeException(), isNull);
      await t.tapAt(const Offset(181, 479));
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(engine.position, const Duration(seconds: 45));
      expect(strip, findsNothing);
      expect(t.getRect(bar).bottom, lessThanOrEqualTo(t.getRect(play).top));
      await press(t, full);
      expect(strip, findsNothing);
      expect(t.getCenter(bar).dy, lessThan(t.getCenter(play).dy));
      expect(engine.releases, 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final mobile in [true, false]) {
    testWidgets(
      'only the hidden HUD uses the passive bottom edge, mobile=$mobile',
      (t) async {
        final engine = _BufferedBackend();
        if (mobile) {
          t.view.padding = const FakeViewPadding(
            left: 44,
            right: 20,
            bottom: 21,
          );
          addTearDown(t.view.resetPadding);
        }
        await boot(
          t,
          mobile: mobile,
          size: const Size(900, 400),
          previewSource: false,
          make: () => engine,
        );
        await press(t, full);
        final rect = t.getRect(bar);
        expect(strip, findsNothing);
        expect(rect.top, greaterThan(260));
        expect(rect.bottom, lessThanOrEqualTo(t.getRect(play).top));
        expect(t.getRect(play).bottom, lessThanOrEqualTo(mobile ? 379 : 400));
        final drag = await t.startGesture(rect.center);
        await drag.moveBy(Offset(rect.width * .1, 0));
        await drag.moveBy(Offset(rect.width * .1, 0));
        await t.pump(const Duration(seconds: 5));
        expect(bar, findsOneWidget);
        expect(strip, findsNothing);
        expect(t.widget<Slider>(bar).value, greaterThan(54000));
        await drag.up();
        await t.pumpAndSettle();
        expect(engine.position.inSeconds, greaterThan(54));
        expect(engine.releases, 0);
        await press(t, panel);
        expect(bar, findsNothing);
        expect(strip, findsNothing);
        await press(t, find.byKey(const Key('close-panel')));
        await press(t, find.byKey(const Key('rate')));
        expect(strip, findsNothing);
        await press(t, find.text('1.5×'));
        await t.pump(const Duration(seconds: 5));
        expect(bar, findsNothing);
        expect(t.getRect(strip), const Rect.fromLTWH(0, 394, 900, 6));
        final before = engine.position;
        await t.tapAt(const Offset(440, 190));
        await t.pump(const Duration(milliseconds: 350));
        await t.pumpAndSettle();
        expect(bar, findsOneWidget);
        expect(t.getRect(bar), rect);
        expect(strip, findsNothing);
        expect(engine.position, before);
        await press(t, play);
        await t.pump(const Duration(seconds: 5));
        expect(bar, findsOneWidget);
        expect(strip, findsNothing);
        await press(t, full);
        expect(strip, findsNothing);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets(
    'rotation fallback and a hardware rotation keep the hidden strip at the screen boundary',
    (t) async {
      t.view.padding = const FakeViewPadding(
        left: 18,
        top: 42,
        right: 8,
        bottom: 24,
      );
      addTearDown(t.view.resetPadding);
      final engine = _BufferedBackend();
      await boot(t, previewSource: false, make: () => engine);
      await press(t, full);
      expect(t.widget<RotatedBox>(rotate).quarterTurns, 1);
      expect(strip, findsNothing);
      await t.pump(const Duration(seconds: 5));
      expect(t.getBottomLeft(strip).dx, 0);
      expect(t.getBottomRight(strip).dy, 844);
      expect(bar, findsNothing);
      t.view.physicalSize = const Size(844, 390);
      await t.pumpAndSettle();
      expect(t.getRect(strip), const Rect.fromLTWH(0, 384, 844, 6));
      await t.tapAt(const Offset(400, 175));
      await t.pump(const Duration(milliseconds: 350));
      await t.pumpAndSettle();
      expect(strip, findsNothing);
      expect(t.getRect(bar).bottom, lessThanOrEqualTo(t.getRect(play).top));
      expect(engine.releases, 0);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final size in [const Size(320, 700), const Size(1280, 720)]) {
    testWidgets('access error leaves a visible retry at $size', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final attempts = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: CinePlayerPage(
            mobile: size.width < 700,
            backendFactory: () => TestBackend(),
            request: PlayerRequest(
              source: FakeSource(),
              detail: sample,
              lineId: fixedLine,
              episodeId: '367',
              resolve: (ep) async {
                attempts.add(ep.id);
                throw const SourceException('ACCESS_DENIED');
              },
              onScreenMode: (_) async {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(attempts, ['367']);
      expect(find.text('播放授权不可用'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      await press(t, find.byKey(const Key('retry')));
      expect(attempts, ['367', '367']);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'range jumps rotate with the panel without switching the stream',
    (t) async {
      final log = <String>[];
      final long = VideoDetail(
        id: 'v42',
        title: '测试',
        lines: [
          PlayLine(
            id: fixedLine,
            name: '原线路',
            episodes: [
              ...episodes,
              for (int i = 29; i <= 171; i++)
                Episode(id: 'x$i', title: '第 $i 集', number: i),
            ],
          ),
        ],
      );
      await boot(t, detail: long, selection: log);
      await press(t, full);
      await press(t, panel);
      final original = [...log];
      await press(t, find.byKey(const Key('jump-to-range')));
      await press(t, find.byKey(const Key('jump-range-2')));
      expect(log, original);
      expect(episode('x61'), findsOneWidget);
      await press(t, episode('x61'));
      expect(log.last, 'x61');
      await press(t, panel);
      await press(t, find.byKey(const Key('order')));
      await press(t, find.byKey(const Key('jump-to-range')));
      await press(t, find.byKey(const Key('jump-range-5')));
      expect(episode('x171'), findsOneWidget);
      await press(t, find.byKey(const Key('locate')));
      expect(episode('x61'), findsOneWidget);
      expect(log.last, 'x61');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'cancelled login never re-resolves or counts as a frame, successful interaction retries the same episode once',
    (t) async {
      final calls = <String>[], events = <Map<String, dynamic>>[];
      var allow = false, visits = 0;
      final challenge = SourceException(
        'LOGIN_REQUIRED',
        pageUrl: Uri.parse('https://api.example.org/user'),
      );
      await t.pumpWidget(
        MaterialApp(
          home: CinePlayerPage(
            mobile: true,
            backendFactory: () => TestBackend(),
            request: PlayerRequest(
              source: FakeSource(),
              detail: sample,
              lineId: fixedLine,
              episodeId: '377',
              resolve: (ep) async {
                calls.add(ep.id);
                if (calls.length == 1) throw challenge;
                throw const SourceException('NO_MEDIA');
              },
              onChallenge: (context, e) async {
                expect(e, same(challenge));
                visits++;
                return allow;
              },
              onAttempt: events.add,
              onScreenMode: (full) async {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('去原站登录'), findsOneWidget);
      expect(visits, 0);
      expect(events, isEmpty);
      await press(t, full);
      await press(t, find.byKey(const Key('retry')));
      expect(visits, 1);
      expect(calls, ['377']);
      expect(events, isEmpty);
      allow = true;
      await press(t, find.byKey(const Key('retry')));
      expect(visits, 2);
      expect(calls, ['377', '377']);
      expect(events.single['outcome'], 'resolve_error');
      expect(events.single['framePresented'], isFalse);
      expect(find.text('去原站登录'), findsNothing);
    },
  );
  testWidgets(
    'portrait fallback rotates only once and exits in the same episode',
    (t) async {
      final log = <String>[], modes = <bool>[];
      await boot(
        t,
        selection: log,
        mode: (f) async {
          modes.add(f);
        },
      );
      expect(t.widget<RotatedBox>(rotate).quarterTurns, 0);
      await press(t, full);
      expect(t.widget<RotatedBox>(rotate).quarterTurns, 1);
      await press(t, panel);
      await press(t, episode('363'));
      expect(log, ['367', '363']);
      expect(t.widget<Text>(now).data, contains('第 3 集'));
      expect(panel, findsOneWidget);
      t.view.physicalSize = const Size(844, 390);
      await t.pumpAndSettle();
      expect(t.widget<RotatedBox>(rotate).quarterTurns, 0);
      expect(panel, findsOneWidget);
      await press(t, full);
      expect(modes, [true, false]);
      expect(t.widget<Text>(now).data, contains('第 3 集'));
      expect(panel, findsNothing);
    },
  );
  testWidgets(
    'same episode avoids reload and next follows ordinal not opaque ID',
    (t) async {
      final log = <String>[];
      await boot(
        t,
        initialId: '377',
        selection: log,
        size: const Size(844, 390),
      );
      await press(t, full);
      await press(t, panel);
      await press(t, episode('377'));
      expect(log, ['377']);
      await press(t, next);
      expect(log, ['377', '363']);
      await press(t, panel);
      await press(t, find.byKey(const Key('order')));
      await press(t, episode('x28'));
      expect(t.widget<IconButton>(next).onPressed, isNull);
      await press(t, full);
    },
  );
  testWidgets(
    'back dismisses drawer before leaving fullscreen and safe fallback if locked',
    (t) async {
      final modes = <bool>[];
      await boot(
        t,
        mode: (f) async {
          modes.add(f);
          throw const FormatException();
        },
        size: const Size(320, 568),
      );
      await press(t, full);
      expect(t.widget<RotatedBox>(rotate).quarterTurns, 1);
      await press(t, panel);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(panel, findsOneWidget);
      expect(modes, [true]);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(panel, findsNothing);
      expect(modes, [true, false]);
    },
  );
  testWidgets(
    'keeps video subtree during fullscreen and restores mode on dispose',
    (t) async {
      final modes = <bool>[];
      int mounted = 0, disposed = 0;
      await boot(
        t,
        mode: (f) async {
          modes.add(f);
        },
        child: _Counter(onMount: () => mounted++, onRemove: () => disposed++),
      );
      await press(t, full);
      await press(t, panel);
      await press(t, episode('367'));
      expect(mounted, 1);
      expect(disposed, 0);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      expect(modes, [true, false]);
      expect(disposed, 1);
    },
  );
  testWidgets('failed switching retains current episode and fullscreen', (
    t,
  ) async {
    int opened = 0;
    await boot(
      t,
      make: () => TestBackend(
        start: (_) async {
          if (opened++ > 0) throw const FormatException();
        },
      ),
    );
    await press(t, full);
    await press(t, next);
    expect(t.widget<Text>(now).data, contains('第 1 集'));
    expect(find.byKey(const Key('retry')), findsOneWidget);
    expect(panel, findsOneWidget);
    await press(t, full);
  });
  testWidgets('late episode completion after dispose is harmless', (t) async {
    final pending = Completer<void>();
    int opened = 0;
    await boot(
      t,
      make: () => TestBackend(
        start: (_) async {
          if (opened++ > 0) await pending.future;
        },
      ),
    );
    await t.tap(next);
    await t.pump();
    expect(t.widget<IconButton>(next).onPressed, isNull);
    await t.pumpWidget(const SizedBox());
    pending.complete();
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'desktop sound keys update output and respect the last nonzero gain',
    (t) async {
      final engine = TestBackend();
      await boot(
        t,
        mobile: false,
        size: const Size(1280, 720),
        make: () => engine,
      );
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(engine.levels.last, closeTo(.95, .001));
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      expect(engine.levels.last, 0);
      await t.sendKeyEvent(LogicalKeyboardKey.keyM);
      await t.pump();
      expect(engine.levels.last, closeTo(.95, .001));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pump();
      expect(engine.levels.last, 1);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  testWidgets(
    'narrow video next to the episode panel retains sound and auto-next',
    (t) async {
      final detail = VideoDetail(
        id: 'small',
        title: '测试',
        lines: [
          ...sample.lines,
          PlayLine(id: 'other', name: 'B', episodes: episodes),
        ],
      );
      await boot(
        t,
        mobile: false,
        size: const Size(600, 355),
        detail: detail,
        previewSource: false,
      );
      await press(t, find.byKey(const Key('sound')));
      expect(find.byKey(const Key('volume-level')), findsOneWidget);
      expect(find.byKey(const Key('auto-next')), findsOneWidget);
      await press(t, find.byKey(const Key('auto-next')));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
  );
  for (final w in [320.0, 350.0, 470.0, 620.0, 700.0, 750.0]) {
    testWidgets('transport fits full screen width $w', (t) async {
      await boot(t, mobile: false, size: Size(w, 330), previewSource: false);
      await press(t, full);
      expect(find.byKey(const Key('sound')), findsOneWidget);
      expect(panel, findsOneWidget);
      if (w >= 470) expect(find.byKey(const Key('auto-next')), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    });
  }
  testWidgets('desktop F/E/Escape with seek, rate and download', (t) async {
    final flags = <bool>[];
    final backend = TestBackend();
    var taps = 0;
    await boot(
      t,
      mobile: false,
      size: const Size(1440, 900),
      mode: (f) async {
        flags.add(f);
      },
      make: () => backend,
      onDownload: (_) => taps++,
    );
    await press(t, find.byKey(const Key('download')));
    expect(taps, 1);
    await press(t, find.byKey(const Key('forward')));
    expect(backend.position.inSeconds, 10);
    await press(t, find.byKey(const Key('rate')));
    await press(t, find.text('1.5×'));
    expect(backend.lastRate, 1.5);
    for (final key in [LogicalKeyboardKey.keyF, LogicalKeyboardKey.keyE]) {
      await t.sendKeyEvent(key);
      await t.pumpAndSettle();
    }
    expect(find.byKey(const Key('close-panel')), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(panel, findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.pumpAndSettle();
    expect(flags, [true, false]);
  });
  testWidgets(
    'platform requests both landscape directions and restores previous choices',
    (t) async {
      final calls = <MethodCall>[];
      final messenger = t.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        calls.add(call);
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final mode = MobileScreenMode(
        restoreOrientations: const [DeviceOrientation.portraitUp],
      );
      await Future.wait([mode.set(true), mode.set(false)]);
      final orientations = calls
          .where((m) => m.method == 'SystemChrome.setPreferredOrientations')
          .toList();
      expect(orientations.length, 2);
      expect(orientations.first.arguments, [
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ]);
      expect(orientations.last.arguments, ['DeviceOrientation.portraitUp']);
    },
  );
}

class _Counter extends StatefulWidget {
  const _Counter({required this.onMount, required this.onRemove});
  final VoidCallback onMount, onRemove;
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  void dispose() {
    widget.onRemove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
