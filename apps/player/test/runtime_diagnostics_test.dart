import 'dart:async';
import 'dart:io';

import 'package:cineisle/src/controller.dart';
import 'package:cineisle/src/runtime_errors.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('uncaught errors keep the prior handlers, save only app frames and respect opt-out', () async {
    final log = ActivityLog();
    final monitor = RuntimeErrors(log);
    final oldFlutter = FlutterError.onError;
    final oldAsync = PlatformDispatcher.instance.onError;
    int previous = 0;
    void framework(FlutterErrorDetails details) {
      previous++;
    }

    bool uncaught(Object error, StackTrace stack) {
      previous++;
      return true;
    }

    try {
      FlutterError.onError = framework;
      PlatformDispatcher.instance.onError = uncaught;
      monitor.install();
      monitor.install();
      final stack = StackTrace.fromString(
        '#0  abc (package:cineisle/src/controller.dart:102:8)\n#1 file:///private/location.dart:1:3',
      );
      FlutterError.onError!(
        FlutterErrorDetails(
          exception: StateError('Cookie: private'),
          stack: stack,
        ),
      );
      expect(
        PlatformDispatcher.instance.onError!(
          TimeoutException('private'),
          stack,
        ),
        true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(previous, 2);
      expect(log.entries.map((e) => e.kind), [
        RuntimeStage.uncaughtError,
        RuntimeStage.flutterError,
      ]);
      expect(log.entries.every((e) => e.level == LogLevel.error), true);
      expect(log.export(log.entries), contains('controller.dart:102:8'));
      expect(log.export(log.entries), isNot(contains('private')));
      log.setEnabled(false);
      FlutterError.onError!(
        FlutterErrorDetails(exception: StateError('private')),
      );
      await Future<void>.delayed(Duration.zero);
      expect(log.length, 2);
      expect(previous, 3);
      monitor.dispose();
      expect(FlutterError.onError, framework);
      expect(PlatformDispatcher.instance.onError, uncaught);
    } finally {
      monitor.dispose();
      FlutterError.onError = oldFlutter;
      PlatformDispatcher.instance.onError = oldAsync;
      log.dispose();
    }
  });
  test('source errors are correlated with request timing in persisted logs and do not reveal input', () async {
    final root = await Directory.systemTemp.createTemp('cine-runtime-');
    final db = CineStore.memory();
    await db.ready();
    const secret = 'test_account_never_save';
    final provider = HttpSourceProvider(
      manifest: SourceManifest(
        id: 'org.example.test',
        name: 'Example',
        version: '1.0.0',
        type: 'http',
        baseUrl: Uri.parse('https://api.example.org/'),
      ),
      post: (uri, p) async {
        await Future<void>.delayed(const Duration(milliseconds: 5));
        RuntimeTrace.current?.record(
          RuntimeStage.sourceHttp,
          status: 504,
          ms: 3200,
          level: LogLevel.warning,
        );
        throw TimeoutException(secret);
      },
    );
    final app = AppController(
      db: db,
      directory: root,
      registry: SourceRegistry(providers: [provider]),
      webProfiles: {},
    );
    try {
      await app.initialize(monitorNetwork: false);
      final result = await app.search(secret).single;
      expect(result.errorCode, isNotNull);
      final rows = app.activityLog.entries;
      final source = rows.singleWhere(
        (e) => e.kind == RuntimeStage.searchFailed,
      );
      final request = rows.singleWhere(
        (e) => e.kind == RuntimeStage.sourceHttp,
      );
      expect(source.level, LogLevel.error);
      expect(source.ms, isNotNull);
      expect(source.source, 'org.example.test');
      expect(source.traceId, request.traceId);
      expect(request.status, 504);
      expect(request.ms, 3200);
      expect(app.activityLog.export(rows), isNot(contains(secret)));
      await app.flush();
      final saved = await db.setting('local-activity-v1');
      expect(saved.toString(), isNot(contains(secret)));
      final restored = ActivityLog()..restore(saved);
      expect(restored.entries.first.traceId, source.traceId);
      expect(restored.entries.first.reason, source.reason);
      restored.dispose();
      app.activityLog.clear();
      app.activityLog.setEnabled(false);
      await app.search(secret).single;
      await app.flush();
      expect(app.activityLog.entries, isEmpty);
      expect(
        (await db.setting('local-activity-v1') as Map)['entries'],
        isEmpty,
      );
    } finally {
      await app.close();
      await root.delete(recursive: true);
    }
  });
}
