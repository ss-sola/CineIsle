import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store implements OfflineHlsVault {
  final values = <String, String>{};
  @override
  Future<String?> read(String id) async => values[id];
  @override
  Future<void> write(String id, String value) async => values[id] = value;
  @override
  Future<void> remove(String id) async => values.remove(id);
}

void main() {
  final id = 'a' * 64;
  final iv = '1' * 32;
  late Directory folder;
  late File movie, index;
  late _Store store;
  late HttpClient client;
  late List<int> bytes;
  setUp(() async {
    folder = await Directory.systemTemp.createTemp('cine-local-hls-');
    movie = File('${folder.path}/$id.hlsenc');
    index = File('${movie.path}.ci-index');
    client = HttpClient()..findProxy = (_) => 'DIRECT';
    store = _Store();
    bytes = List.generate(160, (i) => i);
    await movie.writeAsBytes(bytes);
  });
  tearDown(() async {
    client.close(force: true);
    await folder.delete(recursive: true);
  });

  Future<void> setupLayout(List<List<Object>> layout, {int count = 1}) async {
    final blob = utf8.encode(
      jsonEncode({
        'version': 2,
        'plan': 'c' * 64,
        'sha256': OfflineHlsKeys.indexDigest(bytes),
        'size': bytes.length,
        'layout': layout,
      }),
    );
    await index.writeAsBytes(blob);
    final keys = OfflineHlsKeys([
      for (var i = 0; i < count; i++)
        Uint8List.fromList(List.filled(16, i + 43)),
    ], DateTime.now().toUtc().add(const Duration(minutes: 10)));
    await keys.persist(store, id, OfflineHlsKeys.indexDigest(blob));
    keys.close();
    expect(keys.usable, isFalse);
  }

  Future<({int code, List<int> data, String? cache})> get(
    Uri u, {
    String? origin,
    String? range,
  }) async {
    final req = await client.getUrl(u);
    if (origin != null) req.headers.set('origin', origin);
    if (range != null) req.headers.set('range', range);
    final response = await req.close();
    final data = await response.fold<List<int>>([], (all, b) => all..addAll(b));
    return (
      code: response.statusCode,
      data: data,
      cache: response.headers.value('cache-control'),
    );
  }

  test('VOD reopens encrypted segments, switches keys, and restores clear sections', () async {
    await setupLayout([
      [32, 1000000, 0, 0, iv],
      [32, 1000000, 2, 1, '2' * 32],
      [96, 1000000, 0],
    ], count: 2);
    final vod = (await LocalVod.open(movie.uri, vault: store))!;
    addTearDown(vod.close);
    final manifest = utf8.decode((await get(vod.entry)).data);
    expect('#EXT-X-KEY:METHOD=AES-128'.allMatches(manifest), hasLength(2));
    expect(manifest, contains('IV=0x$iv'));
    expect(manifest, contains('#EXT-X-KEY:METHOD=NONE'));
    expect(manifest, contains('#EXT-X-DISCONTINUITY'));
    final refs = RegExp(r'URI="([^"]+)"')
        .allMatches(manifest)
        .map((m) => Uri.parse(m[1]!))
        .toList();
    expect(refs, hasLength(2));
    for (final (i, url) in refs.indexed) {
      expect(url.origin, vod.entry.origin);
      expect(url.path, matches(RegExp(r'^/[A-Za-z0-9_-]{32}/\d+\.key$')));
      final result = await get(url);
      expect(result.code, 200);
      expect(result.cache, 'no-store');
      expect(result.data, List.filled(16, i + 43));
      expect((await get(url, origin: 'https://example.org')).code, 404);
      expect((await get(url.replace(query: 'stale=1'))).code, 404);
      expect((await get(url.replace(path: '/unknown.key'))).code, 404);
    }
    final media = const LineSplitter()
        .convert(manifest)
        .where((line) => line.startsWith('http'))
        .toList();
    expect(media, hasLength(3));
    final part = await get(Uri.parse(media[1]), range: 'bytes=8-19');
    expect(part.code, 206);
    expect(part.data, bytes.sublist(40, 52));
    expect((await get(Uri.parse(media.last))).data, bytes.sublist(64));
  });

  test('an encrypted index never falls back to playing raw data without the matching vault', () async {
    await setupLayout([
      [160, 1000000, 0, 0, iv],
    ]);
    await expectLater(
      LocalVod.open(movie.uri),
      throwsA(isA<SourceException>()),
    );
    await expectLater(
      LocalVod.open(movie.uri, vault: _Store()),
      throwsA(isA<SourceException>()),
    );
    await index.writeAsString(
      (await index.readAsString()).replaceFirst(iv, '2' * 32),
    );
    await expectLater(
      LocalVod.open(movie.uri, vault: store),
      throwsA(isA<SourceException>()),
    );
    await index.delete();
    await expectLater(
      LocalVod.open(movie.uri, vault: store),
      throwsA(isA<SourceException>()),
    );
  });

  test('unsupported rows cannot reach an offline authorization', () async {
    for (final layout in <List<List<Object>>>[
      [
        [160, 1000000, 0, 0, 'bad'],
      ],
      [
        [160, 1000000, 0, 1, iv],
      ],
      [
        [159, 1000000, 0, 0, iv],
        [1, 1000000, 0],
      ],
      [
        [160, 1000000, 0],
      ],
    ]) {
      await setupLayout(layout);
      await expectLater(
        LocalVod.open(movie.uri, vault: store),
        throwsA(isA<SourceException>()),
      );
    }
  });

  test(
    'encrypted initialization map and separate audio have their own key state',
    () async {
      await setupLayout([
        [32, 0, 1, 0, iv],
        [64, 2000000, 0, 0, iv],
        [64, 2000000, 4, 1, '2' * 32],
      ], count: 2);
      final vod = (await LocalVod.open(movie.uri, vault: store))!;
      addTearDown(vod.close);
      final master = utf8.decode((await get(vod.entry)).data);
      expect(master, contains('#EXT-X-MEDIA:TYPE=AUDIO'));
      for (final track in [1, 2]) {
        final list = utf8.decode(
          (await get(vod.entry.resolve('$track.m3u8'))).data,
        );
        expect(list, contains('/${track - 1}.key'));
        if (track == 1)
          expect(
            list.indexOf('#EXT-X-KEY:'),
            lessThan(list.indexOf('#EXT-X-MAP:')),
          );
      }
    },
  );

  test('version 1 clear downloads stay independent of key storage', () async {
    final plain = await movie.rename('${folder.path}/$id.ts');
    await File('${plain.path}.ci-index').writeAsString(
      jsonEncode({
        'version': 1,
        'size': bytes.length,
        'sha256': 'd' * 64,
        'layout': [
          [160, 1000000, 0],
        ],
      }),
    );
    final vod = (await LocalVod.open(plain.uri))!;
    addTearDown(vod.close);
    final text = utf8.decode((await get(vod.entry)).data);
    expect(text, isNot(contains('#EXT-X-KEY')));
    expect(text, contains('#EXT-X-ENDLIST'));
  });
}
