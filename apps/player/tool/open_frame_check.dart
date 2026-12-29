// Optional native Windows integration diagnostic. Not referenced by main.dart.
// CINE_CHECK_DIR is a scratch folder, CINE_CHECK_PROXY=1 opts into :7897.
// Uses test-only external catalog files. No audio output.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle/src/web_reader.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/src/backend.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' hide Cookie;
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final home = Platform.environment['CINE_CHECK_DIR'];
  if (!Platform.isWindows ||
      home == null ||
      !Directory(home).isAbsolute ||
      !Directory(home).existsSync())
    throw ArgumentError('Set CINE_CHECK_DIR');
  await windowManager.ensureInitialized();
  await windowManager.hide();
  initializeCinePlayer();
  PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
  PlatformWebViewEnvironment.debugLoggingSettings.enabled = false;
  final report = File('$home/public-frames.json');
  final checks = <String, Object>{};
  final steps = <String>[];
  checks['fixtureSteps'] = steps;
  void step(String name) {
    if (steps.length < 48) steps.add(name);
  }

  FlutterError.onError = (e) => step('flutter-${e.exception.runtimeType}');
  WidgetsBinding.instance.platformDispatcher.onError = (e, s) {
    step('async-${e.runtimeType}');
    if (e is PlatformException) step('platform-${e.code}');
    return true;
  };
  Future<void> save() => report.writeAsString(jsonEncode(checks), flush: true);
  void show(Widget child) => runApp(MaterialApp(home: Scaffold(body: child)));
  show(const SizedBox.shrink());
  try {
    final folder = Directory(
      Platform.environment['CINE_CATALOG_TEST_PLUGINS']!,
    );
    final providers = <OpenCatalogProvider>[];
    for (final name in ['blender', 'morevna', 'nfaj']) {
      final plugin = {
        'manifest': jsonDecode(
          await File('${folder.path}/$name/manifest.json').readAsString(),
        ),
        'entries': jsonDecode(
          await File('${folder.path}/$name/catalog.json').readAsString(),
        ),
      };
      providers.add(OpenCatalogProvider.fromBundle(plugin));
    }
    if (Platform.environment['CINE_CHECK_PROXY'] == '1') {
      PublicHttp.localProxyHosts = {
        for (final p in providers) p.manifest.baseUrl.host,
      };
    }
    if (Platform.environment['CINE_SESSION_ONLY'] != '1')
      for (final q in ['Spring', 'Morevna', '孙悟空']) {
        final timer = Stopwatch()..start();
        MediaKitBackend? player;
        MediaGateway? gateway;
        final errors = <String>{};
        try {
          final p = providers[['Spring', 'Morevna', '孙悟空'].indexOf(q)];
          final title = (await p.search(q)).items.single;
          final detail = await p.detail(title.id);
          final line = detail.lines.first;
          final media = await p.play(
            videoId: detail.id,
            lineId: line.id,
            episodeId: line.episodes.first.id,
          );
          gateway = await MediaGateway.open(
            p.manifest,
            builtIn: true,
            replicaFor: p.replicaFor,
            onFailure: errors.add,
          );
          player = MediaKitBackend();
          show(KeyedSubtree(key: ValueKey(q), child: player.buildSurface()));
          await WidgetsBinding.instance.endOfFrame.timeout(
            const Duration(seconds: 4),
          );
          await player
              .open(gateway.expose(media), Duration.zero, 1)
              .timeout(const Duration(seconds: 28));
          final ms = timer.elapsedMilliseconds;
          await Future<void>.delayed(const Duration(milliseconds: 650));
          checks[q] = {
            'frame': player.hasVisualFrame,
            'positionMs': player.position.inMilliseconds,
            'firstFrameMs': ms,
            'format': media.type,
            'problems': errors.toList(),
          };
        } catch (e) {
          checks[q] = {
            'frame': false,
            'cause': e is SourceException ? e.code : e.runtimeType.toString(),
            'problems': errors.toList(),
          };
        } finally {
          await save();
          show(const SizedBox.shrink());
          await Future<void>.delayed(const Duration(milliseconds: 250));
          await player?.release();
          await gateway?.close();
        }
      }
    if (Platform.environment['CINE_SKIP_SESSION'] != '1')
      try {
        checks['localSession'] = await _sessionCheck(
          home,
          show,
          step,
        ).timeout(const Duration(seconds: 40));
      } catch (e) {
        checks['localSession'] = e is SourceException
            ? e.code
            : e.runtimeType.toString();
      }
  } catch (e) {
    checks['failure'] = e.runtimeType.toString();
  } finally {
    checks['complete'] = true;
    await save();
    show(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 450));
    await windowManager.close();
  }
}

/// Only the isolated loopback fixture sets the synthetic, HttpOnly test
/// marker. No first-party site, real browser profile or account is involved.
Future<bool> _sessionCheck(
  String home,
  void Function(Widget) show,
  void Function(String) step,
) async {
  final folder = await Directory(home).createTemp('test-browser-');
  final env = await WebViewEnvironment.create(
    settings: WebViewEnvironmentSettings(userDataFolder: folder.path),
  );
  step('created-env');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final ready = Completer<void>();
  final confirmed = Completer<bool>();
  final stopped = Completer<void>();
  server.listen((request) async {
    if (request.uri.path == '/start') {
      step('marker-set');
      request.response.cookies.add(
        Cookie('fixture', 'ok')
          ..path = '/'
          ..httpOnly = true,
      );
    }
    if (request.uri.path == '/check' && !confirmed.isCompleted) {
      step('marker-check');
      confirmed.complete(
        request.cookies.any((c) => c.name == 'fixture' && c.value == 'ok'),
      );
    }
    request.response.headers.contentType = ContentType.html;
    request.response.write('<html><body>Local fixture</body></html>');
    await request.response.close();
  });
  WebUri local(String path) => WebUri('http://127.0.0.1:${server.port}/$path');
  HeadlessInAppWebView? headless;
  try {
    step('show');
    show(
      InAppWebView(
        webViewEnvironment: env,
        initialSettings: siteSettings(),
        onWebViewCreated: (c) async {
          step('visible-created');
          await c.loadUrl(urlRequest: URLRequest(url: local('start')));
          step('visible-load-url');
        },
        shouldOverrideUrlLoading: (c, a) async {
          step('visible-check-navigation');
          return a.request.url?.host == '127.0.0.1'
              ? NavigationActionPolicy.ALLOW
              : NavigationActionPolicy.CANCEL;
        },
        onLoadStart: (_, url) => step('visible-load-start'),
        onReceivedError: (_, r, e) => step('visible-error-${e.type}'),
        onLoadStop: (_, url) {
          step('visible-load-stop');
          if (url?.path == '/start' && !ready.isCompleted) ready.complete();
        },
      ),
    );
    await ready.future.timeout(
      const Duration(seconds: 18),
      onTimeout: () => throw const SourceException('VISIBLE_TIMEOUT'),
    );
    show(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 400));
    headless = HeadlessInAppWebView(
      webViewEnvironment: env,
      initialSettings: siteSettings(),
      initialUrlRequest: URLRequest(url: local('check')),
      onWebViewCreated: (c) => step('background-created'),
      onLoadStop: (c, url) {
        step('background-load-stop');
        if (url?.path == '/check' && !stopped.isCompleted) stopped.complete();
      },
      shouldOverrideUrlLoading: (c, a) async =>
          a.request.url?.host == '127.0.0.1'
          ? NavigationActionPolicy.ALLOW
          : NavigationActionPolicy.CANCEL,
    );
    await headless.run();
    await stopped.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => throw const SourceException('BACKGROUND_TIMEOUT'),
    );
    return await confirmed.future.timeout(
      const Duration(seconds: 8),
      onTimeout: () => throw const SourceException('BACKGROUND_TIMEOUT'),
    );
  } finally {
    show(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 400));
    await headless?.dispose();
    await server.close(force: true);
    step('views-released');
    await Future<void>.delayed(const Duration(milliseconds: 450));
    try {
      await env.dispose();
    } on MissingPluginException {
      // The pinned Windows plugin's factory uses the wrong ID on dispose.
      await MethodChannel(
        'com.pichillilorenzo/flutter_webview_environment_${env.id}',
      ).invokeMethod<void>('dispose', <String, dynamic>{});
    }
    step('env-released');
    await Future<void>.delayed(const Duration(milliseconds: 600));
  }
}
