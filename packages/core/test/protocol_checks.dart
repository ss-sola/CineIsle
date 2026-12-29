// Dependency-free smoke run: dart packages/core/test/protocol_checks.dart
import 'dart:convert';
import 'dart:io';

import '../lib/cineisle_core.dart';

void _check(bool condition, String label) {
  if (!condition) throw StateError('Failed: $label');
}

void _reject(void Function() action, [String? code]) {
  try {
    action();
  } on SourceException catch (e) {
    _check(code == null || code == e.code, 'wrong code for $code');
    _check(!e.toString().contains('private'), 'sensitive error');
    return;
  }
  throw StateError('Expected validation to reject input.');
}

File _fixture() {
  for (final origin in [Directory.current.uri, Platform.script.resolve('.')]) {
    var root = origin;
    for (var i = 0; i < 5; i++) {
      final f = File.fromUri(root.resolve('docs/CineIsle-sources.json'));
      if (f.existsSync()) return f;
      root = root.resolve('../');
    }
  }
  throw StateError('Run from the workspace root or the core package.');
}

const _http = <String, dynamic>{
  'apiVersion': 1,
  'id': 'org.example.demo',
  'name': 'Demo',
  'version': '1.0.0',
  'type': 'http',
  'baseUrl': 'https://api.example.org/v1/',
  'capabilities': ['search', 'detail', 'play', 'download'],
};

const _target = <String, dynamic>{
  'kind': 'media',
  'type': 'mp4',
  'url': 'https://cdn.example.org/file.mp4',
};

const _scope = <String, dynamic>{
  'sourceId': 'demo',
  'version': '1.0.0',
  'network': 'wifi',
  'platform': 'win',
  'quality': '1080p',
  'startMode': 'cold',
};
const _now = 1800000000000;

List<JsonMap> _events(int count, [JsonMap extra = const {}]) => List.generate(
      count,
      (i) => <String, dynamic>{
        ..._scope,
        'lineId': 'main',
        'at': _now - i,
        'attemptId': '$i',
        'origin': 'host',
        'userInitiated': true,
        'kind': 'media',
        'outcome': 'played',
        'framePresented': true,
        'firstFrameMs': 1000,
        'watchMs': 20000,
        'stallMs': 0,
        ...extra,
      },
    );

SpeedBadge? _grade(List<JsonMap> history, [JsonMap scope = _scope]) =>
    speedBadge(history, scope, nowMs: _now);

final protocolChecks = <String, void Function()>{
  'opaque IDs stay intact and never carry signed URLs into history': () {
    final http = SourceManifest.fromJson(_http);
    const safe = [
      "3959/153",
      "A:A-1_2",
      "作品:第01集",
      "v2/episode-03",
      "ep%2F09",
      "abc+/XYZ==",
      "series:01:2",
      "100%",
      "0007"
    ];
    const blocked = [
      "https://cdn.example.org/a.mp4?sig=private",
      "  hTtPs://cdn.example.org/a.mp4  ",
      "//cdn.example.org/movie.m3u8",
      "cdn.example.org/path/video",
      "content://media/42",
      "file:///private/video.mp4",
      "data:video/mp4;base64,private",
      "blob:https://example.org/anon",
      "/a.m3u8?token=private",
      "episode&X-Amz-Signature=private",
      "https%3A%2F%2Fcdn.example.org%2Fv.mp4",
      "https%253A%252F%252Fcdn.example.org%252Fa.mp4",
      "raw:https://cdn.example.org/v.mp4",
      "line%3Ftoken%3Dprivate"
    ];
    VideoDetail detail(String id, String line, String episode) =>
        VideoDetail.fromJson({
          'id': id,
          'title': '作品',
          'complete': true,
          'lines': [
            {
              'id': line,
              'name': 'Line',
              'episodes': [
                {'id': episode, 'title': 'Episode'}
              ]
            }
          ]
        }, manifest: http);
    for (final id in safe) {
      _check(isSafeCatalogId(id), 'legal ID');
      final item = detail(id, id, id);
      _check(item.id == id && item.episode(id, id).id == id, 'unchanged ID');
    }
    for (final id in blocked) {
      _check(!isSafeCatalogId(id), 'address in ID');
      _reject(
          () => SearchPage.fromJson({
                'page': 1,
                'items': [
                  {'id': id, 'title': '作品'}
                ],
                'hasMore': false
              }, manifest: http),
          'INVALID_RESPONSE');
      _reject(() => detail(id, 'l', 'e'), 'INVALID_RESPONSE');
      _reject(() => detail('v', id, 'e'), 'INVALID_RESPONSE');
      _reject(() => detail('v', 'l', id), 'INVALID_RESPONSE');
    }
  },
  'requires search, detail and playback without a permissions field': () {
    final manifest = SourceManifest.fromJson(_http);
    _check(
        manifest.supportsPlayback &&
            !manifest.toJson().containsKey('permissions'),
        'capabilities');
    for (final caps in [
      <String>[],
      ['search'],
      ['search', 'detail'],
      ['play'],
      ['detail', 'play']
    ]) {
      _reject(() => SourceManifest.fromJson({..._http, 'capabilities': caps}));
    }
    final legacy = {
      'api': ['api.example.org'],
      'images': <String>[],
      'media': ['cdn.example.org']
    };
    final restored = SourceManifest.fromJson({..._http, 'permissions': legacy});
    _check(
        !restored.toJson().containsKey('permissions'), 'legacy normalisation');
    _reject(() => SourceManifest.fromJson({
          ..._http,
          'permissions': {...legacy, 'media': <String>[]}
        }));
    _check(restored.allowsImage(Uri.parse('https://new.example.org/art.jpg')),
        'public cover');
    _check(
        !restored
            .allowsNavigation(Uri.parse('https://other.example.org/movie/')),
        'site boundary');
  },
  'three manifests, 112 episode IDs, complete round trips': () {
    final bundle = decodeSourceJson(_fixture().readAsStringSync());
    final sources = <String, SourceManifest>{};
    for (final raw in bundle['manifests']) {
      final m = SourceManifest.fromJson(raw);
      _check(!m.allowsDownload, 'web does not grant offline access');
      sources[m.id] = SourceManifest.parse(jsonEncode(m.toJson()));
    }
    _check(sources.length == 3, 'manifest count');
    int count = 0;
    for (final raw in bundle['samples']) {
      final manifest = sources[raw['pluginId']]!;
      final detail = VideoDetail.fromJson(
        raw,
        manifest: manifest,
        expectedId: raw['id'],
      );
      final copy = VideoDetail.fromJson(detail.toJson(), manifest: manifest);
      _check(copy.title == detail.title && copy.complete, 'detail round trip');
      for (final line in copy.lines) {
        _check(line.episodes.length == 28, 'episode count');
        count += line.episodes.length;
      }
      if (copy.id == '3959/153') {
        _check(copy.episode('main', '367').number == 1, 'opaque id 367');
        _check(copy.lines.first.episodes[2].id == '363', 'third episode');
      }
      if (copy.id == '2383') {
        _check(
          copy.episode('2', '7').pageUrl!.path == '/video/2383/play/2/7',
          'M1',
        );
        _check(
          copy.episode('1', '7').pageUrl!.path == '/video/2383/play/1/7',
          'M2',
        );
      }
      _reject(() => copy.episode('missing', '7'), 'NOT_FOUND');
    }
    _check(count == 112, 'all page references');
  },
  'strict JSON, manifest authority and version boundaries': () {
    final m = SourceManifest.parse(jsonEncode(_http));
    _check(m.allowsApi(m.baseUrl.resolve('search')), 'api allowed');
    _check(!m.allowsMedia(m.baseUrl), 'api not media');
    _check(m.allowsDownload, 'http opted in');
    for (final invalid in <JsonMap>[
      {'version': '1.0'},
      {'type': 'javascript'},
      {'entry': 'entry.js'},
      {'apiVersion': 2},
      {'id': '../../escape'},
      {
        'capabilities': ['search', 'detail'],
      },
      {'baseUrl': 'https://api.example.org/v1/../'},
      {'baseUrl': 'https://api.example.org/v1/?token=private'},
      {'baseUrl': 'https://@api.example.org/v1/'},
      {'baseUrl': 'https://user:password@api.example.org/v1/'},
      {'baseUrl': 'https://api.example.org:8080/v1/'},
      {'baseUrl': 'http://api.example.org/v1/'},
    ]) {
      _reject(() => SourceManifest.fromJson({..._http, ...invalid}));
    }
    for (final host in [
      '*.example.org',
      '127.0.0.1',
      'foo.local',
      'localhost',
      '[::1]',
    ]) {
      _reject(
        () => SourceManifest.fromJson({..._http, 'baseUrl': 'https://$host/'}),
        'POLICY_DENIED',
      );
    }
    _reject(() => decodeSourceJson(r'{"id":1,"\u0069d":2}'));
    _reject(() => decodeSourceJson(r'{"id":1,"id":2}'));
    _reject(() => decodeSourceJson('{"a":1}', maxBytes: 6));
    _reject(() => decodeSourceJson('not-json'));
    _reject(() => decodeSourceJson('{"a":' + '[' * 49 + '0' + ']' * 49 + '}'));
    final text = decodeSourceJson(
      r'{"id":1,"child":{"id":2,"text":"[\"a\"]"}}',
    );
    _check(text['child']['id'] == 2, 'same key in child is legal');
  },
  'invalid pagination or malformed payload is not a successful empty search':
      () {
    _check(normalizeKeyword('  电影 & 109  ') == '电影 & 109', 'keyword');
    _reject(() => normalizeKeyword(' \t '), 'INVALID_ARGUMENT');
    _reject(() => normalizeKeyword('🔍' * 101), 'INVALID_ARGUMENT');
    const item = {'id': 'v', 'title': '片名'};
    final search = SearchPage.fromJson({
      'page': 1,
      'items': [item],
      'hasMore': null,
    }, expectedPage: 1);
    _check(
      search.items.single.id == 'v' && search.hasMore == null,
      'nullable hasMore',
    );
    _reject(() => SearchPage.fromJson(search.toJson(), expectedPage: 2));
    _reject(() => SearchPage.fromJson({'page': 1, 'items': []}));
    _reject(
      () => SearchPage.fromJson({
        'page': 1,
        'items': [item, item],
        'hasMore': false,
      }),
    );
    _reject(
      () => SearchPage.fromJson({'page': 1, 'items': [], 'hasMore': true}),
    );
    _reject(() => VideoSummary.fromJson({'id': 1, 'title': 'x'}));
    _reject(() => VideoSummary.fromJson({'id': 'v', 'title': 'a' * 201}));
  },
  'sort only reliable numbering, keep specials and duplicated numbers stable':
      () {
    const series = <JsonMap>[
      {'id': '79', 'title': '2', 'number': 2},
      {'id': '80', 'title': '1', 'number': 1},
    ];
    PlayLine parse(List<JsonMap> a) =>
        PlayLine.fromJson({'id': 'x', 'name': 'main', 'episodes': a});
    _check(parse(series).episodes.first.id == '80', 'ascending');
    _check(
      parse([
            ...series,
            {'id': '0', 'title': 'SP'},
          ]).episodes.first.id ==
          '79',
      'specials',
    );
    _check(
      parse([
            ...series,
            {'id': '0', 'title': 'x', 'number': 1},
          ]).episodes.first.id ==
          '79',
      'ambiguous',
    );
    _reject(() => parse([...series, series.first]));
    _reject(
      () => VideoDetail.fromJson({
        'id': 'v',
        'title': 'x',
        'complete': true,
        'lines': [],
      }, expectedId: 'other'),
    );
  },
  'download authorization is explicit, media expires, blocked URLs remain private':
      () {
    final http = SourceManifest.fromJson(_http);
    final video = MediaTarget.fromJson(_target, manifest: http);
    _check(!video.canDownload(http), 'missing media grant');
    final allowed = MediaTarget.fromJson({
      ..._target,
      'downloadAllowed': true,
    }, manifest: http);
    _check(allowed.canDownload(http), 'both grants');
    final rotated = MediaTarget.fromJson({
      ...allowed.toJson(),
      'url': 'https://new.example.org/clip.mp4?edition=3'
    }, manifest: http);
    _check(http.allowsMedia(rotated.url), 'dynamic streaming CDN');
    _check(rotated.canDownload(http),
        'explicit download grant follows validated media');
    _check(http.allowsImage(rotated.url) && !http.allowsApi(rotated.url),
        'artwork may use a CDN but API calls remain tied to the host');
    _check(http.allowsSubtitle(rotated.url), 'public HTTPS subtitles');
    final denied = SourceManifest.fromJson({
      ..._http,
      'capabilities': ['search', 'detail', 'play'],
    });
    _reject(() => allowed.validateFor(denied), 'POLICY_DENIED');
    final expired = MediaTarget.fromJson({
      ...allowed.toJson(),
      'expiresAt': '2000-01-01T00:00:00Z',
    });
    _check(expired.isExpired() && !expired.canDownload(http), 'expired');
    _reject(
      () => MediaTarget.fromJson({
        ..._target,
        'expiresAt': '2030-02-30T00:00:00Z',
      }),
    );
    _reject(
      () => MediaTarget.fromJson({..._target, 'downloadAllowed': 'yes'}),
    );
    _reject(
      () => MediaTarget.fromJson({
        ..._target,
        'headers': {'Authorization': 'private'},
      }),
    );
    _reject(() => MediaTarget.fromJson({..._target, 'kind': 'external'}));
    _reject(
      () => MediaTarget.fromJson({
        ..._target,
        'subtitles': [
          {
            'language': 'zh',
            'name': '简体中文',
            'url': 'https://cdn.local/v.vtt',
          },
        ],
      }, manifest: http),
    );
    for (final u in [
      'https://user@cdn.example.org/movie.mp4',
      'https://media.lan/movie.mp4',
      'https://private.home.arpa/movie.mp4',
      'https://127.0.0.1/movie.mp4',
      'https://[::1]/movie.mp4',
      'https://10.0.0.7/video.mp4',
      'https://loop.local/movie.mp4',
      'https://cdn.example.org/video.m3u8',
      'https://cdn.example.org/watch.html',
      'https://cdn.example.org/movie.mp4#private',
      'blob:https://cdn.example.org/abc',
      'file:///tmp/video.mp4',
      'http://cdn.example.org/video.mp4',
      'https://example.org/?token=private',
    ]) {
      _reject(
        () => MediaTarget.fromJson({..._target, 'url': u}, manifest: http),
      );
    }
  },
  'mutually exclusive response and challenge redirects': () {
    final m = SourceManifest.fromJson(_http);
    final c = {
      'code': 'LOGIN_REQUIRED',
      'pageUrl': 'https://api.example.org/login',
    };
    _reject(
      () => decodeResult(
        {'ok': false, 'error': c},
        MediaTarget.fromJson,
        manifest: m,
      ),
      'LOGIN_REQUIRED',
    );
    _reject(
      () => decodeResult(
        {
          'ok': false,
          'error': {...c, 'pageUrl': 'https://other.org/auth'},
        },
        MediaTarget.fromJson,
        manifest: m,
      ),
      'POLICY_DENIED',
    );
    _reject(
      () => decodeResult({
        'ok': true,
        'error': c,
        'data': _target,
      }, MediaTarget.fromJson),
    );
    _reject(() => SourceException.fromJson({'code': 'INTERNAL_PAYLOAD'}));
    final target = decodeResult({
      'ok': true,
      'data': _target,
    }, MediaTarget.fromJson);
    _check(target.type == 'mp4', 'decode success');
  },
  'inadequate evidence renders no value, text or grading': () {
    for (final h in [
      _events(9),
      _events(10, {'watchMs': 11999}),
      _events(10, {'framePresented': false}),
      _events(50, {'userInitiated': false}),
      _events(10, {'at': _now - 48 * 3600000 - 1}),
      _events(10, {'at': _now + 1}),
      _events(30, {'attemptId': 'same'}),
      _events(30, {'origin': 'plugin'}),
      _events(10, {'kind': 'external'}),
      _events(10, {'outcome': 'cancelled'}),
      _events(10, {'outcome': 'login'}),
      _events(11, {'firstFrameMs': double.nan}),
    ]) {
      _check(
        _grade(h) == null && badgeText(h, _scope, nowMs: _now) == '',
        'hidden',
      );
    }
    final h = _events(10);
    h.first['lineId'] = 'm2';
    _check(_grade(h) != null, 'source combines lines');
    _check(
      _grade(h, {..._scope, 'lineId': 'main'}) == null,
      'line independent',
    );
    for (final key in _scope.keys) {
      _check(_grade(h, {..._scope, key: 'other'}) == null, 'bucket $key');
    }
  },
  'speed thresholds, 50-item window and unstable override': () {
    for (final entry in const {
      1000: '极速',
      2500: '流畅',
      4000: '一般',
      7000: '一般',
      14999: '一般',
      15000: '一般',
      15001: '缓慢',
    }.entries) {
      _check(
        _grade(_events(10, {'firstFrameMs': entry.key}))?.label == entry.value,
        'bucket',
      );
    }
    final old =
        _grade(_events(10, {'firstFrameMs': 15001, 'outcome': 'timeout'}));
    _check(old?.label == '缓慢' && old?.failure == 0, 'late but real');
    _check(_grade(_events(9, {'firstFrameMs': 15001})) == null,
        'not enough late samples');
    final h = _events(10);
    h[0]['outcome'] = 'timeout';
    h[1]['outcome'] = 'resolve_error';
    _check(_grade(h)?.label == '不稳定', 'failures');
    h[2]['outcome'] = 'decode_error';
    _check(_grade(h) == null, 'less than 8 successes');
    _check(_grade(_events(10, {'stallMs': 1000}))?.label == '不稳定', 'stalls');
    final history = _events(60);
    for (final e in history.take(3)) {
      e['firstFrameMs'] = 8000;
    }
    final grade = _grade(history)!;
    _check(
      grade.count == 50 && grade.p95 == 8000 && grade.label == '一般',
      'tail cap',
    );
  },
};

void main() {
  for (final entry in protocolChecks.entries) {
    entry.value();
    stdout.writeln('PASS ' + entry.key);
  }
}
