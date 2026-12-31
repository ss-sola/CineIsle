import 'fixture_sources.dart';

import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/controller.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

SourceManifest manifest(String id) => SourceManifest(
  id: 'org.example.$id',
  name: 'Test $id',
  version: '1.0.0',
  type: 'http',
  baseUrl: Uri.parse('https://api.example.org/v1/'),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('logging and Wi-Fi opt-out survive closing and reopening the local database', () async {
    final dir = await Directory.systemTemp.createTemp('cine-offline-log-');
    addTearDown(() => dir.delete(recursive: true));
    Future<AppController> open() =>
        AppController.open(dir, installationDirectory: dir);
    final first = await open();
    expect(first.autoResumeWifi, isTrue);
    first.setNetworkForTest([ConnectivityResult.wifi]);
    first.setAutoResumeWifi(false);
    first.activityLog.add(
      ActivityKind.stored,
      reason: 'OFFLINE_CACHE_UNSPECIFIED',
    );
    first.activityLog.setEnabled(false);
    await first.close();
    final next = await open();
    expect(next.autoResumeWifi, isFalse);
    expect(next.activityLog.enabled, isFalse);
    expect(
      next.activityLog.entries.any((e) => e.kind == ActivityKind.wifi),
      isTrue,
    );
    expect(next.activityLog.entries.first.reason, 'OFFLINE_CACHE_UNSPECIFIED');
    next.activityLog.clear();
    await next.close();
    final last = await open();
    expect(last.activityLog.entries, isEmpty);
    await last.close();
  });

  test(
    'preferences survive restart, including opt-out and last audible volume',
    () async {
      final dir = await Directory.systemTemp.createTemp('cine-settings-');
      addTearDown(() => dir.delete(recursive: true));
      Future<AppController> open() =>
          AppController.open(dir, installationDirectory: dir);
      final app = await open();
      try {
        expect(app.sources, isEmpty);
        expect(app.playbackPreferences.autoNext, isTrue);
        expect(app.playbackPreferences.skipAds, isTrue);
        expect(app.playbackPreferences.pauseOnHeadphoneLoss, isTrue);
        expect(
          app.probeParallelism,
          Platform.isAndroid || Platform.isIOS ? 2 : 3,
        );
        app.setProbeParallelism(4);
        app.setProbeParallelism(40);
        expect(app.probeParallelism, 4);
        for (final gain in [.8, .45, .37]) {
          app.updatePlaybackPreferences(
            PlaybackPreferences(
              gain: gain,
              rate: 1.5,
              autoNext: false,
              skipAds: false,
              pauseOnHeadphoneLoss: false,
              muted: true,
            ),
          );
        }
        if (app.supportsLocalProxy) {
          await app.setProxyEnabled(true);
          expect(app.proxyEnabled, isTrue);
        }
      } finally {
        await app.close();
      }
      final restored = await open();
      try {
        expect(restored.probeParallelism, 4);
        final prefs = restored.playbackPreferences;
        expect(prefs.output, 0);
        expect(prefs.copyWith(muted: false).output, .37);
        expect(prefs.autoNext, isFalse);
        expect(prefs.skipAds, isFalse);
        expect(prefs.pauseOnHeadphoneLoss, isFalse);
        expect(prefs.rate, 1.5);
        if (restored.supportsLocalProxy) expect(restored.proxyEnabled, isTrue);
        if (Platform.isWindows) {
          expect(restored.canRestoreProxyDetection, isTrue);
          await restored.restoreProxyDetection();
          expect(restored.proxyEnabled, isFalse);
          expect(await restored.db.setting('localProxy'), isNull);
        }
        restored.updatePlaybackPreferences(const PlaybackPreferences());
      } finally {
        await restored.close();
      }
      final reset = await open();
      try {
        expect(
          reset.playbackPreferences.toJson(),
          const PlaybackPreferences().toJson(),
        );
        expect(reset.canRestoreProxyDetection, isFalse);
        expect(reset.probeParallelism, 4);
      } finally {
        await reset.close();
      }
    },
  );
  test('damaged preferences recover locally without enabling a source or replacing its pinned origin', () async {
    final dir = await Directory.systemTemp.createTemp('cine-restart-');
    addTearDown(() => dir.delete(recursive: true));
    final folder = await Directory('${dir.path}/plugins').create();
    final one = manifest('one'), two = manifest('two');
    for (final m in [one, two]) {
      await File('${folder.path}/${m.id}.json')
          .writeAsString(jsonEncode(m.toJson()));
    }
    final db = CineStore.open(File('${dir.path}/cineisle.sqlite'));
    await db.ready();
    await db.setSetting('origin:${one.id}', one.baseUrl.toString());
    for (final key in [
      'disabled',
      'line-tests-v1',
      'playback-controls-v1',
      'localProxy',
      'recent-web-index-v1',
      'origin:${two.id}',
    ]) {
      await db.customStatement('INSERT INTO settings(id,data) VALUES (?,?)', [
        key,
        '{',
      ]);
    }
    await db.close();
    final app = await AppController.open(dir, installationDirectory: dir);
    try {
      expect(app.sources.single.id, one.id);
      expect(app.sources.single.enabled, isFalse);
      expect(app.invalidPluginCount, 1);
      expect(app.history, isEmpty);
      await expectLater(
        app.db.setting('origin:${two.id}'),
        throwsFormatException,
      );
      await app.setSourceEnabled(one.id, true);
    } finally {
      await app.close();
    }
    final again = await AppController.open(dir, installationDirectory: dir);
    try {
      expect(again.sources.single.enabled, isTrue);
      expect(again.invalidPluginCount, 1);
    } finally {
      await again.close();
    }
  });
  test(
    'three real catalog fixtures stay separate and cannot download by default',
    () async {
      final dir = Directory.systemTemp.createTempSync('isle-app-');
      final app = await AppController.open(
        dir,
        preview: true,
        fixtures: fixtureSources(),
      );
      try {
        final groups = await app.search('葬送的芙莉莲').toList();
        expect(groups.length, 3);
        expect(groups.every((g) => g.items.length == 1), isTrue);
        expect(app.sources.any((s) => s.allowsDownload), isFalse);
        int count = 0;
        for (final group in groups) {
          final item = group.items.single;
          final detail = await app.detail(item);
          count += detail.lines.fold<int>(
            0,
            (sum, l) => sum + l.episodes.length,
          );
          expect(app.speedLabel(group.sourceId), isNull);
          await app.setFavorite(item, true);
        }
        expect(count, 112);
        expect(app.favorites.length, 3);
        final id = groups.first.sourceId;
        await app.setSourceEnabled(id, false);
        expect((await app.search('芙莉莲').toList()).length, 2);
        expect(app.favorites.length, 3);
        expect(app.history, isEmpty);
      } finally {
        app.dispose();
        await dir.delete(recursive: true);
      }
    },
  );

  test(
    'batch disable persists only the selected sources and keeps files',
    () async {
      final dir = await Directory.systemTemp.createTemp('cine-source-speed-');
      addTearDown(() => dir.delete(recursive: true));
      Future<AppController> open() =>
          AppController.open(dir, installationDirectory: dir);
      final app = await open();
      final fast = manifest('fast'),
          one = manifest('slow-one'),
          two = manifest('slow-two');
      try {
        for (final source in [fast, one, two]) {
          await app.importManifest(source);
        }
        await expectLater(
          app.setSourcesEnabled([fast.id, 'removed'], false),
          throwsA(isA<SourceException>()),
        );
        await app.setSourcesEnabled([one.id, two.id], false);
        expect(app.sources.where((s) => s.enabled).single.id, fast.id);
      } finally {
        await app.close();
      }
      final restored = await open();
      try {
        expect(restored.sources, hasLength(3));
        expect(
          restored.sources.where((s) => !s.enabled).map((s) => s.id),
          unorderedEquals([one.id, two.id]),
        );
        await restored.setSourceEnabled(two.id, true);
        expect(restored.sources.where((s) => !s.enabled).single.id, one.id);
      } finally {
        await restored.close();
      }
    },
  );
  test(
    'install only structured HTTP, disable, remove, reimport origin boundary',
    () async {
      final dir = Directory.systemTemp.createTempSync('isle-host-');
      final app = AppController(
        db: CineStore.memory(),
        directory: dir,
        registry: SourceRegistry(),
        webProfiles: {},
      );
      await app.initialize(monitorNetwork: false);
      try {
        final m = manifest('source');
        await app.importManifest(m);
        expect(app.sources.single.enabled, isTrue);
        await expectLater(
          app.importManifest(m),
          throwsA(isA<SourceException>()),
        );
        await app.setSourceEnabled(m.id, false);
        expect(app.sources.single.enabled, isFalse);
        await app.removeSource(m.id);
        expect(app.sources, isEmpty);
        await expectLater(
          app.importManifest(
            SourceManifest.fromJson({
              ...m.toJson(),
              'baseUrl': 'https://api.example.org/another/',
            }),
          ),
          throwsA(isA<SourceException>()),
        );
        await app.importManifest(m);
        expect(app.sources.single.id, m.id);
      } finally {
        app.dispose();
        await dir.delete(recursive: true);
      }
    },
  );
  test(
    'search returns independent errors and never caches a playback URI',
    () async {
      final dir = Directory.systemTemp.createTempSync('isle-provider-');
      final good = manifest('alpha'), bad = manifest('beta');
      final app = AppController(
        db: CineStore.memory(),
        directory: dir,
        webProfiles: {},
        registry: SourceRegistry(
          providers: [
            HttpSourceProvider(
              manifest: good,
              post: (url, payload) async => {
                'items': [
                  {'id': '1', 'title': 'Alpha'},
                ],
                'page': 1,
                'hasMore': false,
              },
            ),
            HttpSourceProvider(
              manifest: bad,
              post: (url, payload) async =>
                  throw const SourceException('UNAVAILABLE'),
            ),
          ],
        ),
      );
      await app.initialize(monitorNetwork: false);
      try {
        final events = await app.search('demo').toList();
        final result = events
            .singleWhere((e) => e.sourceId == good.id)
            .items
            .single;
        expect(result.title, 'Alpha');
        expect(
          events.singleWhere((e) => e.sourceId == bad.id).errorCode,
          'UNAVAILABLE',
        );
        await app.setFavorite(
          UiVideo(
            sourceId: good.id,
            videoId: '1',
            title: 'Alpha',
            cover: Uri.parse('https://api.example.org/a?token=private'),
          ),
          true,
        );
        expect(app.favorites.single.cover, isNull);
      } finally {
        app.dispose();
        await dir.delete(recursive: true);
      }
    },
  );
}
