import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:test/test.dart';

SourceManifest api(String key) => SourceManifest(
      id: 'org.example.$key',
      name: key,
      version: '1.0.0',
      type: 'http',
      baseUrl: Uri.parse('https://api.example.org/v1/'),
    );
SourceManifest web() => InstalledPlugin.parse(
        File('../../plugins/yhdmtv/plugin.json').readAsStringSync())
    .manifest;
const item = VideoSummary(id: 'video', title: 'Title');
const hit = SearchPage(items: [item]);
Map<String, dynamic> success(JsonMap data) => {'ok': true, 'data': data};
const realDetail = {
  'id': '3959/153',
  'title': '葬送的芙莉莲',
  'detailUrl': 'https://www.yhdmtv.cc/v/3959/153',
  'complete': true,
  'lines': [
    {
      'id': 'main',
      'name': '主线路',
      'episodes': [
        {
          'id': '377',
          'number': 2,
          'title': '第02集',
          'pageUrl': 'https://www.yhdmtv.cc/p/3959/153/377',
        },
        {
          'id': '367',
          'number': 1,
          'title': '第01集',
          'pageUrl': 'https://www.yhdmtv.cc/p/3959/153/367',
        },
      ],
    },
  ],
};

class _Fake implements SourceProvider {
  _Fake(String key, this.read) : manifest = api(key);
  @override
  final SourceManifest manifest;
  final Future<SearchPage> Function(String) read;
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) => read(keyword);
  @override
  Future<VideoDetail> detail(String id) => throw UnimplementedError();
  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) =>
      throw UnimplementedError();
}

Matcher code(String expected) =>
    isA<SourceException>().having((e) => e.code, 'code', expected);
void main() {
  test(
    'aggregate streams first response and isolates duplicate IDs and failures',
    () async {
      final slow = Completer<SearchPage>();
      final registry = SourceRegistry(
        providers: [
          _Fake('slow', (_) => slow.future),
          _Fake('fast', (_) async => const SearchPage(items: [item, item])),
          _Fake(
            'gated',
            (_) async => throw const SourceException('VERIFICATION_REQUIRED'),
          ),
        ],
      );
      addTearDown(registry.dispose);
      final results = <SourceSearchResult>[];
      final done = registry.search('Title').forEach(results.add);
      await Future<void>.delayed(Duration.zero);
      expect(
        results.map((r) => r.sourceId),
        containsAll(['org.example.fast', 'org.example.gated']),
      );
      expect(results.firstWhere((r) => r.isSuccess).data!.items, hasLength(1));
      expect(
        results.firstWhere((r) => !r.isSuccess).error?.code,
        'VERIFICATION_REQUIRED',
      );
      slow.complete(hit);
      await done;
      expect(results.last.sourceId, 'org.example.slow');
      expect(results.last.data!.items.single.id, 'video');
    },
  );
  test(
      'queue is bounded, disabled sources are skipped and duplicate requested keys are ignored',
      () async {
    int count = 0, peak = 0;
    final registry = SourceRegistry(
      concurrency: 2,
      providers: [
        for (int i = 0; i < 7; i++)
          _Fake('s$i', (_) async {
            count++;
            if (count > peak) peak = count;
            await Future<void>.delayed(Duration.zero);
            count--;
            return hit;
          }),
      ],
    );
    addTearDown(registry.dispose);
    registry.setEnabled('org.example.s2', false);
    expect(await registry.search('foo').toList(), hasLength(6));
    expect(peak, 2);
    expect(
      await registry.search('foo',
          sourceIds: ['org.example.s1', 'org.example.s1']).length,
      1,
    );
    expect(await registry.search('foo', sourceIds: []).length, 0);
  });
  test(
    'new query cancels old result, including a never completing provider',
    () async {
      final late = Completer<SearchPage>();
      final registry = SourceRegistry(
        providers: [
          _Fake('s', (q) => q == 'a' ? late.future : Future.value(hit)),
        ],
      );
      addTearDown(registry.dispose);
      final old = registry.search('a').toList();
      await Future<void>.delayed(Duration.zero);
      final current = registry.search('b').toList();
      expect(await old, isEmpty);
      expect((await current).single.isSuccess, true);
      late.complete(hit);
      expect(() => registry.search('  '), throwsA(code('INVALID_ARGUMENT')));
    },
  );
  test(
    'timeout signals physical WebView cancellation and ignores late responses',
    () async {
      final never = Completer<JsonMap>();
      late PageRequest pending;
      final registry = SourceRegistry(
        timeout: const Duration(milliseconds: 30),
        providers: [
          WebSourceProvider(
            manifest: web(),
            rules: InstalledPlugin.parse(
                    File("../../plugins/yhdmtv/plugin.json").readAsStringSync())
                .rules!,
            readPage: (p) {
              pending = p;
              return never.future;
            },
          ),
        ],
      );
      addTearDown(registry.dispose);
      final r = await registry.search('test').single;
      expect(r.error?.code, 'TIMEOUT');
      await pending.cancelled;
      expect(pending.isCancelled, true);
      never.complete(success({'page': 1, 'hasMore': false, 'items': []}));
    },
  );
  test(
    'new registry generation invalidates active and queued requests',
    () async {
      final hold = Completer<JsonMap>();
      late PageRequest pending;
      final r = SourceRegistry(
        providers: [
          WebSourceProvider(
            manifest: web(),
            rules: InstalledPlugin.parse(
                    File("../../plugins/yhdmtv/plugin.json").readAsStringSync())
                .rules!,
            readPage: (p) {
              pending = p;
              return hold.future;
            },
          ),
        ],
      );
      addTearDown(r.dispose);
      final old = r.search('test').toList();
      await Future<void>.delayed(Duration.zero);
      r.setEnabled(web().id, false);
      await pending.cancelled;
      expect(await old, isEmpty);
      expect(r.isEnabled(web().id), false);
      expect(await r.search('test').toList(), isEmpty);
      r.setEnabled(web().id, true);
      final future = r.detail(web().id, '3959/153');
      final failed = expectLater(future, throwsA(code('CANCELLED')));
      r.remove(web().id);
      await failed;
      expect(r.manifests, isEmpty);
    },
  );
  test(
    'page bridge handles map, single and double JSON, including query escaping',
    () async {
      const text = '海风 & 7#集';
      final body = success({'page': 1, 'hasMore': false, 'items': []});
      for (final v in [body, jsonEncode(body), jsonEncode(jsonEncode(body))]) {
        expect(decodePageResponse(v), body);
      }
      expect(
        () => decodePageResponse('no object'),
        throwsA(code('INVALID_RESPONSE')),
      );
      final p = WebSourceProvider(
        manifest: web(),
        rules: InstalledPlugin.parse(
                File("../../plugins/yhdmtv/plugin.json").readAsStringSync())
            .rules!,
        readPage: (request) async {
          expect(request.url.queryParameters, {'keyword': text});
          expect(request.script, startsWith('JSON.stringify('));
          expect(request.script, contains('function inspectSite('));
          return body;
        },
      );
      expect((await p.search(text)).items, isEmpty);
      await expectLater(
        p.search(text, page: 2),
        throwsA(code('INVALID_ARGUMENT')),
      );
      await expectLater(p.detail('../play'), throwsA(code('INVALID_ARGUMENT')));
    },
  );
  test(
    'play reuses detail and persists no direct address, honors opaque IDs',
    () async {
      int calls = 0;
      final p = WebSourceProvider(
        manifest: web(),
        rules: InstalledPlugin.parse(
                File("../../plugins/yhdmtv/plugin.json").readAsStringSync())
            .rules!,
        readPage: (r) async {
          calls++;
          if (r.operation == 'detail') return success(realDetail);
          expect(r.operation, 'play');
          expect(r.url.path, '/p/3959/153/367');
          return success({
            'kind': 'media',
            'type': 'hls',
            'url': 'https://v.cdnlz14.com/test.m3u8',
          });
        },
      );
      final d = await p.detail('3959/153');
      expect(d.lines.single.episodes.first.id, '367');
      for (int i = 0; i < 2; i++) {
        final media = await p.play(
          videoId: d.id,
          lineId: 'main',
          episodeId: '367',
        );
        expect(media.type, 'hls');
      }
      expect(calls, 3);
      final malformed = jsonDecode(jsonEncode(realDetail)) as JsonMap;
      malformed['lines'][0]['episodes'][0]['pageUrl'] =
          'https://www.yhdmtv.cc/p/99/153/377';
      expect(
        () => p.prime(VideoDetail.fromJson(malformed)),
        throwsA(code('PAGE_CHANGED')),
      );
    },
  );
  test(
    'pending and login states cannot produce a successful media URL',
    () async {
      final pending = {
        'ok': false,
        'error': {'code': 'PENDING'},
      };
      expect(PageRequest.pending(pending), true);
      final p = WebSourceProvider(
        manifest: web(),
        rules: InstalledPlugin.parse(
                File("../../plugins/yhdmtv/plugin.json").readAsStringSync())
            .rules!,
        readPage: (_) async => pending,
      );
      p.prime(VideoDetail.fromJson(realDetail));
      await expectLater(
        p.play(videoId: '3959/153', lineId: 'main', episodeId: '367'),
        throwsA(code('NO_MEDIA')),
      );
    },
  );
  test(
      'HTTP POST keeps API routes restricted but can return a rotating media URL',
      () async {
    final paths = <String>[];
    final p = HttpSourceProvider(
      manifest: api('api'),
      post: (url, payload) async {
        paths.add(url.path);
        expect(url.host, 'api.example.org');
        if (url.path.endsWith('search')) {
          expect(payload, {'keyword': 'Title', 'page': 1});
          return hit.toJson();
        }
        if (url.path.endsWith('detail')) {
          expect(payload, {'videoId': 'v'});
          return success({
            'id': 'wrong',
            'title': 'test',
            'lines': [],
            'complete': true,
          });
        }
        expect(payload, {'videoId': 'v', 'lineId': 'a', 'episodeId': 'b'});
        return success({
          'kind': 'media',
          'type': 'mp4',
          'url': 'https://moved.example.org/video.mp4',
        });
      },
    );
    expect((await p.search(' Title ')).items.single.id, 'video');
    await expectLater(p.detail('v'), throwsA(code('INVALID_RESPONSE')));
    final item = await p.play(videoId: 'v', lineId: 'a', episodeId: 'b');
    expect(item.url.host, 'moved.example.org');
    expect(item.canDownload(p.manifest), isFalse);
    expect(paths, ['/v1/search', '/v1/detail', '/v1/play']);
  });
  test('host can abort a pending HTTP transport on cancellation', () async {
    final cancelled = Completer<void>();
    final payload = Completer<JsonMap>();
    final p = HttpSourceProvider(
        manifest: api('cancel'),
        post: (url, request) {
          SourceRegistry.currentCancellation!.then((_) => cancelled.complete());
          return payload.future;
        });
    final r = SourceRegistry(providers: [p]);
    addTearDown(r.dispose);
    final done = r.search('query').toList();
    await Future<void>.delayed(Duration.zero);
    r.cancelSearch();
    await cancelled.future.timeout(const Duration(seconds: 1));
    expect(await done, isEmpty);
    expect(SourceRegistry.currentCancellation, isNull);
    payload.complete(hit.toJson());
  });
}
