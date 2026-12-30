import 'dart:async';

import 'package:cineisle_player/cineisle_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

Finder byId(String name) => find.byKey(ValueKey(name));

void main() {
  for (final size in const [Size(320, 568), Size(980, 670), Size(1440, 900)]) {
    testWidgets(
      'float, snap, navigate and restore without a new stream at $size',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        final backend = TestBackend();
        final source = FakeSource();
        final signals = <PlayerSignal>[];
        final headphones = StreamController<void>.broadcast(sync: true);
        addTearDown(headphones.close);
        var closes = 0;
        final window = CinePlayerWindow(
          PlayerRequest(
            detail: sample,
            lineId: fixedLine,
            episodeId: episodes.first.id,
            source: source,
            onDownload: (_, _) {},
            onSignal: (code, _, _) => signals.add(code),
          ),
          onClose: () => closes++,
          factory: () => backend,
          headphoneEvents: headphones.stream,
        );
        addTearDown(window.close);
        await t.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: [
                    TextButton(
                      onPressed: () => window.open(context),
                      child: const Text('start'),
                    ),
                    TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              const Scaffold(body: Text('other route')),
                        ),
                      ),
                      child: const Text('navigate'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('start'));
        await t.pumpAndSettle();
        expect(backend.activations, 1);
        expect(source.calls, 1);
        expect(byId('player-float'), findsOneWidget);
        await window.session.seek(const Duration(seconds: 37));
        await t.pump();
        await t.tap(byId('player-float'));
        await t.pumpAndSettle();
        final mini = byId('floating-player');
        expect(window.floating, true);
        expect(mini, findsOneWidget);
        expect(find.text('navigate'), findsOneWidget);
        expect(t.getRect(mini).right, closeTo(size.width - 12, 1));
        expect(backend.discarded, false);
        expect(backend.playing, true);
        await t.dragFrom(t.getCenter(mini), Offset(-size.width, -60));
        await t.pumpAndSettle();
        expect(t.getRect(mini).left, closeTo(12, 1));
        await t.dragFrom(t.getCenter(mini), Offset(size.width, 1000));
        await t.pumpAndSettle();
        expect(t.getRect(mini).right, closeTo(size.width - 12, 1));
        expect(t.getRect(mini).bottom, lessThan(size.height));
        await t.tap(find.text('navigate'));
        await t.pumpAndSettle();
        expect(find.text('other route'), findsOneWidget);
        expect(mini, findsOneWidget);
        await t.tap(byId('floating-toggle'));
        await t.pump();
        expect(backend.playing, false);
        await t.tap(byId('floating-toggle'));
        await t.pump();
        expect(backend.playing, true);
        headphones.add(null);
        await t.pump();
        expect(backend.playing, false);
        await t.tap(byId('floating-restore'));
        await t.pumpAndSettle();
        expect(window.floating, false);
        expect(byId('player-float'), findsOneWidget);
        expect(backend.position, const Duration(seconds: 37));
        expect(backend.playing, false);
        expect(backend.activations, 1);
        expect(source.calls, 1);
        expect(
          signals,
          containsAllInOrder([
            PlayerSignal.minimized,
            PlayerSignal.headphonePause,
            PlayerSignal.restored,
          ]),
        );
        await t.tap(byId('player-float'));
        await t.pumpAndSettle();
        t.view.physicalSize = const Size(390, 600);
        await t.pumpAndSettle();
        expect(t.getRect(mini).right, closeTo(378, 1));
        await t.tap(byId('floating-close'));
        await t.pumpAndSettle();
        expect(backend.releases, 1);
        expect(closes, 1);
        expect(headphones.hasListener, false);
        expect(find.text('other route'), findsOneWidget);
        expect(mini, findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'minimizing full screen restores screen mode and preserves episode switching',
    (t) async {
      final modes = <bool>[];
      final videos = <TestBackend>[];
      final w = CinePlayerWindow(
        PlayerRequest(
          detail: sample,
          lineId: fixedLine,
          episodeId: episodes.first.id,
          source: FakeSource(),
          onScreenMode: (full) async => modes.add(full),
        ),
        onClose: () {},
        factory: () {
          final b = TestBackend();
          videos.add(b);
          return b;
        },
      );
      addTearDown(w.close);
      await t.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (c) => Scaffold(
              body: TextButton(
                onPressed: () => w.open(c),
                child: const Text('go'),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      await t.tap(byId('fullscreen'));
      await t.pumpAndSettle();
      await t.tap(byId('player-float'));
      await t.pumpAndSettle();
      expect(modes, [true, false]);
      await t.tap(byId('floating-next'));
      await t.pumpAndSettle();
      expect(w.session.current.id, episodes[1].id);
      expect(videos, hasLength(2));
      expect(videos.first.discarded, true);
      await t.tapAt(t.getCenter(byId('floating-player')));
      await t.pumpAndSettle();
      expect(find.textContaining(episodes[1].title), findsWidgets);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(w.closed, true);
      expect(videos.last.releases, 1);
      expect(t.takeException(), isNull);
    },
  );
}
