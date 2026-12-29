import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:test/test.dart';

List<JsonMap> catalogs() => [
      for (final name in ['blender', 'morevna', 'nfaj'])
        {
          'manifest': jsonDecode(
              File('../../plugins/$name/manifest.json').readAsStringSync()),
          'entries': jsonDecode(
              File('../../plugins/$name/catalog.json').readAsStringSync())
        }
    ];

void main() {
  test(
      'historical external catalog fixtures round-trip search, detail, selection and explicit rights offline',
      () async {
    final plugins = catalogs().map(OpenCatalogProvider.fromBundle).toList();
    expect(plugins.map((p) => p.count), [8, 1, 15]);
    final registry = SourceRegistry(providers: plugins);
    addTearDown(registry.dispose);
    final formats = <String>{};
    int count = 0;
    for (final p in plugins) {
      final m = p.manifest;
      final hits =
          (await registry.search(m.name, sourceIds: [m.id]).single).data!;
      expect(hits.hasMore, isFalse);
      expect(hits.items, hasLength(p.count));
      for (final summary in hits.items) {
        final video = await registry.detail(m.id, summary.id);
        expect(video.title, summary.title);
        expect(video.description, isNotEmpty);
        expect(video.pluginId, m.id);
        expect(jsonEncode(video.toJson()), isNot(contains('"file"')));
        for (final line in video.lines) {
          for (final ep in line.episodes) {
            final t = await registry.play(m.id,
                videoId: video.id, lineId: line.id, episodeId: ep.id);
            formats.add(t.type);
            expect(t.url.hasQuery, isFalse);
            expect(m.allowsMedia(t.url), isTrue);
            expect(t.canDownload(m), p.allowsSaving(video.id));
            expect(t.url.toString(), isNot(contains('%2520')));
            if (t.type == 'dash') expect(t.canDownload(m), isFalse);
            count++;
          }
        }
      }
    }
    expect(formats, {'mp4', 'dash'});
    expect(count, greaterThanOrEqualTo(27));
  });
  test('Chinese aliases, case-insensitive titles, and no synthetic episodes',
      () async {
    final p = catalogs().map(OpenCatalogProvider.fromBundle).toList();
    final rabbit = (await p[0].search('大熊兔')).items.single;
    expect((await p[0].search(' BIG   Bunny ')).items.single.id, rabbit.id);
    expect((await p[2].search('孙悟空')).items.single.id, '41061');
    final m = await p[1].detail('morevna');
    expect(m.complete, isFalse);
    expect(m.lines.first.episodes.map((e) => e.number), [3, 4]);
    expect(
        (await p[1].play(videoId: m.id, lineId: 'en', episodeId: 'ep3'))
            .url
            .toString(),
        contains('%20'));
    expect(
        () => p[1].play(videoId: m.id, lineId: 'en', episodeId: 'ep1'),
        throwsA(
            isA<SourceException>().having((e) => e.code, 'code', 'NOT_FOUND')));
    expect((await p[0].search('芙莉莲')).items, isEmpty);
    final id = (await p[0].search('singularity')).items.single.id;
    expect(p[0].allowsSaving(id), isFalse);
    expect(p[0].allowsSaving(rabbit.id), isTrue);
    expect(
        () => p[0].search('Spring', page: 2), throwsA(isA<SourceException>()));
  });
  test(
      'reject traversal, non-public origins, query credentials and mixed grants',
      () {
    for (final edit in <String, dynamic>{
      'host': '127.0.0.1',
      'path': '/foo/../bar.mp4',
      'type': 'hls',
      'downloadAllowed': false,
    }.entries) {
      final bundle = catalogs().first;
      final file =
          bundle['entries'][0]['lines'][0]['episodes'][0]['file'] as JsonMap;
      file[edit.key] = edit.value;
      expect(() => OpenCatalogProvider.fromBundle(bundle),
          throwsA(isA<SourceException>()));
    }
    final b = catalogs().first;
    b['entries'][0]['lines'][0]['episodes'][0]['file']['path'] =
        '/x.mp4?value=x.mp4';
    expect(() => OpenCatalogProvider.fromBundle(b),
        throwsA(isA<SourceException>()));
  });
}
