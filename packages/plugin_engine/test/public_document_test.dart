import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:test/test.dart';

InstalledPlugin plugin(String key) => InstalledPlugin.parse(
    File('../../plugins/$key/plugin.json').readAsStringSync());
WebSourceProvider adapter(String key, String Function(PageRequest) html) {
  final data = plugin(key);
  return WebSourceProvider(
      manifest: data.manifest,
      rules: data.rules!,
      readPage: (r) async => parsePublicDocument(r, html(r)));
}

const detail = '''<h1>海岸</h1><div>
<a class="module-play-list-link" href="/p/17-2-9.html">第02集</a>
<a class="module-play-list-link" href="/p/17-2-15.html">第01集</a>
<a class="module-play-list-link" href="/p/98-2-7.html">混入内容</a>
<a class="module-play-list-link" href="/p/17-1-3.html">第01集</a>
</div>''';

String player([Map<String, dynamic> overrides = const {}]) {
  final data = <String, dynamic>{
    'flag': 'play',
    'encrypt': 0,
    'points': 0,
    'trysee': 0,
    'id': '17',
    'sid': 2,
    'nid': 15,
    'url': 'https://yzzy.play-cdn19.com/current/index.m3u8',
    'url_next': 'https://yzzy.play-cdn19.com/next/index.m3u8',
    ...overrides,
  };
  return '<body><script>var player_aaaa=${jsonEncode(data)};</script></body>';
}

Future<MediaTarget> play(WebSourceProvider p) =>
    p.play(videoId: '17', lineId: '2', episodeId: '15');

void main() {
  test(
      'the host resolves a dynamic playback CDN for saving without a download API',
      () async {
    final p =
        adapter('fcdm', (r) => r.operation == 'detail' ? detail : player());
    final registry = SourceRegistry(providers: [p]);
    addTearDown(registry.dispose);
    expect(p.manifest.allowsDownload, isFalse);
    final target = await registry.resolveDownload(p.manifest.id,
        videoId: '17', lineId: '2', episodeId: '15');
    expect(target.type, 'hls');
    expect(target.downloadForbidden, isFalse);
    final denied =
        MediaTarget.fromJson({...target.toJson(), 'downloadAllowed': false});
    expect(denied.downloadForbidden, isTrue);
    expect(MediaTarget.fromJson(denied.toJson()).downloadForbidden, isTrue);
  });

  test(
      'only recent matching public index data survives temporary connection errors',
      () async {
    var now = DateTime.utc(2026, 12, 27);
    final data = plugin('fcdm');
    int playCalls = 0;
    final p = WebSourceProvider(
        manifest: data.manifest,
        rules: data.rules!,
        clock: () => now,
        readPage: (request) async {
          if (request.operation == 'play') {
            playCalls++;
            throw const SourceException('TIMEOUT');
          }
          return parsePublicDocument(
              request,
              request.operation == 'search'
                  ? '<div class="module-card-item"><a href="/v/17.html">海岸</a><div class="module-card-item-title"><a href="/v/17.html">海岸</a></div></div>'
                  : detail);
        });
    await p.search('海岸');
    await p.detail('17');
    const error = SourceException('UNAVAILABLE');
    now = now.add(const Duration(minutes: 3));
    expect(p.recentSearch('海岸', error)?.items.single.id, '17');
    expect(p.recentSearch('海岸 第二季', error), isNull);
    expect(p.recentSearch('海岸', const SourceException('RATE_LIMITED')), isNull);
    expect(p.recentDetail('18', error), isNull);
    expect(
        p.recentDetail('17', const SourceException('LOGIN_REQUIRED')), isNull);
    now = now.add(const Duration(minutes: 8));
    expect(p.recentSearch('海岸', error), isNull);
    expect(p.recentDetail('17', error)?.id, '17');
    await expectLater(play(p), throwsA(isA<SourceException>()));
    expect(playCalls, 1);
    now = now.add(const Duration(minutes: 19));
    expect(p.recentDetail('17', error), isNull);
    p.invalidate();
    expect(p.recentSearch('海岸', error), isNull);
  });

  test('distribution manifests are independent, validated and round trip', () {
    final names =
        (jsonDecode(File('../../plugins/distribution.json').readAsStringSync())
                as List)
            .cast<String>();
    final seen = <String>{};
    for (final name in names) {
      final p = plugin(name);
      expect(seen.add(p.manifest.id), isTrue);
      expect(p.manifest.siteHosts, [p.manifest.baseUrl.host]);
      expect(InstalledPlugin.fromJson(p.toJson()).toJson(), p.toJson());
    }
  });
  test(
      'public HTML search, detail and play validate the exact requested episode',
      () async {
    final operations = <String>[];
    final p = adapter('fcdm', (r) {
      operations.add(r.operation);
      if (r.operation == 'search') {
        expect(r.url.queryParameters['wd'], '海 岸');
        return '''<div class="module-card-item">
          <a href="/v/17.html"><img data-original="https://pic3.yzzyimg.online/17.jpg"></a>
          <div class="module-card-item-title"><a href="/v/17.html">海岸</a></div>
          <a href="https://other.invalid/v/23.html">无关条目</a>
          </div>''';
      }
      if (r.operation == 'detail') return detail;
      expect(r.url.path, '/p/17-2-15.html');
      return player();
    });
    final results = await p.search('海 岸');
    expect(results.items.single.id, '17');
    expect(results.items.single.cover!.host, 'pic3.yzzyimg.online');
    final d = await p.detail('17');
    expect(d.lines.map((l) => l.id), ['1', '2']);
    expect(d.lines.last.episodes.map((e) => e.id), ['15', '9']);
    final media = await play(p);
    expect(media.url.path, '/current/index.m3u8');
    expect(media.downloadAllowed, isFalse);
    expect(operations, ['search', 'detail', 'play']);
  });

  test('public extractor refuses mismatched, gated or executable player fields',
      () async {
    for (final page in [
      player({'id': '18'}),
      player({'nid': 9}),
      player({'sid': 1}),
      player({'points': 1}),
      player({'trysee': 60}),
      player({'encrypt': 1}),
      player({'encrypt': 2}),
      player({'flag': 'preview'}),
      player({'url': 'https://cache.internal/stream.m3u8'}),
      player({'url': 'http://yzzy.play-cdn19.com/index.m3u8'}),
      player({'url': 'javascript:void(0)'}),
      player({'url': 'https://yzzy.play-cdn19.com/iframe.html'}),
      player() + player(),
      '<body><script>var player_aaaa=evil()</script></body>',
      '<div>请先登录后观看</div>' + player(),
      '<div>请输入图片中的数字</div>' + player(),
    ]) {
      final p = adapter('fcdm', (r) => r.operation == 'detail' ? detail : page);
      await expectLater(play(p), throwsA(isA<SourceException>()));
    }
  });
  test('single original episode list preserves every original provider segment',
      () async {
    final p = adapter('dm530', (r) {
      if (r.operation == 'detail')
        return '''<h4><span class="names">海岸</span></h4>
        <ul><li class="ep-col"><a href="/v/18-12-3.html">第3集完结</a></li>
        <li class="ep-col"><a href="/v/18-16-2.html">第2集</a></li>
        <li class="ep-col"><a href="/v/18-13-1.html">01</a></li></ul>''';
      expect(r.url.path, '/v/18-16-2.html');
      return '<iframe src="/_p_?url=https%3A%2F%2Fplay.modujx10.com%2Ftest.m3u8&amp;cfg=0"></iframe>';
    });
    final d = await p.detail('18');
    expect(d.lines.single.id, 'main');
    expect(d.lines.single.episodes.map((e) => e.id), ['13-1', '16-2', '12-3']);
    p.prime(d);
    final target =
        await p.play(videoId: '18', lineId: 'main', episodeId: '16-2');
    expect(target.type, 'hls');
    expect(target.url.host, 'play.modujx10.com');
    expect(() => p.rules.episodePath('18', 'main', '1-2-3'),
        throwsA(isA<SourceException>()));
  });

  test('an unlisted CDN is accepted for a confirmed public episode', () async {
    const moved = 'https://edgenew.example.net/stream.m3u8';
    final p = adapter('fcdm',
        (r) => r.operation == 'detail' ? detail : player({'url': moved}));
    expect((await play(p)).url.toString(), moved);
  });
  test('frame URL is unique, same origin and matches the configured path',
      () async {
    const url = 'https%3A%2F%2Fplay.modujx10.com%2Fa.m3u8';
    for (final raw in [
      'https://other.invalid/_p_?url=$url',
      '/_p_?url=$url&url=$url',
      '/other?url=$url',
      '/_p_?url=https://other.invalid/a.m3u8'
    ]) {
      final p = adapter(
          'dm530',
          (r) => r.operation == 'detail'
              ? '<h4><span class="names">海岸</span></h4><li class="ep-col"><a href="/v/18-16-2.html">第2集</a></li>'
              : '<iframe src="$raw"></iframe>');
      await expectLater(
          p.play(videoId: '18', lineId: 'main', episodeId: '16-2'),
          throwsA(isA<SourceException>()));
    }
  });
  test('allow only declared document modes and limited templates', () {
    for (final extra in [
      {'documentPlayback': 'eval'},
      {'episodePath': '/p/{video}-{line}-{episode}.exe'},
      {'framePath': 'https://other.invalid/'},
      {'singleList': true},
      {'loginPath': '/user'},
      {'episodePath': '/p/{video}/{line}/{episode}/..'},
    ]) {
      final p = plugin('fcdm');
      expect(
          () => WebRules.fromJson({...p.rules!.values, ...extra}, p.manifest),
          throwsA(isA<SourceException>()));
    }
  });
}
