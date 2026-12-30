import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'fixtures.dart';

Finder byId(String name) => find.byKey(ValueKey(name));

Future<void> _openWhileLoading(WidgetTester t, CinePlayerWindow w) async {
  addTearDown(w.close);
  await t.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (c) => Scaffold(
          body: TextButton(
            onPressed: () => w.open(c),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await t.tap(find.text('open'));
  await t.pump();
  await t.pump();
}

void main() {
  testWidgets(
    'download and float respond during resolution before a decoder exists',
    (t) async {
      final pending = Completer<MediaTarget>();
      final source = FakeSource()..handler = (_) => pending.future;
      final choices = <String>[];
      final w = CinePlayerWindow(
        PlayerRequest(
          detail: sample,
          lineId: fixedLine,
          episodeId: episodes.first.id,
          source: source,
          onDownloadLine: (_, line, ep) => choices.add('${line.id}/${ep.id}'),
        ),
        onClose: () {},
        factory: () => throw StateError('closed before the address arrived'),
      );
      await _openWhileLoading(t, w);
      expect(w.session.loading, isTrue);
      expect(w.session.preparing, isNull);
      await t.tap(byId('download'));
      await t.pump();
      expect(choices, ['$fixedLine/${episodes.first.id}']);
      await t.tap(byId('player-float'));
      await t.pump();
      expect(byId('floating-player'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await t.tap(byId('floating-restore'));
      await t.pump();
      await t.pump();
      expect(w.session.loading, isTrue);
      expect(source.calls, 1);
      await t.tap(byId('player-float'));
      await t.pump();
      await t.tap(byId('floating-close'));
      await t.pumpAndSettle();
      pending.complete(good);
      await t.pump();
      expect(w.closed, isTrue);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'first frame can arrive in the floating player without a second open',
    (t) async {
      final frame = Completer<void>();
      final backend = TestBackend(start: (_) => frame.future);
      int opens = 0;
      final w = CinePlayerWindow(
        PlayerRequest(
          detail: sample,
          lineId: fixedLine,
          episodeId: episodes.first.id,
          preview: true,
        ),
        onClose: () {},
        factory: () {
          opens++;
          return backend;
        },
      );
      await _openWhileLoading(t, w);
      expect(w.session.preparing, same(backend));
      await t.tap(byId('player-float'));
      await t.pump();
      expect(w.floating, isTrue);
      expect(w.session.ready, isFalse);
      frame.complete();
      await t.pumpAndSettle();
      expect(w.session.visible, same(backend));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await t.tap(byId('floating-restore'));
      await t.pumpAndSettle();
      expect(w.session.visible, same(backend));
      expect(opens, 1);
      expect(backend.activations, 1);
      await t.tap(byId('back'));
      await t.pumpAndSettle();
      expect(backend.releases, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'download follows the pending choice while the previous frame remains visible',
    (t) async {
      final first = TestBackend();
      final next = Completer<void>();
      final backend = TestBackend(start: (_) => next.future);
      final line = PlayLine(id: 'line-b', name: '其他', episodes: episodes);
      final downloads = <String>[];
      final picker = Completer<void>();
      var opens = 0;
      final w = CinePlayerWindow(
        PlayerRequest(
          detail: VideoDetail(
            id: sample.id,
            title: sample.title,
            lines: [...sample.lines, line],
          ),
          lineId: fixedLine,
          episodeId: episodes.first.id,
          preview: true,
          onDownloadLine: (_, l, ep) {
            downloads.add('${l.id}/${ep.id}');
            return picker.future;
          },
        ),
        onClose: () {},
        factory: () => opens++ == 0 ? first : backend,
      );
      await _openWhileLoading(t, w);
      await t.pumpAndSettle();
      unawaited(w.session.selectFromLine(line, episodes[1], manual: true));
      await t.pump();
      expect(w.session.visible, same(first));
      expect(w.session.preparing, same(backend));
      await t.tap(byId('download'));
      await t.tap(byId('download'));
      expect(downloads, ['line-b/${episodes[1].id}']);
      picker.complete();
      await t.pump();
      await t.tap(byId('player-float'));
      await t.pump();
      expect(find.textContaining(episodes[1].title), findsOneWidget);
      next.complete();
      await t.pumpAndSettle();
      expect(w.session.visible, same(backend));
      await t.tap(byId('floating-close'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );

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
