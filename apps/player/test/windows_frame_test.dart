import 'dart:io';

import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle/src/windows_frame.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _FrameHost extends CineIsleController {
  @override
  double get captionWidth => WindowsFrame.width;
  @override
  Widget dragRegion(Widget child) => WindowsFrame.dragRegion(child);
  @override
  List<UiSource> get sources => const [];
  @override
  List<UiVideo> get history => const [];
  @override
  List<UiVideo> get favorites => const [];
  @override
  List<UiDownload> get downloads => const [];
  @override
  Stream<UiSearchGroup> search(String keyword, {String? sourceId}) =>
      throw UnimplementedError();
  @override
  Future<VideoDetail> detail(UiVideo video) => throw UnimplementedError();
  @override
  Future<void> play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
  }) => throw UnimplementedError();
  @override
  Future<void> setFavorite(UiVideo video, bool favorite) =>
      throw UnimplementedError();
  @override
  Future<void> setSourceEnabled(String sourceId, bool enabled) =>
      throw UnimplementedError();
}

void main() {
  if (!Platform.isWindows) return;
  const channel = MethodChannel('window_manager');
  final events = <MethodCall>[];
  var zoomed = false;
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUp(() async {
    events.clear();
    zoomed = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call);
      switch (call.method) {
        case 'isMaximized':
          return zoomed;
        case 'maximize':
          zoomed = true;
          return true;
        case 'unmaximize':
          zoomed = false;
          return true;
        case 'isFullScreen':
          return false;
        default:
          return true;
      }
    });
    await WindowsFrame.configure();
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });
  Finder control(String name) => find.byKey(ValueKey('window-$name'));
  Future<void> start(WidgetTester t, Size view) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = view;
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    final shell = _FrameHost();
    addTearDown(shell.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: cineIsleTheme(),
        builder: (_, child) => WindowsFrame(child: child!),
        home: CineIsleShell(controller: shell),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets(
    'system caption is hidden and the three Flutter buttons dispatch real window commands',
    (t) async {
      final setup = events.singleWhere((c) => c.method == 'setTitleBarStyle');
      expect(setup.arguments['titleBarStyle'], 'hidden');
      expect(setup.arguments['windowButtonVisibility'], isFalse);
      await start(t, const Size(1280, 720));
      for (final button in ['minimize', 'maximize', 'close']) {
        expect(control(button), findsOneWidget);
        await t.tap(control(button));
        await t.pumpAndSettle();
        expect(events.any((c) => c.method == button), isTrue);
      }
      expect(zoomed, isTrue);
      await t.tap(control('maximize'));
      await t.pumpAndSettle();
      expect(zoomed, isFalse);
      expect(events.last.method, 'unmaximize');
    },
  );
  testWidgets(
    'title drag, double click, and top resize remain active away from navigation buttons',
    (t) async {
      await start(t, const Size(1280, 720));
      final zone = t.getRect(control('drag-region'));
      final point = Offset(zone.left + 280, zone.center.dy);
      await t.dragFrom(point, const Offset(36, 10));
      await t.pumpAndSettle();
      expect(events.any((c) => c.method == 'startDragging'), isTrue);
      await t.tapAt(point);
      await t.pump(const Duration(milliseconds: 100));
      await t.tapAt(point);
      await t.pumpAndSettle();
      expect(zoomed, isTrue);
      zoomed = false;
      await t.dragFrom(const Offset(515, 1), const Offset(0, 43));
      await t.pumpAndSettle();
      expect(events.any((c) => c.method == 'startResizing'), isTrue);
      await t.tap(find.byKey(const ValueKey('nav-downloads')));
      await t.pumpAndSettle();
      expect(find.text('暂无下载任务'), findsOneWidget);
    },
  );

  testWidgets(
    'fullscreen hides and restores the system substitutes without rebuilding the navigator',
    (t) async {
      await start(t, const Size(1100, 680));
      final before = t.state<NavigatorState>(find.byType(Navigator));
      await WindowsFrame.fullscreen(true);
      await t.pumpAndSettle();
      expect(control('close'), findsNothing);
      expect(control('minimize'), findsNothing);
      expect(control('maximize'), findsNothing);
      await WindowsFrame.fullscreen(false);
      await t.pumpAndSettle();
      expect(control('close'), findsOneWidget);
      expect(t.state<NavigatorState>(find.byType(Navigator)), same(before));
    },
  );

  for (final size in [
    const Size(640, 440),
    const Size(801, 510),
    const Size(1280, 720),
    const Size(1920, 1080),
  ]) {
    testWidgets('caption actions and help do not overlap at $size', (t) async {
      await start(t, size);
      final info = t.getRect(find.byTooltip('使用说明'));
      final buttons = t.getRect(control('minimize'));
      expect(info.right, lessThanOrEqualTo(buttons.left));
      final gear = find.byKey(const Key('open-settings'));
      final settings = t.getRect(gear);
      expect(info.right, lessThanOrEqualTo(settings.left));
      expect(settings.right, lessThanOrEqualTo(buttons.left));
      await t.tap(gear);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('settings-page')), findsOneWidget);
      expect(find.byKey(const Key('settings-drag-region')), findsOneWidget);
      await t.tap(find.byKey(const Key('settings-back')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('settings-page')), findsNothing);
      expect(t.getRect(control('close')).right, closeTo(size.width, .01));
      expect(buttons.top, 0);
      expect(t.takeException(), isNull);
    });
  }
}
