import 'dart:async';
import 'dart:io';

import 'package:cineisle/src/selection.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final plugin = InstalledPlugin.parse(
    File('../../plugins/dm27/plugin.json').readAsStringSync(),
  );
  final manifest = plugin.manifest;
  final id = manifest.id;
  final requests = <PageRequest>[];
  late SourceRegistry registry;
  late SelectedEpisodeResolver selection;
  late Future<void> Function(PageRequest) pause;

  WebSourceProvider provider() {
    final p = WebSourceProvider(
      manifest: manifest,
      rules: plugin.rules!,
      readPage: (r) async {
        requests.add(r);
        await pause(r);
        final ep = r.url.pathSegments.last.split('.').first;
        return {
          'ok': true,
          'data': {
            'kind': 'media',
            'type': 'hls',
            'url': 'https://cdn.example.org/$ep.m3u8',
          },
        };
      },
    );
    p.prime(
      VideoDetail(
        id: '57',
        title: '测试',
        detailUrl: manifest.baseUrl.resolve('/index.php/vod/detail/id/57.html'),
        lines: [
          PlayLine(
            id: '1',
            name: 'test',
            episodes: [
              for (final ep in ['17', '61'])
                Episode(
                  id: ep,
                  title: ep,
                  pageUrl: manifest.baseUrl.resolve(
                    '/index.php/vod/play/id/57/sid/1/nid/$ep.html',
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    return p;
  }

  setUp(() {
    requests.clear();
    pause = (_) async {};
    registry = SourceRegistry(providers: [provider()]);
    selection = SelectedEpisodeResolver(registry);
  });
  tearDown(() {
    selection.clear();
    registry.dispose();
  });
  test('explicit save reuses only the promoted item once and never a stale provider', () async {
    final media = await selection.resolve(id, '57', '1', '17');
    selection.promoted(id, '57', '1', '17', media);
    expect(selection.takeForDownload(id, '57', '1', '61'), isNull);
    expect(selection.takeForDownload(id, '57', '1', '17'), same(media));
    expect(selection.takeForDownload(id, '57', '1', '17'), isNull);
    selection.promoted(id, '57', '1', '17', media);
    registry.replace(provider());
    expect(selection.takeForDownload(id, '57', '1', '17'), isNull);
    selection.promoted(id, '57', '1', '17', media);
    selection.released();
    expect(selection.takeForDownload(id, '57', '1', '17'), isNull);
  });
  test(
    'peek only borrows a matching selection and never consumes it',
    () async {
      selection.prepare(id, '57', '1', '17');
      expect(await selection.peek(id, '57', '1', '61'), isNull);
      final borrowed = await selection.peek(id, '57', '1', '17');
      expect(borrowed, isNotNull);
      expect(await selection.resolve(id, '57', '1', '17'), same(borrowed));
      expect(requests, hasLength(1));
      expect(await selection.peek(id, '57', '1', '17'), isNull);
    },
  );
  test(
    'a pending peek cannot follow a newer selection or a replaced provider',
    () async {
      final gate = Completer<void>();
      pause = (_) => gate.future;
      selection.prepare(id, '57', '1', '17');
      final late = selection.peek(id, '57', '1', '17');
      selection.prepare(id, '57', '1', '61');
      gate.complete();
      expect(await late, isNull);
      expect(await selection.peek(id, '57', '1', '61'), isNotNull);
      registry.replace(provider());
      expect(await selection.peek(id, '57', '1', '61'), isNull);
    },
  );
  test('same selection joins an in-flight public page once and consumes the result', () async {
    final gate = Completer<void>();
    pause = (_) => gate.future;
    selection.prepare(id, '57', '1', '17');
    selection.prepare(id, '57', '1', '17');
    final selected = selection.resolve(id, '57', '1', '17');
    gate.complete();
    expect((await selected).url.path, '/17.m3u8');
    expect(requests, hasLength(1));
    await selection.resolve(id, '57', '1', '17');
    expect(requests, hasLength(2));
  });
  test(
    'different episode, disposal and provider replacement discard preparation',
    () async {
      final gate = Completer<void>();
      pause = (r) =>
          r.url.path.endsWith('17.html') ? gate.future : Future.value();
      selection.prepare(id, '57', '1', '17');
      await Future<void>.delayed(Duration.zero);
      selection.prepare(id, '57', '1', '61');
      gate.complete();
      expect(
        (await selection.resolve(id, '57', '1', '61')).url.path,
        '/61.m3u8',
      );
      expect(requests.first.isCancelled, true);
      selection.prepare(id, '57', '1', '17');
      await Future<void>.delayed(Duration.zero);
      registry.replace(provider());
      final count = requests.length;
      expect(
        (await selection.resolve(id, '57', '1', '17')).url.path,
        '/17.m3u8',
      );
      expect(requests.length, count + 1);
      selection.prepare(id, '57', '1', '17');
      selection.clear();
    },
  );
  test(
    'a rejected preparation never triggers a second request at play',
    () async {
      pause = (_) async => throw const SourceException('ACCESS_DENIED');
      selection.prepare(id, '57', '1', '61');
      await expectLater(
        selection.resolve(id, '57', '1', '61'),
        throwsA(
          isA<SourceException>().having((e) => e.code, 'code', 'ACCESS_DENIED'),
        ),
      );
      expect(requests, hasLength(1));
    },
  );
  test(
    'dynamic and challenge-capable plugins never start on selection',
    () async {
      final other = InstalledPlugin.parse(
        File('../../plugins/mutedm/plugin.json').readAsStringSync(),
      );
      registry.register(
        WebSourceProvider(
          manifest: other.manifest,
          rules: other.rules!,
          readPage: (r) async {
            requests.add(r);
            throw const SourceException('UNAVAILABLE');
          },
        ),
      );
      selection.prepare(other.manifest.id, '57', '1', '17');
      await Future<void>.delayed(Duration.zero);
      expect(requests, isEmpty);
    },
  );
}
