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
}
