import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:sqlite3/open.dart' as driver;

/// A history snapshot deliberately excludes stream URLs, query strings and
/// credentials. Its identity includes all four source-scoped identifiers.
class LibraryTitle {
  final String sourceId, videoId, title, sourceName;
  final int? episodeCount;
  final String? cover;
  const LibraryTitle({
    required this.sourceId,
    required this.videoId,
    required this.title,
    required this.sourceName,
    this.episodeCount,
    this.cover,
  });

  String get key => jsonEncode([sourceId, videoId]);
  static String? safeCover(String? raw) {
    final u = raw == null ? null : Uri.tryParse(raw);
    if (u == null ||
        u.scheme != 'https' ||
        u.host.isEmpty ||
        u.userInfo.isNotEmpty ||
        u.hasQuery ||
        u.hasFragment ||
        u.port != 443) {
      return null;
    }
    return u.toString();
  }

  Map<String, Object?> toJson() => {
        'sourceId': sourceId,
        'videoId': videoId,
        'title': title,
        'sourceName': sourceName,
        'episodeCount': episodeCount,
        'cover': safeCover(cover),
      };
  factory LibraryTitle.fromJson(Map<String, dynamic> j) => LibraryTitle(
        sourceId: j['sourceId'] as String,
        videoId: j['videoId'] as String,
        title: j['title'] as String,
        sourceName: j['sourceName'] as String,
        episodeCount: j['episodeCount'] as int?,
        cover: safeCover(j['cover'] as String?),
      );
}

class WatchPoint {
  final LibraryTitle video;
  final String lineId, episodeId, episodeLabel;
  final ({String id, String title, int number})? next;
  static ({String id, String title, int number})? _next(
      Map<String, dynamic> data) {
    final raw = data['next'];
    if (data['completed'] != true || raw is! Map) return null;
    final id = raw['id'], label = raw['title'], n = raw['number'];
    if (id is! String ||
        id.isEmpty ||
        id == data['episodeId'] ||
        label is! String ||
        label.isEmpty ||
        n is! int ||
        n <= 0) return null;
    return (id: id, title: label, number: n);
  }

  final int positionMs, durationMs, updatedAt;
  final bool completed;
  const WatchPoint({
    required this.video,
    required this.lineId,
    required this.episodeId,
    required this.episodeLabel,
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.completed = false,
    this.next,
  });
  String get key =>
      jsonEncode([video.sourceId, video.videoId, lineId, episodeId]);
  int get resumeMs => completed || (durationMs > 0 && positionMs >= durationMs)
      ? 0
      : positionMs;
  Map<String, Object?> toJson() => {
        'video': video.toJson(),
        'lineId': lineId,
        'episodeId': episodeId,
        'episodeLabel': episodeLabel,
        'positionMs': positionMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt,
        'completed': completed,
        if (completed && next != null)
          'next': {
            'id': next!.id,
            'title': next!.title,
            'number': next!.number
          },
      };
  factory WatchPoint.fromJson(Map<String, dynamic> j) => WatchPoint(
        video: LibraryTitle.fromJson(j['video'] as Map<String, dynamic>),
        lineId: j['lineId'] as String,
        episodeId: j['episodeId'] as String,
        episodeLabel: j['episodeLabel'] as String,
        positionMs: j['positionMs'] as int,
        durationMs: j['durationMs'] as int,
        updatedAt: j['updatedAt'] as int,
        completed: j['completed'] as bool,
        next: _next(j),
      );
}

/// Small explicit SQL schema. Keeping indexes and migrations in one file
/// avoids requiring a generator to run before the first desktop build.
class CineStore extends GeneratedDatabase {
  CineStore._(QueryExecutor executor) : super(executor);
  factory CineStore.memory() {
    _configure();
    return CineStore._(NativeDatabase.memory());
  }
  static void _configure() {
    if (Platform.isWindows) {
      driver.open.overrideFor(
        driver.OperatingSystem.windows,
        () => DynamicLibrary.open('winsqlite3.dll'),
      );
    }
  }

  factory CineStore.open(File file) {
    _configure();
    return CineStore._(
      NativeDatabase(
        file,
        setup: (db) {
          db.execute('PRAGMA journal_mode=WAL');
          db.execute('PRAGMA busy_timeout=3000');
        },
      ),
    );
  }
  @override
  int get schemaVersion => 1;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await customStatement(
            'CREATE TABLE favorites (id TEXT PRIMARY KEY, data TEXT NOT NULL, added INTEGER NOT NULL)',
          );
          await customStatement(
            'CREATE TABLE progress (id TEXT PRIMARY KEY, video_key TEXT NOT NULL, data TEXT NOT NULL, updated INTEGER NOT NULL)',
          );
          await customStatement(
            'CREATE INDEX latest_episode ON progress(video_key,updated DESC)',
          );
          await customStatement(
            'CREATE TABLE settings (id TEXT PRIMARY KEY, data TEXT NOT NULL)',
          );
          await customStatement(
            'CREATE TABLE downloads (id TEXT PRIMARY KEY, data TEXT NOT NULL, created INTEGER NOT NULL)',
          );
          await customStatement(
            'CREATE TABLE speed (id TEXT PRIMARY KEY, data TEXT NOT NULL, measured INTEGER NOT NULL)',
          );
          await customStatement(
              'CREATE INDEX speed_age ON speed(measured DESC)');
        },
      );

  Future<void> ready() async {
    await customSelect('SELECT 1').getSingle();
  }

  Future<List<LibraryTitle>> favorites() async => [
        for (final r in await customSelect(
          'SELECT data FROM favorites ORDER BY added DESC,rowid DESC',
        ).get())
          if (_readRow(r, LibraryTitle.fromJson) case final title?) title,
      ];
  static void _durable(Iterable<Object?> values) {
    final link = RegExp(
        r'(?:https?:|blob:|file:|data:|^//|(?:[?&]|^)(?:signature|x-amz-signature|auth|token)=)',
        caseSensitive: false);
    for (final raw in values.whereType<String>()) {
      var value = raw.trim();
      for (int pass = 0; pass < 3; pass++) {
        if (link.hasMatch(value))
          throw ArgumentError('Session-only field cannot be persisted');
        if (!value.contains('%')) break;
        try {
          value = Uri.decodeComponent(value);
        } on FormatException {
          break;
        } on ArgumentError {
          break;
        }
      }
    }
  }

  Future<void> setFavorite(LibraryTitle t, bool enabled) async {
    _durable([t.sourceId, t.videoId, t.title, t.sourceName]);
    if (enabled) {
      await customStatement(
        'INSERT OR REPLACE INTO favorites(id,data,added) VALUES(?,?,?)',
        [t.key, jsonEncode(t.toJson()), DateTime.now().millisecondsSinceEpoch],
      );
    } else {
      await customStatement('DELETE FROM favorites WHERE id=?', [t.key]);
    }
  }

  Future<void> savePoint(WatchPoint p) async {
    _durable([
      p.video.sourceId,
      p.video.videoId,
      p.video.title,
      p.video.sourceName,
      p.lineId,
      p.episodeId,
      p.episodeLabel,
      if (p.next != null) ...[p.next!.id, p.next!.title],
    ]);
    if (p.positionMs < 0 ||
        p.durationMs < 0 ||
        p.updatedAt < 0 ||
        p.episodeId.isEmpty ||
        p.lineId.isEmpty) throw ArgumentError('Invalid watch point');
    await customStatement(
      '''
      INSERT INTO progress(id, video_key, data, updated) VALUES(?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET data=excluded.data,updated=excluded.updated
      WHERE excluded.updated>=progress.updated
      ''',
      [p.key, p.video.key, jsonEncode(p.toJson()), p.updatedAt],
    );
  }

  Future<List<WatchPoint>> history({bool latestPerVideo = true}) async {
    final rows = await customSelect(
      'SELECT data FROM progress ORDER BY updated DESC,rowid DESC',
    ).get();
    final keys = <String>{};
    return rows
        .map((r) => _readRow(r, WatchPoint.fromJson))
        .whereType<WatchPoint>()
        .where((p) => !latestPerVideo || keys.add(p.video.key))
        .toList();
  }

  Future<WatchPoint?> point(
    String sourceId,
    String videoId,
    String lineId,
    String episodeId,
  ) async {
    final r = await customSelect(
      'SELECT data FROM progress WHERE id=?',
      variables: [
        Variable.withString(jsonEncode([sourceId, videoId, lineId, episodeId])),
      ],
    ).getSingleOrNull();
    return r == null ? null : _readRow(r, WatchPoint.fromJson);
  }

  Future<void> removeHistory(String sourceId, String videoId) =>
      customStatement('DELETE FROM progress WHERE video_key=?', [
        jsonEncode([sourceId, videoId]),
      ]);
  Future<void> clearHistory() => customStatement('DELETE FROM progress');

  Future<void> setSetting(String key, Object? value) => customStatement(
        'INSERT OR REPLACE INTO settings(id,data) VALUES(?,?)',
        [key, jsonEncode(value)],
      );
  Future<Object?> setting(String key) async {
    final r = await customSelect(
      'SELECT data FROM settings WHERE id=?',
      variables: [Variable.withString(key)],
    ).getSingleOrNull();
    return r == null ? null : jsonDecode(r.read<String>('data'));
  }

  /// Non-authoritative UI preferences and caches only. A missing row
  /// keeps the normal default. Malformed JSON does not prevent startup.
  /// Plugin identity and permissions must use the strict setting() reader.
  Future<T?> preference<T extends Object>(String key, {T? ifInvalid}) async {
    try {
      final raw = await setting(key);
      if (raw == null) return null;
      return raw is T ? raw : ifInvalid;
    } on FormatException {
      return ifInvalid;
    }
  }

  Future<List<Map<String, dynamic>>> downloads() async => (await customSelect(
        'SELECT id,data FROM downloads ORDER BY created,rowid',
      ).get())
          .map((row) {
        final value = _readRow(row, (data) => data);
        // Preserve a rejected slot so the queue can count it without
        // overwriting it or accepting a different job's checkpoint.
        return value != null && value['id'] == row.read<String>('id')
            ? value
            : const <String, dynamic>{};
      }).toList();
  Future<void> saveDownload(String id, Map<String, dynamic> checkpoint) async {
    const keys = {
      'id',
      'sourceId',
      'videoId',
      'episodeId',
      'lineId',
      'quality',
      'title',
      'sourceName',
      'episodeLabel',
      'episodeOrder',
      'episodeNumber',
      'created',
      'status',
      'bytes',
      'total',
      'validator',
      'errorCode',
      'sha256',
      'verifiedModified',
      'container',
      'indexDigest',
      'offlineUntil',
      'resumeOnWifi',
      'partCount',
      'partsDone',
    };
    _durable(checkpoint.values);
    if (checkpoint.keys.any((k) => !keys.contains(k)) ||
        checkpoint['id'] != id ||
        checkpoint.values.any((v) => v != null && v is! String && v is! int)) {
      throw ArgumentError('Only scalar durable download fields are allowed');
    }
    await customStatement(
      '''
      INSERT INTO downloads(id,data,created) VALUES(?,?,?)
      ON CONFLICT(id) DO UPDATE SET data=excluded.data
      ''',
      [id, jsonEncode(checkpoint), checkpoint['created']],
    );
  }

  Future<void> deleteDownload(String id) =>
      customStatement('DELETE FROM downloads WHERE id=?', [id]);
  Future<void> recordSpeed(
    String id,
    int measuredAt,
    Map<String, dynamic> sample,
  ) async {
    const allowed = {
      'attemptId',
      'sourceId',
      'lineId',
      'version',
      'network',
      'platform',
      'quality',
      'startMode',
      'outcome',
      'origin',
      'userInitiated',
      'kind',
      'framePresented',
      'firstFrameMs',
      'slowFirstFrame',
      'watchMs',
      'stallMs',
      'at',
    };
    _durable([id, ...sample.values]);
    if (sample.keys.any((k) => !allowed.contains(k)) ||
        sample.values.any(
          (v) => v != null && v is! String && v is! num && v is! bool,
        )) {
      throw ArgumentError('Unexpected speed sample field');
    }
    await transaction(() async {
      await customStatement(
        'INSERT OR REPLACE INTO speed(id,data,measured) VALUES(?,?,?)',
        [id, jsonEncode(sample), measuredAt],
      );
      await customStatement('DELETE FROM speed WHERE measured<?', [
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      ]);
    });
  }

  Future<List<Map<String, dynamic>>> speedSamples() async =>
      (await customSelect(
        'SELECT data FROM speed ORDER BY measured DESC',
      ).get())
          .map((row) => _readRow(row, (data) => data))
          .whereType<Map<String, dynamic>>()
          .toList();
  Future<void> clearSpeed() => customStatement('DELETE FROM speed');

  /// Decode snapshots independently. Leave unreadable rows in place and
  /// surface database errors rather than treating a failed query as empty.
  static T? _readRow<T>(QueryRow row, T Function(Map<String, dynamic>) read) {
    try {
      final data = jsonDecode(row.read<String>('data'));
      if (data is Map<String, dynamic>) return read(data);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
    return null;
  }
}
