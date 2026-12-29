import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:test/test.dart';

SourceManifest site(String name) => SourceManifest.parse(
    File('../../plugins/$name/manifest.json').readAsStringSync());
Map<String, dynamic> gate(PageRequest r, String code, {Uri? forged}) => {
      'ok': false,
      'error': {'code': code, 'pageUrl': (forged ?? r.url).toString()}
    };

WebRules fixtureRules(String name) => InstalledPlugin.parse(
        File('../../plugins/$name/plugin.json').readAsStringSync())
    .rules!;
void main() {
  test(
      'fresh search results are reused, source invalidation frees them, challenges pause automatic searches',
      () async {
    var now = DateTime.utc(2026, 1, 1);
    var calls = 0, restricted = false;
    final m = site('cycani');
    final p = WebSourceProvider(
        manifest: m,
        rules: fixtureRules('cycani'),
        clock: () => now,
        readPage: (r) async {
          calls++;
          if (restricted) return gate(r, 'VERIFICATION_REQUIRED');
          return {
            'ok': true,
            'data': {
              'items': [
                {
                  'id': '2964',
                  'title': 'Result',
                  'detailUrl': 'https://www.cycani.org/anime/2964'
                }
              ],
              'page': 1,
              'hasMore': false
            }
          };
        });
    await p.search(' A ');
    await p.search('A');
    expect(calls, 1);
    now = now.add(const Duration(minutes: 3));
    await p.search('A');
    expect(calls, 2);
    p.invalidate();
    await p.search('A');
    expect(calls, 3);
    restricted = true;
    await expectLater(p.search('B'), throwsA(isA<SourceException>()));
    expect(p.autoSearch, isFalse);
    now = now.add(const Duration(minutes: 16));
    expect(p.autoSearch, isTrue);
  });
  test(
      'a captcha is bound to one exact request and provider, expires and can be cancelled',
      () async {
    var now = DateTime.utc(2026, 12, 27);
    final m = site('mutedm');
    final destinations = <Uri>[];
    Future<JsonMap> verify(PageRequest r) async {
      destinations.add(r.url);
      return gate(r, 'VERIFICATION_REQUIRED');
    }

    final p = WebSourceProvider(
        manifest: m,
        rules: fixtureRules("mutedm"),
        readPage: verify,
        clock: () => now);
    final other = WebSourceProvider(
        manifest: m, rules: fixtureRules("mutedm"), readPage: verify);
    final registry = SourceRegistry(providers: [p]);
    addTearDown(registry.dispose);
    Future<SourceException> challenge() async =>
        (await registry.search('片名 a&b').single).error!;
    final c = await challenge();
    expect(destinations, hasLength(1));
    expect(c.isChallenge, isTrue);
    expect(c.toString(), isNot(contains('www.')));
    expect(p.challengeEntry(c), destinations.first);
    expect(p.challengeEntry(c)!.queryParameters, {'q': '片名 a&b'});
    expect(other.challengeEntry(c), isNull);
    final copy = SourceException.fromJson(jsonDecode(jsonEncode(c.toJson())),
        manifest: m);
    expect(p.challengeEntry(copy), isNull);
    now = now.add(const Duration(minutes: 15));
    expect(p.challengeEntry(c), isNull);
    final again = await challenge();
    expect(p.challengeEntry(again), isNotNull);
    registry.setEnabled(m.id, false);
    expect(p.challengeEntry(again), isNull);
    expect(destinations, hasLength(2));
  });
  test(
      'same site redirects, mismatched keywords and unrelated hosts cannot open forms',
      () async {
    for (final text in [
      'https://www.mutedm.com/member',
      'https://www.mutedm.com/search?q=other',
      'https://example.org/',
      'http://www.mutedm.com/search?q=one'
    ]) {
      final p = WebSourceProvider(
          manifest: site('mutedm'),
          rules: fixtureRules('mutedm'),
          readPage: (r) async =>
              gate(r, 'VERIFICATION_REQUIRED', forged: Uri.parse(text)));
      await expectLater(
          p.search('one'),
          throwsA(isA<SourceException>()
              .having((e) => e.code, 'code', 'POLICY_DENIED')));
    }
  });
  test(
      'redirected login opens only the reviewed first-party form and never assumes media',
      () async {
    final m = site('cycani');
    var calls = 0;
    final p = WebSourceProvider(
        manifest: m,
        rules: fixtureRules('cycani'),
        readPage: (r) async {
          calls++;
          if (calls == 1)
            throw SourceException('LOGIN_REQUIRED', pageUrl: r.url);
          return {
            'ok': false,
            'error': {'code': 'NO_MEDIA'}
          };
        });
    await expectLater(
        p.detail('2964'),
        throwsA(isA<SourceException>().having(
            (e) => p.challengeEntry(e)?.toString(),
            'verified login',
            'https://www.cycani.org/login')));
    expect(calls, 1);
    await expectLater(
        p.detail('2964'),
        throwsA(isA<SourceException>()
            .having((e) => e.code, 'after login', 'NO_MEDIA')));
    expect(calls, 2);
  });
}
