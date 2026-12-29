import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/install_folders.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter_test/flutter_test.dart';

InstalledPlugin load(String name) => InstalledPlugin.parse(
  File('../../plugins/$name/plugin.json').readAsStringSync(),
);

void main() {
  late Directory home;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('cineisle-plugin-');
  });
  tearDown(() async {
    await home.delete(recursive: true);
  });
  test('ordinary application build declares no bundled catalog, plugin, samples or content artwork', () async {
    final app = await File('pubspec.yaml').readAsString();
    final ui = await File('../../packages/ui/pubspec.yaml').readAsString();
    for (final asset in [
      'sources.json',
      'open_catalogs.json',
      'sample.json',
      'art.webp',
    ]) {
      expect(app, isNot(contains(asset)));
      expect(ui, isNot(contains(asset)));
    }
  });
  test(
    'Windows paths are tied to the executable, never the current directory',
    () {
      final data = Directory('${home.path}/appdata');
      final path = InstallFolders.resolve(
        data,
        windows: true,
        executable: '${home.path}/映屿 播放器/cineisle.exe',
      );
      expect(
        path.downloads.uri.pathSegments.where((s) => s.isNotEmpty).last,
        'download',
      );
      expect(
        path.plugins.uri.pathSegments.where((s) => s.isNotEmpty).last,
        'plugins',
      );
      expect(
        path.downloads.parent.uri.pathSegments,
        Directory('${home.path}/映屿 播放器').uri.pathSegments,
      );
      expect(
        path.downloads.parent.uri.pathSegments,
        path.plugins.parent.uri.pathSegments,
      );
      expect(
        InstallFolders.resolve(
          data,
          windows: false,
        ).downloads.parent.absolute.uri,
        data.absolute.uri,
      );
    },
  );
  test('empty folder, install, new process scan, disable and re-install use only the plugin file', () async {
    final root = InstallFolders(home).plugins;
    final first = PluginFolder(root);
    expect(await first.scan(), isEmpty);
    final p = load('yhdmtv');
    await first.add(p);
    expect(first.files, hasLength(1));
    final fresh = PluginFolder(root);
    final entries = await fresh.scan();
    expect(entries.single.manifest.id, p.manifest.id);
    expect(entries.single.rules!.values, p.rules!.values);
    await expectLater(fresh.add(p), throwsA(isA<SourceException>()));
    await fresh.detach(p.manifest.id);
    expect(await first.scan(), isEmpty);
    expect(root.listSync().single.path, endsWith('.disabled'));
    await first.add(p);
    expect(await fresh.scan(), hasLength(1));
  });
  test('untrusted fields, invalid files and duplicate IDs never replace a valid installed plugin', () async {
    final root = await InstallFolders(home).plugins.create();
    final catalog = PluginFolder(root);
    final p = load('dm27');
    await File('${root.path}/01.json').writeAsString(jsonEncode(p.toJson()));
    await File('${root.path}/02.json').writeAsString(jsonEncode(p.toJson()));
    await File('${root.path}/03.json').writeAsString('not json');
    await File('${root.path}/04.json').writeAsString('x' * (256 * 1024 + 1));
    final raw = jsonDecode(jsonEncode(p.toJson()));
    raw['rules']['script'] = 'untrusted';
    await File('${root.path}/05.json').writeAsString(jsonEncode(raw));
    expect((await catalog.scan()).single.manifest.name, '27 动漫');
    expect(catalog.files.values.single.path, endsWith('01.json'));
    expect(catalog.rejected, hasLength(4));
  });
  test(
    'plugin source and route change without any application-side domain table',
    () async {
      final template = load('dm27');
      final raw = jsonDecode(jsonEncode(template.toJson()));
      final m = raw['manifest'];
      m['name'] = 'Catalog from file';
      m['id'] = 'org.example.independent';
      m['baseUrl'] = 'https://library.example.org/';
      final plugin = InstalledPlugin.fromJson(raw);
      final reader = WebSourceProvider(
        manifest: plugin.manifest,
        rules: plugin.rules!,
        readPage: (request) async {
          expect(request.url.host, 'library.example.org');
          expect(request.url.pathSegments.last, '有空格 &字.html');
          expect(request.script, contains('library.example.org'));
          expect(request.script, isNot(contains('www.27dm.com')));
          return {
            'ok': true,
            'data': {'items': [], 'page': 1, 'hasMore': false},
          };
        },
      );
      await reader.search('有空格 &字');
      await expectLater(
        reader.search('../file'),
        throwsA(isA<SourceException>()),
      );
    },
  );
  test('segment port grants accept rotating public media hosts without widening navigation', () {
    final yh = load('yhdmtv');
    expect(yh.rules!.segmentOrigins, hasLength(1));
    final changed = jsonDecode(jsonEncode(yh.toJson()));
    changed['rules']['segmentOrigins'] = ['https://rotating.example.org:65'];
    final parsed = InstalledPlugin.fromJson(changed);
    expect(
      parsed.rules!.segmentOrigins.single,
      'https://rotating.example.org:65',
    );
    expect(
      parsed.manifest.allowsNavigation(
        Uri.parse('https://rotating.example.org/watch'),
      ),
      isFalse,
    );
    expect(load('mutedm').rules!.autoSearch, isFalse);
    for (final val in [
      'http://hnts.ymuuy.com:65',
      'https://unknown.local:65',
      'https://192.168.0.1:65',
      'https://hnts.ymuuy.com:3306',
      'https://hnts.ymuuy.com:65/login',
      'https://user@hnts.ymuuy.com:65',
    ]) {
      final item = jsonDecode(jsonEncode(yh.toJson()));
      item['rules']['segmentOrigins'] = [val];
      expect(
        () => InstalledPlugin.fromJson(item),
        throwsA(isA<SourceException>()),
      );
    }
  });
}
