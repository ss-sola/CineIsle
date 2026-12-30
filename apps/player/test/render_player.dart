import 'fixture_sources.dart';

import 'dart:io';
import 'dart:ui' as ui;

import 'package:cineisle/src/controller.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = Directory('${Platform.environment['SystemRoot']}/Fonts');
    final yahei = FontLoader('Microsoft YaHei UI')
      ..addFont(
        File('${fonts.path}/msyh.ttc')
            .readAsBytes()
            .then((v) => ByteData.sublistView(v)),
      )
      ..addFont(
        File('${fonts.path}/msyhbd.ttc')
            .readAsBytes()
            .then((v) => ByteData.sublistView(v)),
      );
    await yahei.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });

  testWidgets(
    'render actual Flutter fullscreen selector',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(844, 390);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final dir = Directory.systemTemp.createTempSync('isle-preview-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final controller = (await t.runAsync(
        () =>
            AppController.open(dir, preview: true, fixtures: fixtureSources()),
      ))!;
      final video =
          (await controller.search('葬送的芙莉莲', sourceId: 'cc.yhdmtv.web').first)
              .items
              .first;
      final detail = await controller.detail(video);
      final theme = cineIsleTheme();
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: 'Microsoft YaHei UI',
              ),
            ),
            debugShowCheckedModeBanner: false,
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () =>
                      controller.play(context, video, detail: detail),
                  child: const Text('Play'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.text('Play'));
      for (int i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 4)),
        );
      }
      Future<void> tap(String k) async {
        await t.tap(find.byKey(Key(k)));
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
      }

      await tap('fullscreen');
      await tap('episodes');
      await tap('episode-363');
      await tap('episodes');
      await t.pump(const Duration(milliseconds: 250));
      const name = 'flutter-episodes';
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/screenshots').create(recursive: true);
        await File('build/screenshots/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });

      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      controller.dispose();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets(
    'in-app floating view, settings and private logs on a phone',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final root = Directory.systemTemp.createTempSync('cine-float-');
      addTearDown(() => root.deleteSync(recursive: true));
      final app = (await t.runAsync(
        () =>
            AppController.open(root, preview: true, fixtures: fixtureSources()),
      ))!;
      final video =
          (await app.search('葬送的芙莉莲', sourceId: 'cc.yhdmtv.web').first)
              .items
              .first;
      final detail = await app.detail(video);
      final view = GlobalKey();
      final theme = cineIsleTheme();
      await t.pumpWidget(
        RepaintBoundary(
          key: view,
          child: MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: 'Microsoft YaHei UI',
              ),
            ),
            debugShowCheckedModeBanner: false,
            home: CineIsleShell(controller: app),
          ),
        ),
      );
      await t.pumpAndSettle();
      Future<void> snapshot(String name) async {
        final boundary =
            view.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        await t.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await Directory('build/screenshots').create(recursive: true);
          await File('build/screenshots/$name.png')
              .writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }

      Future<void> tap(String key) async {
        final control = find.byKey(Key(key));
        await t.ensureVisible(control);
        await t.pump();
        await t.tap(control);
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));
      }

      var returned = false;
      final route = app.play(
        t.element(find.byType(CineIsleShell)),
        video,
        detail: detail,
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      await t.pump();
      route.then((_) {
        returned = true;
      });
      for (int i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 100));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
      }
      expect(
        t.widget<IconButton>(find.byKey(const Key('player-float'))).onPressed,
        isNotNull,
      );
      await tap('player-float');
      for (int i = 0; i < 24 && !returned; i++) {
        await t.pump(const Duration(milliseconds: 30));
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 8)),
        );
      }
      expect(
        returned,
        isTrue,
        reason: 'Restore underlying app navigation after minimizing',
      );
      expect(find.byKey(const Key('floating-player')), findsOneWidget);
      await snapshot('floating-player');
      await tap('open-settings');
      expect(find.byKey(const Key('settings-page')), findsOneWidget);
      expect(find.byKey(const Key('floating-player')), findsOneWidget);
      await tap('floating-restore');
      expect(find.byKey(const Key('player-float')), findsOneWidget);
      await tap('back');
      app.activityLog.add(ActivityKind.wifi);
      app.activityLog.add(ActivityKind.resumed, value: 3);
      app.activityLog.add(
        ActivityKind.stored,
        reason: 'OFFLINE_CACHE_UNSPECIFIED',
      );
      final trace = app.activityLog.trace(sourceId: 'org.example.web');
      trace
          .forLine(1)
          .record(RuntimeStage.resolve, ms: 380, format: MediaFormat.hls);
      trace
          .forLine(1)
          .record(
            RuntimeStage.playlist,
            level: LogLevel.warning,
            status: 503,
            ms: 2300,
            code: 'UNAVAILABLE',
          );
      trace
          .forLine(2)
          .record(RuntimeStage.lineSwitch, level: LogLevel.warning, value: 1);
      trace
          .forLine(2)
          .record(
            RuntimeStage.firstFrame,
            ms: 795,
            decoder: DecoderKind.media3,
          );
      app.activityLog
          .trace(sourceId: 'org.example.web')
          .record(
            RuntimeStage.segmentFailed,
            level: LogLevel.error,
            status: 403,
            code: 'EXPIRED',
            part: 48,
            total: 166,
            ms: 1160,
          );
      await t.ensureVisible(find.byKey(const Key('settings-view-logs')));
      await t.pump(const Duration(milliseconds: 280));
      await snapshot('download-settings');
      await tap('settings-view-logs');
      await snapshot('activity-log');
      expect(find.textContaining('离线播放未验证'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox.shrink());
      await t.pumpAndSettle();
      app.dispose();
      await t.pump();
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
    timeout: const Timeout(Duration(seconds: 60)),
  );
}
