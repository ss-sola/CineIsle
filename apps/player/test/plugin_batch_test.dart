import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cineisle/src/controller.dart';
import 'package:cineisle/src/plugin_batch.dart';
import 'package:cineisle/src/source_import.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Uint8List plugin(String name) =>
    File('../../plugins/$name/plugin.json').readAsBytesSync();
Uint8List bundle(Map<String, Uint8List> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.addFile(ArchiveFile.bytes(e.key, e.value));
  }
  return ZipEncoder().encodeBytes(a);
}

InstalledPlugin http(String id) => InstalledPlugin.fromJson(
  SourceManifest(
    id: 'org.example.$id',
    name: '演示$id',
    version: '1.0.0',
    type: 'http',
    baseUrl: Uri.parse('https://api.example.org/'),
  ).toJson(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final zipped = bundle({
    'plugins/first.json': plugin('dm27'),
    'plugins/second.json': plugin('fcdm'),
  });
  test('ZIP and JSON use one validation pipeline, skip installed, duplicate, invalid and non-JSON entries', () {
    final a = InstalledPlugin.parse(utf8.decode(plugin('fcdm')));
    final first = PluginBatch.review(
      [
        ('sources.zip', zipped),
        ('another.json', plugin('dm27')),
        ('broken.json', Uint8List.fromList([1, 2, 3])),
        (
          'pack.zip',
          bundle({'note.txt': Uint8List(8), 'extra.json': plugin('yhdmtv')}),
        ),
      ],
      {a.manifest.id},
    );
    expect(first.candidates.map((p) => p.manifest.id), [
      'com.dm27.web',
      'cc.yhdmtv.web',
    ]);
    expect(first.invalid, 1);
    expect(first.existing, 1);
    expect(first.duplicates, 1);
    expect(first.ignored, 1);
  });
  test('reads multiple selected files in an isolated decoder', () async {
    final b = await PluginBatch.read([
      XFile.fromData(zipped, name: 'plugins.zip'),
      XFile.fromData(plugin('yhdmtv'), name: 'single.json'),
    ], {});
    expect(b.candidates.length, 3);
  });
  test(
    'conflicts do not select a different definition for the same source ID',
    () {
      final original = plugin('dm27');
      final changed = jsonDecode(utf8.decode(original));
      changed['manifest']['name'] = '另一个版本';
      final b = PluginBatch.review([
        ('a.json', original),
        ('b.json', utf8.encode(jsonEncode(changed))),
      ], {});
      expect(b.duplicates, 2);
      expect(b.candidates, isEmpty);
    },
  );
  test('truncated, oversized, malformed and unsafe paths are refused before offering candidates', () {
    for (final bytes in [
      Uint8List(15),
      Uint8List.sublistView(zipped, 0, zipped.length - 8),
      bundle({'plugins/../untrusted.json': plugin('dm27')}),
      bundle({'plugins/huge.json': Uint8List(PluginBatch.maxFile + 1)}),
      bundle({for (int i = 0; i < 65; i++) '$i.json': plugin('dm27')}),
    ]) {
      expect(
        () => PluginBatch.review([('a.zip', bytes)], {}),
        throwsFormatException,
      );
    }
  });
  test(
    'local manifests and ZIP install offline until explicit first use',
    () async {
      final dir = await Directory.systemTemp.createTemp('cine_install_local_');
      final app = await AppController.open(dir, installationDirectory: dir);
      int clients = 0;
      try {
        await HttpOverrides.runZoned(
          () async {
            final parsed = PluginBatch.review([('sources.zip', zipped)], {});
            expect(parsed.candidates, hasLength(2));
            await app.installBatch([...parsed.candidates, http('offline')]);
            expect(app.sources, hasLength(3));
            expect(app.sources.every((s) => s.enabled), true);
            final disk = await app.pluginFolder.scan();
            expect(disk, hasLength(3));
            for (final source in disk) {
              expect(source.manifest.supportsPlayback, isTrue);
              expect(
                source.manifest.toJson().containsKey('permissions'),
                isFalse,
              );
            }
            expect(clients, 0);
            final result = await app.registry
                .search('用户首次搜索', sourceIds: ['org.example.offline'])
                .first;
            expect(result.error, isNotNull);
            expect(clients, greaterThan(0));
            expect(app.sources, hasLength(3));
            expect(app.history, isEmpty);
            expect(app.queue.items, isEmpty);
          },
          createHttpClient: (securityContext) {
            clients++;
            throw const SocketException('simulated offline');
          },
        );
      } finally {
        await app.close();
        await dir.delete(recursive: true);
      }
    },
  );

  test('required search, detail and playback rules cannot be bypassed by a capability string', () {
    for (final edit in <void Function(Map<String, dynamic>)>[
      (data) => data['manifest']['capabilities'] = ['search', 'detail'],
      (data) => data['manifest']['capabilities'] = ['detail', 'play'],
      (data) => data['manifest'].remove('search'),
      (data) => data['manifest'].remove('play'),
      (data) => data['manifest']['play'] = {'prefix': '/p/', 'kind': 'page'},
      (data) => data['rules'].remove('card'),
      (data) => data['rules'].remove('episodePath'),
      (data) => data['rules']['episodePath'] = '/play/static.html',
      (data) => data['manifest']['permissions'] = {
        'navigate': ['www.yhdmtv.cc'],
        'images': [],
        'media': [],
      },
    ]) {
      final data =
          jsonDecode(utf8.decode(plugin('yhdmtv'))) as Map<String, dynamic>;
      edit(data);
      final result = PluginBatch.review([
        ('bad.json', utf8.encode(jsonEncode(data))),
      ], {});
      expect(result.candidates, isEmpty);
      expect(result.invalid, 1);
    }
  });

  test('host installs all selected entries and recovers untouched files on failure', () async {
    final dir = Directory.systemTemp.createTempSync('cine_batch_');
    final db = CineStore.memory();
    final app = AppController(
      db: db,
      directory: dir,
      registry: SourceRegistry(),
      webProfiles: {},
    );
    await app.initialize(monitorNetwork: false);
    try {
      final a = http('one'), b = http('two'), c = http('three');
      await app.installBatch([a, b]);
      expect(app.sources.length, 2);
      final files = app.pluginFolder;
      expect((await files.scan()).length, 2);
      await expectLater(
        app.installBatch([c, a]),
        throwsA(isA<SourceException>()),
      );
      expect(files.files.containsKey(c.manifest.id), false);
      final conflict = File('${files.root.path}/org.example.four.json');
      await conflict.writeAsString('untouched');
      await expectLater(
        app.installBatch([c, http('four')]),
        throwsA(isA<SourceException>()),
      );
      expect(app.sources.length, 2);
      expect(files.files.containsKey(c.manifest.id), false);
      expect(await db.setting('origin:${c.manifest.id}'), isNull);
      expect(await conflict.readAsString(), 'untouched');
    } finally {
      app.dispose();
      await dir.delete(recursive: true);
    }
  });
  final package = Platform.environment['CINEISLE_QA_PLUGIN_ZIP'];
  if (package != null) {
    test(
      'release ZIP is a complete set of validated plugin JSON files',
      () async {
        final p = await PluginBatch.read([XFile(package)], {});
        final expected =
            (jsonDecode(
              File('../../plugins/distribution.json').readAsStringSync(),
            ) as List).map(
              (name) =>
                  InstalledPlugin.parse(utf8.decode(plugin(name))).manifest.id,
            );
        expect(p.candidates.map((c) => c.manifest.id), expected);
        expect(p.skipped, 0);
        expect(p.candidates.every((p) => p.manifest.supportsPlayback), isTrue);
        expect(
          p.candidates.every(
            (p) => !p.manifest.toJson().containsKey('permissions'),
          ),
          isTrue,
        );
      },
    );
  }
  for (final size in [
    const Size(320, 568),
    const Size(640, 440),
    const Size(1280, 720),
  ]) {
    testWidgets(
      'confirm and deselect files before returning from import $size',
      (t) async {
        t.view.physicalSize = size;
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        List<InstalledPlugin>? result;
        await t.pumpWidget(
          MaterialApp(
            theme: cineIsleTheme(),
            home: Scaffold(
              body: Builder(
                builder: (context) => FilledButton(
                  key: const Key('open'),
                  onPressed: () async {
                    result = await showDialog<List<InstalledPlugin>>(
                      context: context,
                      builder: (_) => ImportSources(
                        installed: {},
                        pickFiles: () async => [
                          XFile.fromData(zipped, name: 'plugins.zip'),
                        ],
                      ),
                    );
                  },
                  child: const Text('添加'),
                ),
              ),
            ),
          ),
        );
        Future<void> press(String id) async {
          final f = find.byKey(Key(id));
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
        }

        await press('open');
        await t.runAsync(() async {
          final b = t.widget<FilledButton>(
            find.byKey(const Key('plugin-files')),
          );
          b.onPressed!();
          for (var i = 0; i < 20; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 50));
            await t.pump();
            if (find.byKey(const Key('plugin-count')).evaluate().isNotEmpty)
              break;
          }
        });
        await t.pumpAndSettle();
        expect(find.text('已选 2 / 2'), findsOneWidget);
        expect(find.text('选择片源'), findsOneWidget);
        expect(find.textContaining('权限'), findsNothing);
        expect(find.textContaining('安装时不试播'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        await press('choose-plugin-com.dm27.web');
        expect(find.text('已选 1 / 2'), findsOneWidget);
        await press('install-plugins');
        expect(result!.single.manifest.id, 'top.fcdmcb.web');
        expect(t.takeException(), isNull);
      },
    );
  }
}
