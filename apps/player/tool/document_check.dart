// Standalone public plugin compatibility check. A resolved address is not
// evidence of playback. The player test checks the first frame separately.
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle/src/public_reader.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2) {
    stderr.writeln('document_check.dart <title> <plugin.json> [...]');
    exitCode = 64;
    return;
  }
  for (final path in args.skip(1)) {
    final file = File(path);
    final plugin = InstalledPlugin.parse(await file.readAsString());
    final manifest = plugin.manifest;
    if (plugin.rules?.documentPlayback == null)
      throw ArgumentError('Public HTML plugins only');
    final reader = PublicDocumentReader();
    final data = <String, Object?>{'plugin': manifest.id};
    try {
      PublicHttp.localProxyHosts =
          Platform.environment['CINE_SITE_PROXY'] == '1'
          ? {manifest.baseUrl.host}
          : const {};
      final source = WebSourceProvider(
        manifest: manifest,
        rules: plugin.rules!,
        readPage: reader.read,
      );
      final sw = Stopwatch()..start();
      final found = await source.search(args.first);
      data['searchMs'] = sw.elapsedMilliseconds;
      data['matches'] = found.items.length;
      final title =
          found.items.where((e) => e.title == args.first).firstOrNull ??
          found.items.firstOrNull;
      if (title == null) throw const SourceException('NOT_FOUND');
      data['exactTitle'] = title.title == args.first;
      data['hasCover'] = title.cover != null;
      sw.reset();
      final item = await source.detail(title.id);
      data['detailMs'] = sw.elapsedMilliseconds;
      data['lines'] = item.lines.length;
      data['sameTitle'] = item.title == title.title;
      final ids = <Map<String, Object?>>[];
      data['choices'] = ids;
      for (final l in item.lines.take(
        Platform.environment['CINE_SITE_LINES'] == 'all' ? 8 : 1,
      )) {
        if (l.episodes.isEmpty) continue;
        final row = <String, Object?>{
          'line': l.id,
          'episodes': l.episodes.length,
        };
        ids.add(row);
        sw.reset();
        try {
          final target = await source.play(
            videoId: item.id,
            lineId: l.id,
            episodeId: l.episodes.first.id,
          );
          row['protocol'] = target.type;
          row['mediaHost'] = target.url.host;
        } on SourceException catch (e) {
          row['error'] = e.code;
        }
        row['ms'] = sw.elapsedMilliseconds;
      }
    } on SourceException catch (e) {
      data['error'] = e.code;
    } catch (e) {
      data['error'] = e.runtimeType.toString();
    } finally {
      reader.close();
      PublicHttp.localProxyHosts = const {};
    }
    stdout.writeln(jsonEncode(data));
  }
}
