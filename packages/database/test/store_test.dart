import 'dart:io';

import 'package:cineisle_database/cineisle_database.dart';
import 'package:test/test.dart';

void main() {
  const a = LibraryTitle(
    sourceId: 'a',
    sourceName: 'Alpha',
    videoId: 'v',
    title: 'Title',
    cover: 'https://example.org/a.jpg?secret=removed',
  );
  const b = LibraryTitle(
    sourceId: 'b',
    sourceName: 'Beta',
    videoId: 'v',
    title: 'Title',
  );
  WatchPoint wp(
    LibraryTitle title,
    String ep,
    int t, {
    bool completed = false,
  }) =>
      WatchPoint(
        video: title,
        lineId: 'main',
        episodeId: ep,
        episodeLabel: ep,
        positionMs: t,
        durationMs: 1500,
        updatedAt: t,
        completed: completed,
      );
  test('a malformed snapshot does not hide older valid rows or overwrite them',
      () async {
    final db = CineStore.memory();
    await db.ready();
    addTearDown(db.close);
    await db.savePoint(wp(a, '1', 10));
    await db.setFavorite(a, true);
    await db.saveDownload('a', {'id': 'a', 'created': 1, 'bytes': 12});
    await db.recordSpeed(
        'a', DateTime.now().millisecondsSinceEpoch, {'firstFrameMs': 700});
    for (final data in ['{', '[]', 'null']) {
      await db.customStatement(
          'INSERT INTO progress VALUES (?,?,?,?)', [data, a.key, data, 100]);
      await db.customStatement(
          'INSERT INTO favorites VALUES (?,?,?)', [data, data, 100]);
      await db.customStatement(
          'INSERT INTO speed VALUES (?,?,?)', [data, data, 100]);
      await db.customStatement(
          'INSERT INTO downloads VALUES (?,?,?)', [data, data, 100]);
    }
    await db.customStatement('INSERT INTO downloads VALUES (?,?,?)',
        ['mismatch', '{"id":"a","bytes":100}', 101]);
    await db.customStatement('INSERT INTO progress VALUES (?,?,?,?)',
        ['["a","v","main","2"]', a.key, '{"video":1}', 999]);
    expect(await db.point('a', 'v', 'main', '2'), isNull);
    expect((await db.history()).single.episodeId, '1');
    expect((await db.favorites()).single.key, a.key);
    expect((await db.speedSamples()).single['firstFrameMs'], 700);
    final rows = await db.downloads();
    expect(rows.first['bytes'], 12);
    expect(rows.where((r) => r.isEmpty), hasLength(4));
    expect(
        await db.customSelect('SELECT id FROM progress').get(), hasLength(5));
  });
  test(
      'completed progress carries a validated next hint without marking it watched',
      () async {
    final db = CineStore.memory();
    await db.ready();
    try {
      const saved = WatchPoint(
          video: a,
          lineId: 'l',
          episodeId: '123',
          episodeLabel: '第 1 集',
          positionMs: 1500,
          durationMs: 1500,
          updatedAt: 100,
          completed: true,
          next: (id: 'x2', title: '第02集', number: 2));
      await db.savePoint(saved);
      final read = (await db.history()).single;
      expect(read.episodeId, '123');
      expect(read.completed, isTrue);
      expect(read.next, saved.next);
      expect(await db.point('a', 'v', 'l', 'x2'), isNull);
      expect(WatchPoint.fromJson(saved.toJson()..remove('next')).next, isNull);
      expect(WatchPoint.fromJson(saved.toJson()..['completed'] = false).next,
          isNull);
      final invalid = WatchPoint.fromJson(saved.toJson()
        ..['next'] = {
          'id': 'https://example.org/file.mp4?token=secret',
          'title': '第02集',
          'number': 2
        });
      await expectLater(db.savePoint(invalid), throwsArgumentError);
    } finally {
      await db.close();
    }
  });
  test(
    'offline restart, opaque keys, latest per title, favourites independent',
    () async {
      final cache = Directory.systemTemp.createTempSync('isle-store-');
      final file = File('${cache.path}/library.db');
      var db = CineStore.open(file);
      await db.ready();
      await db.savePoint(wp(a, '3', 30));
      await db.savePoint(wp(a, '3', 10));
      await db.savePoint(wp(a, '4', 50, completed: true));
      await db.savePoint(wp(b, '3', 40));
      await db.setFavorite(a, true);
      await db.setSetting('enabled', ['a', 'b']);
      await db.close();
      db = CineStore.open(file);
      try {
        expect(await db.setting('enabled'), ['a', 'b']);
        expect((await db.history()).length, 2);
        expect((await db.history()).first.resumeMs, 0);
        expect((await db.history(latestPerVideo: false)).length, 3);
        expect((await db.point('a', 'v', 'main', '3'))!.resumeMs, 30);
        expect((await db.favorites()).single.cover, isNull);
        await db.removeHistory('a', 'v');
        expect((await db.history()).single.video.sourceId, 'b');
        await db.clearHistory();
        expect(await db.history(), isEmpty);
        expect((await db.favorites()).length, 1);
      } finally {
        await db.close();
        await cache.delete(recursive: true);
      }
    },
  );
  test(
    'download checkpoints and speed samples must not retain links',
    () async {
      final db = CineStore.memory();
      addTearDown(db.close);
      await expectLater(
        db.saveDownload('a', {'id': 'a', 'url': 'https://example.org/secret'}),
        throwsArgumentError,
      );
      await expectLater(
        db.recordSpeed('a', 1, {'cookie': 'secret'}),
        throwsArgumentError,
      );
      await db.saveDownload('a', {'id': 'a', 'created': 1, 'bytes': 8});
      await db.saveDownload('a', {'id': 'a', 'created': 1, 'bytes': 12});
      expect((await db.downloads()).single['bytes'], 12);
      await db.deleteDownload('a');
      expect(await db.downloads(), isEmpty);
    },
  );

  test('no playback link may hitch a ride on an identifier', () async {
    final db = CineStore.memory();
    addTearDown(db.close);
    const marker = 'https://cdn.example.org/video.mp4?token=test';
    for (final id in [
      marker,
      Uri.encodeComponent(marker),
      'blob:https://cdn.example.org/some-id'
    ]) {
      await expectLater(db.savePoint(wp(a, id, 30)), throwsArgumentError);
      await expectLater(
          db.saveDownload(
              'local', {'id': 'local', 'created': 1, 'episodeId': id}),
          throwsArgumentError);
    }
    expect(await db.history(), isEmpty);
    expect(await db.downloads(), isEmpty);
    await db.savePoint(wp(a, '3959/153', 30));
    expect((await db.history()).single.episodeId, '3959/153');
  });
}
