import 'fixture_sources.dart';

import 'dart:io';

import 'package:cineisle/main.dart';
import 'package:cineisle/src/controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'app launch, aggregated search, favorite, play, fullscreen select and resume',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(390, 844);
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      final dir = Directory.systemTemp.createTempSync('isle-flow-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final controller = await t.runAsync(
        () =>
            AppController.open(dir, preview: true, fixtures: fixtureSources()),
      );
      expect(controller, isNotNull);
      final c = controller!;
      await t.pumpWidget(CineIsleApp(preview: true, bootstrap: () async => c));
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
      Future<void> tap(String name) async {
        final f = find.byKey(Key(name));
        expect(f, findsOneWidget, reason: name);
        await t.ensureVisible(f);
        await t.tap(f);
        await t.pump();
        await t.pump(const Duration(milliseconds: 450));
        await t.pump();
      }

      expect(c.history, isEmpty);
      await t.enterText(find.byKey(const Key('keyword')), '芙莉莲');
      await tap('submit-search');
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
      expect(find.text('葬送的芙莉莲'), findsOneWidget);
      expect(find.text('3 个片源'), findsOneWidget);
      for (final key in [
        'caption-org.cycani.web-2964',
        'caption-com.mutedm.web-2383',
        'caption-cc.yhdmtv.web-3959/153',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget);
      }
      await tap('caption-cc.yhdmtv.web-3959/153');
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
      await tap('favorite');
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
      expect(c.favorites.single.videoId, '3959/153');
      expect(find.byKey(const Key('pick-download')), findsNothing);
      await tap('episode-367');
      await t.pump(const Duration(seconds: 1));
      await tap('fullscreen');
      expect(
        t.widget<RotatedBox>(find.byKey(const Key('orientation'))).quarterTurns,
        1,
      );
      await tap('episodes');
      await tap('episode-363');
      await t.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('episodes')), findsOneWidget);
      expect(find.byKey(const Key('close-panel')), findsNothing);
      await tap('fullscreen');
      await tap('back');
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
      bool flushed = false;
      c.flush().then((_) {
        flushed = true;
      });
      for (var i = 0; i < 80 && !flushed; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 12)),
        );
        await t.pump(const Duration(milliseconds: 20));
      }
      expect(flushed, isTrue);
      expect(c.history.single.episodeId, '363');
      expect(c.history.single.positionMs, greaterThan(0));
      expect(c.speedLabel('cc.yhdmtv.web'), isNull);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 6),
      );
    },
    timeout: const Timeout(Duration(seconds: 45)),
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
