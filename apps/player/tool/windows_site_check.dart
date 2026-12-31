// Opt-in Windows integration test. Compiled only as a separate entrypoint.
// Uses real source plugins except for the isolated, opt-in offline transfer test.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:cineisle/main.dart';
import 'package:cineisle_ui/cineisle_ui.dart' show cineIsleTheme;
import 'package:cineisle/src/install_folders.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle/src/windows_frame.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle/src/controller.dart';
import 'package:cineisle/src/speed_test.dart';
import 'package:cineisle/src/source_speed_dialog.dart';
import 'package:cineisle/src/line_test_dialog.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_player/testing.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';

part 'offline_exercise.dart';
part 'seek_check.dart';
part 'weak_network.dart';
part 'segment_exercise.dart';

late Map<String, String> _settings;
final _root = GlobalKey();
late Directory _folder;
final _log = <Map<String, Object?>>[];
final _time = Stopwatch()..start();
void record(String event, [Map<String, Object?> fields = const {}]) {
  final line = {'ms': _time.elapsedMilliseconds, 'event': event, ...fields};
  _log.add(line);
  File('${_folder.path}/events.jsonl').writeAsStringSync(
    '${jsonEncode(line)}\n',
    mode: FileMode.append,
    flush: false,
  );
}

List<Element> nodes() {
  final found = <Element>[];
  void scan(Element e) {
    if (e.widget is Offstage && (e.widget as Offstage).offstage) return;
    found.add(e);
    e.visitChildren(scan);
  }

  final root = _root.currentContext;
  if (root is Element) scan(root);
  return found;
}

Element? member(String key) =>
    nodes().where((e) => e.widget.key == Key(key)).lastOrNull;
Iterable<String> strings() =>
    nodes().map((e) => e.widget).whereType<Text>().map((t) => t.data ?? '');
List<String> names(String prefix) => nodes()
    .map((e) => e.widget.key)
    .whereType<ValueKey<String>>()
    .map((k) => k.value)
    .where((k) => k.startsWith(prefix))
    .toSet()
    .toList();
Future<void> frame([int delay = 160]) async {
  await Future<void>.delayed(Duration(milliseconds: delay));
  WidgetsBinding.instance.scheduleFrame();
  await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 3));
}

Future<bool> until(bool Function() done, int ms) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsedMilliseconds < ms) {
    await frame(175);
  }
  return done();
}

Future<void> shot(String id) async {
  try {
    await frame(110);
    final box =
        _root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await box.toImage(pixelRatio: 1);
    final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    await File('${_folder.path}/$id.png')
        .writeAsBytes(bytes!.buffer.asUint8List());
  } catch (e) {
    record('capture-failed', {'type': e.runtimeType.toString()});
  }
}

Future<void> _revealControls() async {
  if (member('fullscreen') != null || member('close-panel') != null) return;
  final host = member('stable-video')?.widget;
  final area = host is Positioned ? host.child : null;
  final gestures = area is MouseRegion ? area.child : null;
  if (gestures is GestureDetector && gestures.onTap != null) {
    gestures.onTap!();
    await frame(110);
  }
}

Future<void> activate(String key) async {
  final hud = const {'fullscreen', 'back', 'episodes'}.contains(key);
  if (hud) await _revealControls();
  final el = member(key);
  if (el == null) {
    record('no-control', {'kind': key.split('-').first});
    throw StateError('missing key');
  }
  // An auto-hiding control is already in the visible viewport. Activate
  // within this frame instead of crossing the player's hide deadline.
  if (!hud) {
    await Scrollable.ensureVisible(
      el,
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    await frame(80);
  }
  final current = member(key);
  if (current == null || !current.mounted) throw StateError('control detached');
  final w = current.widget;
  if (w is ButtonStyleButton && w.onPressed != null) {
    w.onPressed!();
  } else if (w is IconButton && w.onPressed != null) {
    w.onPressed!();
  } else if (w is SwitchListTile && w.onChanged != null) {
    w.onChanged!(!w.value);
  } else if (w is InkWell && w.onTap != null) {
    w.onTap!();
  } else if (w is GestureDetector && w.onTap != null) {
    w.onTap!();
  } else {
    record('control-unavailable', {
      'key': key,
      'widget': w.runtimeType.toString(),
    });
    throw StateError('control unavailable');
  }
  await frame(400);
}

PlaybackBackend? get visiblePlayer => nodes()
    .map((e) => e.widget.key)
    .whereType<ObjectKey>()
    .map((k) => k.value)
    .whereType<PlaybackBackend>()
    .where((v) => v.hasVisualFrame)
    .firstOrNull;

Future<void> exerciseFrame() async {
  final original = await windowManager.getSize();
  record('caption', {
    'visible': member('window-close') != null,
    'windowSize': original.toString(),
  });
  await activate('window-maximize');
  final maximized = await windowManager.isMaximized();
  record('maximized', {
    'native': maximized,
    'restore': member('window-restore') != null,
  });
  await shot('maximized');
  if (member('window-restore') != null) await activate('window-restore');
  record('restored', {
    'native': !await windowManager.isMaximized(),
    'maximize': member('window-maximize') != null,
  });
  await windowManager.setSize(const Size(640, 440));
  await frame(450);
  await shot('minimum');
  await windowManager.setSize(const Size(814, 540));
  await frame(350);
  await shot('narrow');
  await windowManager.setSize(original);
  await frame(350);
  final min = member('window-minimize')!.widget as TextButton;
  min.onPressed!();
  await Future<void>.delayed(const Duration(milliseconds: 580));
  record('minimized', {'native': await windowManager.isMinimized()});
  await windowManager.restore();
  await frame(500);
  record('restore-minimized', {
    'native': !await windowManager.isMinimized(),
    'close': member('window-close') != null,
  });
  await WindowsFrame.fullscreen(true);
  await frame(430);
  record('native-fullscreen', {
    'native': await windowManager.isFullScreen(),
    'hidden': member('window-close') == null,
  });
  await WindowsFrame.fullscreen(false);
  await frame(425);
  record('exit-fullscreen', {
    'native': !await windowManager.isFullScreen(),
    'shown': member('window-close') != null,
  });
  await shot('restored');
}

Future<void> _timeLines(
  AppController controller,
  String mode, {
  required bool player,
}) async {
  final scope = player ? 'player' : 'detail';
  final old = visiblePlayer;
  final oldPosition = old?.position.inMilliseconds;
  final count = controller.history.length;
  final quick = mode.startsWith('quick-');
  await activate(
    quick ? 'detail-probe-${mode.substring(6)}' : '$scope-line-tests',
  );
  await until(() => member('line-test-close') != null, 3000);
  final dialog = nodes().map((e) => e.widget).whereType<LineTestDialog>().last;
  if (!quick) {
    await shot('$scope-lines-start');
    await activate(
      mode == 'all' || mode == 'stop' ? 'line-test-all' : 'line-test-$mode',
    );
  }
  if (mode == 'stop' && member('line-test-stop') != null)
    await activate('line-test-stop');
  if (mode == 'all') {
    await until(
      () => dialog.probe.previews.length > 1 || !dialog.probe.running,
      5000,
    );
    await frame(270);
    await shot('$scope-lines-playing');
  }
  final done = await until(() => member('line-tested') != null, 182000);
  final probe = dialog.probe;
  final times = dialog.timings();
  final best = fastestLine(dialog.detail, dialog.selected, times);
  record('line-benchmark', {
    'parallelism': probe.parallelism,
    'peakActive': probe.peakActive,
    'peakSessions': probe.peakSessions,
    'released': probe.activeCount == 0 && probe.previews.isEmpty,
    'scope': scope,
    'done': done,
    'cancelled': probe.interrupted,
    'before': count,
    'after': controller.history.length,
    'paused': old == null || !old.playing,
    'fromMs': oldPosition,
    'best': best == null ? null : dialog.detail.lines.indexOf(best.line) + 1,
    'lines': dialog.detail.lines.length,
    'eligible': probe.targets.length,
    'results': [
      for (final r in probe.rows)
        {
          'line': r.line,
          'stage': r.stage.name,
          'resolveMs': r.resolveMs,
          'frameMs': r.frameMs,
          if (r.problem != null) 'reason': r.problem,
        },
    ],
  });
  await shot('$scope-lines-result');
  final apply =
      _settings['CINE_SITE_USE_BEST'] == '1' && member('line-use-best') != null;
  await activate(apply ? 'line-use-best' : 'line-test-close');
  await frame(450);
  if (player && old != null) {
    await until(
      () =>
          visiblePlayer != null &&
          (visiblePlayer!.playing || member('retry') != null),
      45000,
    );
    await frame(650);
    record('after-line-test', {
      'samePlayer': old == visiblePlayer,
      'playing': visiblePlayer?.playing,
      'positionMs': visiblePlayer?.position.inMilliseconds,
      'readings': names('player-time-').length,
    });
  } else {
    record('after-line-test', {'readings': names('detail-time-').length});
  }
  await shot('$scope-lines-applied');
}

Future<void> _endOfEpisode(
  PlaybackBackend original,
  AppController controller,
) async {
  final area = member('timeline')!.widget as Slider;
  if (area.max < 30000) throw StateError('Short selection');
  final autoEnabled = controller.playbackPreferences.autoNext;
  record('auto-default', {'enabled': autoEnabled});
  if (!autoEnabled) await activate('auto-next');
  if (member('volume-level') != null) {
    final gain = member('volume-level')!.widget as Slider;
    gain.onChanged?.call(.42);
    await frame(160);
  }
  await shot('controls');
  final mark = _log.length;
  final point = area.max - 10000;
  area.onChangeStart?.call(area.value);
  area.onChanged?.call(point);
  await frame(120);
  final current = member('timeline')!.widget as Slider;
  current.onChangeEnd?.call(point);
  record('near-end', {'requestedMs': point.toInt()});
  await until(
    () =>
        member('up-next') != null ||
        member('retry') != null ||
        visiblePlayer != original,
    55000,
  );
  if (member('up-next') != null) {
    await shot('countdown');
    if (_settings['CINE_SITE_ADVANCE'] == 'cancel') {
      await activate('cancel-up-next');
      await frame(5300);
      record('cancel-advance', {
        'same': visiblePlayer == original,
        'completed': original.completed,
        'auto': _log.skip(mark).any((e) => e['stage'] == 'advance-auto'),
      });
      await _revealControls();
      if (member('episodes') != null && member('fullscreen') != null) {
        await activate('fullscreen');
        await frame(Platform.isAndroid ? 1280 : 480);
      }
      await activate('back');
      await until(() => member('detail-back') != null, 5000);
      await frame(420);
      await activate('detail-back');
      await frame(480);
      await activate('nav-home');
      await frame(870);
      await controller.flush();
      final item = controller.history.firstOrNull;
      record('home-next', {
        'records': controller.history.length,
        'completed': item?.completed,
        'current': item?.episodeId,
        'next': item?.next?.number,
        'suggested': item?.continueTarget?.suggestedNumber,
      });
      await shot('next-badge');
      if (item != null && item.next != null) {
        await activate('poster-${item.sourceId}-${item.videoId}');
        await until(
          () => visiblePlayer != null || member('retry') != null,
          60000,
        );
        final opened = visiblePlayer;
        final at = opened?.position.inMilliseconds ?? 0;
        await frame(2250);
        await controller.flush();
        record('home-next-open', {
          'expected': item.next!.id,
          'episode': controller.history.firstOrNull?.episodeId,
          'hasFrame': opened?.hasVisualFrame,
          'advanced':
              opened != null &&
              opened.position.inMilliseconds > at &&
              opened.failure == null,
        });
        await shot('next-open');
      }
      return;
    }
  }
  await until(
    () =>
        _log.skip(mark).any((e) => e['stage'] == 'line-ready') ||
        member('retry') != null,
    70000,
  );
  await frame(330);
  final advanced = visiblePlayer;
  final position = advanced?.position.inMilliseconds ?? 0;
  await frame(1650);
  await controller.flush();
  record('advance-result', {
    'prepared': _log.skip(mark).any((e) => e['stage'] == 'prepare-next'),
    'hit': _log.skip(mark).any((e) => e['stage'] == 'selected-hit'),
    'indexJoined': _log
        .skip(mark)
        .any((e) => e['stage'] == 'next-index-joined'),
    'indexHit': _log.skip(mark).any((e) => e['stage'] == 'next-index-hit'),
    'auto': _log.skip(mark).any((e) => e['stage'] == 'advance-auto'),
    'picture':
        advanced != null &&
        !identical(advanced, original) &&
        advanced.hasVisualFrame,
    'advanced':
        advanced != null &&
        advanced.failure == null &&
        advanced.position.inMilliseconds > position,
    'nextMs': _log
        .skip(mark)
        .where((e) => e['stage'] == 'selection-ready')
        .lastOrNull?['value'],
    'episode': controller.history.firstOrNull?.episodeId,
    'playbackSettings': await controller.db.setting(
      PlaybackPreferences.storageKey,
    ),
  });
  await _revealControls();
  await shot('auto-next');
}

Future<void> _exerciseSettings(AppController app, bool restored) async {
  if (!await until(() => member('open-settings') != null, 5000)) {
    throw StateError('Cannot open settings');
  }
  await activate('open-settings');
  await frame(300);
  final toggle = member('settings-auto-next')!.widget as SwitchListTile;
  final muted = member('settings-mute')!.widget as SwitchListTile;
  final volume = member('settings-volume')!.widget as Slider;
  record(restored ? 'settings-restored' : 'settings-default', {
    'parallelism': app.probeParallelism,
    'skipAds': app.playbackPreferences.skipAds,
    'autoNext': toggle.value,
    'muted': muted.value,
    'volume': volume.value,
    'gain': app.playbackPreferences.gain,
    'rate': app.playbackPreferences.rate,
    'proxyControl': member('builtin-proxy') != null,
    'folders':
        member('settings-plugin-location') != null &&
        member('settings-download-location') != null,
  });
  if (!restored) {
    await shot('settings');
    if (Platform.isWindows) {
      final previous = await windowManager.getSize();
      await windowManager.setSize(const Size(640, 440));
      await frame(650);
      await shot('settings-compact');
      await windowManager.setSize(previous);
      await frame(650);
    }
    await activate('settings-parallel-4');
    await activate('settings-skip-ads');
    if (toggle.value) await activate('settings-auto-next');
    await activate('settings-rate-1.5');
    (member('settings-volume')!.widget as Slider).onChanged!(.42);
    await frame(160);
    await activate('settings-mute');
    await app.flush();
    final stored = PlaybackPreferences.fromJson(
      await app.db.setting(PlaybackPreferences.storageKey),
    );
    record('settings-written', stored.toJson());
    await shot('settings-edited');
    if (member('settings-plugin-location') != null) {
      await Scrollable.ensureVisible(member('settings-plugin-location')!);
      await frame(200);
      await shot('settings-folders');
    }
  } else {
    await shot('settings-reloaded');
    if (app.playbackPreferences.skipAds ||
        app.probeParallelism != 4 ||
        toggle.value ||
        !muted.value ||
        volume.value != 0 ||
        app.playbackPreferences.gain != .42 ||
        app.playbackPreferences.rate != 1.5) {
      throw StateError('Playback settings not restored');
    }
  }
  await activate('settings-back');
  await frame(300);
  record('settings-return', {
    'home': member('open-settings') != null,
    'active': member('settings-page') != null,
  });
}

Future<void> runCheck(AppController controller) async {
  final env = _settings;
  final query = env['CINE_SITE_TITLE'] ?? '葬送的芙莉莲';
  final id = env['CINE_SITE_ID'] ?? 'cc.yhdmtv.web';
  final requested = env['CINE_SITE_VIDEO'];
  final line = env['CINE_SITE_LINE'];
  var first = env['CINE_SITE_EPISODE'];
  // Kept in this separate, muted QA entrypoint. Hold only one play-page
  // request. The backup, gateway, decoder and clock are always real.
  if (const {'1', 'index'}.contains(env['CINE_SITE_DELAY']) &&
      controller.registry.contains(id)) {
    final provider = controller.registry.provider(id);
    if (provider is WebSourceProvider) {
      bool firstRead = true;
      controller.registry.replace(
        WebSourceProvider(
          manifest: provider.manifest,
          rules: provider.rules,
          readPage: (request) async {
            if (firstRead && request.operation == 'play') {
              firstRead = false;
              if (env['CINE_SITE_DELAY'] == 'index') {
                final real = await provider.readPage(request);
                for (
                  int i = 0;
                  i < 500 &&
                      !request.isCancelled &&
                      !_log.any((e) => e['event'] == 'play-request');
                  i++
                ) {
                  await Future<void>.delayed(const Duration(milliseconds: 10));
                }
                final tap = _log
                    .where((e) => e['event'] == 'play-request')
                    .lastOrNull?['ms'];
                if (tap is int) {
                  final left = tap + 11500 - _time.elapsedMilliseconds;
                  record('held-first-address', {'releasedAfterMs': 11500});
                  if (left > 0)
                    await Future.any([
                      request.cancelled,
                      Future<void>.delayed(Duration(milliseconds: left)),
                    ]);
                }
                if (request.isCancelled)
                  throw const SourceException('CANCELLED');
                return real;
              }
              record('injected-delay', {'limitMs': 21000});
              await Future.any([
                request.cancelled,
                Future<void>.delayed(const Duration(seconds: 21)),
              ]);
              if (request.isCancelled) {
                record('delay-cancelled');
                throw const SourceException('CANCELLED');
              }
            }
            return provider.readPage(request);
          },
        ),
      );
    }
  }
  record('ready', {
    'sources': controller.sources
        .where((s) => s.enabled)
        .map((e) => e.id)
        .toList(),
    'proxy': controller.proxyEnabled,
    'demo': controller.isDemo,
  });
  if (env['CINE_SITE_SETTINGS'] != null) {
    final restored = env['CINE_SITE_RELOADED'] == '1';
    await _exerciseSettings(controller, restored);
    if (!restored || env['CINE_SITE_SETTINGS'] != 'play') return;
  }
  if (controller.sources.isEmpty) {
    await until(() => member('enable-sources') != null, 4500);
    await shot('empty');
    record('empty', {
      'search': member('keyword') != null,
      'install': member('enable-sources') != null,
    });
    return;
  }
  if (!await until(() => member('keyword') != null, 9000))
    throw StateError('home');
  await frame(520);
  await shot('home');
  if (env['CINE_SITE_ALL_SPEED'] == '1') {
    await activate('nav-sources');
    await activate('test-all');
    if (!await until(() => member('source-speed-dialog') != null, 6000)) {
      throw StateError('source speed dialog');
    }
    final dialog = nodes()
        .map((e) => e.widget)
        .whereType<SourceSpeedDialog>()
        .single;
    final probe = dialog.probe;
    await until(() => probe.hasRun && !probe.running, 90000);
    await shot('source-speed');
    record('source-speed', {
      'interrupted': probe.interrupted,
      'running': probe.running,
      'disabled': dialog.disabled.length,
      'rows': [
        for (final r in probe.displayRows)
          {
            'source': r.manifest.id,
            'home': r.homeMs,
            'search': r.searchMs,
            'detail': r.detailMs,
            'frame': r.frameMs,
            'score': r.scoreMs,
            'stage': r.stage.name,
            'error': r.errorCode,
          },
      ],
    });
    if (env['CINE_SITE_VERIFY'] == '1') {
      final row = probe.rows.firstWhere((r) => r.manifest.id == id);
      if (Platform.isWindows) await windowManager.show(inactive: true);
      await activate('verify-original-$id');
      if (!await until(
        () => strings().contains('原站验证 · ${row.manifest.name}'),
        10000,
      )) {
        throw StateError('Missing verification view');
      }
      final loaded = await until(
        () => !nodes().any((e) => e.widget is LinearProgressIndicator),
        60000,
      );
      await frame(700);
      record('source-verification', {
        'loadingTimedOut': !loaded,
        'blocked': strings().contains('重新打开原站'),
        'retry': strings().contains('完成并重试'),
      });
      // Never capture or submit the verification form during unattended QA.
      nodes().map((e) => e.widget).whereType<CloseButton>().last.onPressed!();
      await frame(550);
      record('verification-cancel', {
        'sameResults':
            member('source-speed-dialog') != null &&
            probe.rows.contains(row) &&
            !probe.running,
      });
    }
    if (env['CINE_SITE_VISIT'] == '1') {
      final row = probe.rows.firstWhere((r) => r.manifest.id == id);
      await activate('visit-original-$id');
      if (!await until(
        () => strings().contains('原站播放 · ${row.manifest.name}'),
        10000,
      )) {
        throw StateError('Missing original site view');
      }
      final loaded = await until(
        () => !nodes().any((e) => e.widget is LinearProgressIndicator),
        18000,
      );
      await frame(700);
      await shot('source-original');
      record('source-original', {
        'source': id,
        'loaded': loaded && !strings().contains('重新打开原站'),
      });
      final close = nodes().map((e) => e.widget).whereType<CloseButton>().last;
      close.onPressed!();
      await frame(550);
      record('source-return', {
        'sameResults':
            member('source-speed-dialog') != null &&
            probe.rows.contains(row) &&
            !probe.running,
      });
    }
    await activate('close-source-speed');
    await shot('source-rank');
    await activate('test-all');
    await until(() => member('close-source-speed') != null, 6000);
    await activate('close-source-speed');
    record('source-speed-cancel', {
      'idle': controller.canTestAllSources,
      'scores': controller.sourceScores,
    });
    return;
  }
  if (env['CINE_SITE_FRAME'] == '1') await exerciseFrame();
  if (env['CINE_SITE_LAYOUT'] == '1') {
    await activate('nav-sources');
    await shot('plugins');
    await activate('nav-downloads');
    record('download-directory', {
      'visible': member('download-location') != null,
    });
    await shot('download');
    await activate('nav-library');
    await shot('library-empty');
    await activate('nav-home');
  }
  if (env['CINE_SITE_FRAME_ONLY'] == '1') return;
  final bench = env['CINE_SITE_BENCH'];
  final input = member('keyword')!.widget as TextField;
  input.controller!.text = query;
  input.onChanged?.call(query);
  await frame();
  record('submit');
  await activate('submit-search');
  final start = _time.elapsedMilliseconds;
  if (env['CINE_SITE_LAYOUT'] == '1') await shot('pending');
  final seen = <String>{};
  await until(() {
    final labels = names('caption-');
    for (final k in labels) {
      final group = controller.sources
          .where((s) => k.startsWith('caption-${s.id}-'))
          .firstOrNull;
      if (group != null && seen.add(group.id))
        record('first-result', {
          'source': group.id,
          'afterMs': _time.elapsedMilliseconds - start,
        });
    }
    return !strings().any((s) => s.contains('正在搜索')) &&
        _time.elapsedMilliseconds > start + 700;
  }, 26500);
  await frame(2400);
  final keys = names('caption-');
  final counters = {
    for (final s in controller.sources.where((s) => s.enabled))
      s.id: keys.where((k) => k.startsWith('caption-${s.id}-')).length,
  };
  record('search', {
    'cards': counters,
    'usingLocalProxy': controller.proxyEnabled,
    'notices': strings()
        .where(
          (s) =>
              s.length < 110 &&
              !s.contains('://') &&
              !s.contains('?') &&
              RegExp('需要登录|验证|拒绝访问|重试|超时|没有找到|请求频繁|不可用|已变更|不可访问|请稍后|地址受限')
                  .hasMatch(s),
        )
        .toSet()
        .toList(),
  });
  record('found', {
    'labels': strings()
        .where((s) => s.contains(query) && s.length < 65)
        .toList(),
  });
  await shot('search');
  if (bench != null) {
    final cards = names('compare-')
        .where((k) => !k.startsWith('compare-episode-'))
        .toList();
    record('result-actions', {
      'cards': cards.length,
      'history': controller.history.length,
    });
    if (cards.isEmpty) return;
    final button =
        cards.where((k) => k == 'compare-$id-$requested').firstOrNull ??
        cards.first;
    final mark = _log.length;
    await activate(button);
    await until(() => member('speed-test') != null, 3500);
    final widget = nodes()
        .map((e) => e.widget)
        .whereType<SpeedTestDialog>()
        .single;
    final probe = widget.probe;
    await until(() => probe.running || probe.hasRun, 3500);
    await shot('comparison-start');
    if (bench == 'cancel' && member('probe-stop') != null)
      await activate('probe-stop');
    if (bench != 'cancel' &&
        await until(
          () => visiblePlayer != null || member('probe-finished') != null,
          50000,
        ) &&
        visiblePlayer != null) {
      await shot('comparison-playing');
    }
    await until(() => member('probe-finished') != null, 125000);
    if (bench == 'retest') {
      final field = member('probe-episode')!.widget as TextField;
      field.controller!.text = first ?? '2';
      await activate('probe-run');
      await until(
        () => !probe.running && member('probe-finished') != null,
        125000,
      );
    }
    await frame(300);
    record('comparison', {
      'parallelism': probe.parallelism,
      'peakActive': probe.peakActive,
      'peakSessions': probe.peakSessions,
      'released': probe.activeCount == 0 && probe.previews.isEmpty,
      'matchedTitle':
          widget.title.replaceAll(RegExp(r'\s+'), '').toLowerCase() ==
          query.replaceAll(RegExp(r'\s+'), '').toLowerCase(),
      'episode': probe.testedEpisode,
      'ready': probe.successful,
      'stopped': probe.interrupted,
      'order': probe.displayRows.map((v) => v.manifest.id).toList(),
      'winner': probe.fastest?.manifest.id,
      'searchCalls': _log
          .skip(mark)
          .where((e) => e['stage'] == 'page-search')
          .length,
      'history': controller.history.length,
      'results': [
        for (final r in probe.rows)
          {
            'source': r.manifest.id,
            'matches': r.exactMatches,
            'selectedHit': r.selectedVideoId == r.target.hit?.videoId,
            'fromCard': keys.contains(
              'caption-${r.manifest.id}-${r.target.hit?.videoId}',
            ),
            'stage': r.stage.name,
            'firstFrameMs': r.success ? r.frameMs : null,
            'reason': r.problem,
            'line': r.line,
            'searched': r.searchMs != null,
            'slow': r.slow,
          },
      ],
    });
    await shot('comparison-result');
    if (bench == 'play' && member('play-fastest-source') != null) {
      final top = probe.fastest!;
      await activate('play-fastest-source');
      await until(
        () =>
            member('speed-test') == null &&
            (visiblePlayer != null || member('retry') != null),
        65000,
      );
      final active = visiblePlayer;
      final pos = active?.position.inMilliseconds ?? 0;
      await frame(1900);
      await controller.flush();
      final saved = controller.history.firstOrNull;
      record('winner-playback', {
        'selectedSource': saved?.sourceId == top.manifest.id,
        'selectedId': saved?.videoId == top.selectedVideoId,
        'episode': saved?.episodeId == top.resolved?.choice.episode.id,
        'line': saved?.lineId == top.resolved?.choice.line.id,
        'frame': active?.hasVisualFrame,
        'advanced': active != null && active.position.inMilliseconds > pos,
      });
      await shot('winner-playing');
      if (member('back') != null) await activate('back');
    } else {
      await activate('probe-close');
    }
    await frame(550);
    record('returned-results', {
      'rows': names('comparison-').length,
      'inSearch': member('keyword') != null,
      'detail': member('play-detail') != null,
    });
    await shot('measured-card');
    return;
  }
  final optional = env['CINE_SITE_OPTIONAL'];
  if (optional != null) {
    await activate('filter-$optional');
    await until(
      () =>
          strings().any((s) => s.contains('已切换到其他片源')) ||
          !strings().any((s) => s.contains('正在搜索')),
      24500,
    );
    await frame(480);
    record('restricted-source', {
      'restored': names('caption-')
          .any((s) => !s.startsWith('caption-$optional-')),
      'notice': strings().any((s) => s.contains('已切换到其他片源')),
      'manual': strings().any((s) => s == '去验证'),
    });
    await shot('restricted');
    return;
  }
  if (env['CINE_SITE_SEARCH_ONLY'] == '1') return;
  final candidates = keys
      .where(
        (k) =>
            k.startsWith('caption-$id-') &&
            (requested == null || k == 'caption-$id-$requested'),
      )
      .toList();
  final hit = (int.tryParse(env['CINE_SITE_HIT'] ?? '') ?? 1) - 1;
  final selected = hit < 0 || hit >= candidates.length ? null : candidates[hit];
  if (selected == null) {
    record('no-match');
    return;
  }
  await activate(selected);
  if (env['CINE_SITE_LAYOUT'] == '1') {
    await frame(330);
    await shot('detail-pending');
  }
  await until(
    () =>
        member('play-detail') != null || member('pick-other-provider') != null,
    31500,
  );
  await frame(700);
  record('detail', {
    'lines': names('line-').length,
    'info': strings().where((s) => s.contains('已选') && s.length < 70).toList(),
    'examples': names('episode-')
        .where((k) => RegExp(r'^episode-[a-zA-Z0-9_-]{1,16}$').hasMatch(k))
        .take(3)
        .toList(),
    'episodes': names('episode-').where((k) => k != 'episode-range').length,
    'rangeSelector': member('episode-range') != null,
    'canPlay': member('play-detail') != null,
    'canSave': member('pick-download') != null,
  });
  await frame(350);
  await shot('detail');
  if (env['CINE_SITE_RELOADED'] == '1') {
    record('line-reloaded', {
      'timings': names('detail-time-').length,
      'history': controller.history.length,
    });
    await shot('restored-timings');
  }
  if (env['CINE_SITE_RANGE'] == '1' && member('episode-range') != null) {
    await activate('order');
    await shot('detail-latest');
    await activate('order');
  }
  if (member('play-detail') == null || env['CINE_SITE_DETAIL_ONLY'] == '1')
    return;
  if (env['CINE_SITE_LINE_NUMBER'] case final rawLine?) {
    final choices = names('line-')
        .where((v) => RegExp(r'^line-[a-zA-Z0-9_]+$').hasMatch(v))
        .toList();
    final index = int.parse(rawLine) - 1;
    record('choose-line-number', {'count': choices.length, 'line': index + 1});
    await activate(choices[index]);
  } else if (line != null) {
    await activate('line-$line');
  }
  if (env['CINE_SITE_SAVE_CHECK'] == 'detail' && requested != null) {
    await activate('pick-download');
    await until(() => member('enqueue') != null, 4000);
    await shot('site-picker');
    final element = member('enqueue')!;
    record('download-preview', {
      'enabled': (element.widget as ButtonStyleButton).onPressed != null,
      'queued': controller.queue.items.length,
    });
    Navigator.of(element).pop(false);
    await frame(450);
    try {
      final provider = controller.registry.provider(id);
      final detail = await controller.registry.detail(id, requested);
      final l = line == null
          ? detail.lines.first
          : detail.lines.firstWhere((v) => v.id == line);
      final e = detail.episode(l.id, first ?? l.episodes.first.id);
      final job = DownloadItem(
        sourceId: id,
        videoId: requested,
        lineId: l.id,
        episodeId: e.id,
        title: detail.title,
        sourceName: provider.manifest.name,
        episodeLabel: e.title,
      );
      final grant = await controller.queue.resolve(job);
      final checkpoint = env['CINE_SITE_INSPECT_HLS'];
      if (const bool.fromEnvironment('CINEISLE_MUTED_TEST') &&
          checkpoint != null) {
        final verified = await inspectHlsResume(
          grant,
          Directory(checkpoint),
          job,
        );
        record('resume-plan', {
          'total': verified.total,
          'matching': verified.verified,
          'bytes': verified.bytes,
          'remaining': verified.total - verified.verified,
          'queued': controller.queue.items.length,
        });
        return;
      }
      final result = await describeDownload(grant);
      record('download-plan', {
        'format': grant.format,
        'parts': result.parts,
        'container': result.extension,
        'declaresDownload': provider.manifest.allowsDownload,
        'queued': controller.queue.items.length,
      });
    } on TransferFailure catch (e) {
      record('download-error', {'reason': e.code});
    }
    return;
  }
  final other = env['CINE_SITE_PROVIDER'];
  if (other != null) {
    final failure = env['CINE_SITE_FROM_ERROR'] == '1';
    if (failure) {
      await activate(first == null ? 'play-detail' : 'episode-$first');
      if (!await until(
            () =>
                member('error-change-source') != null || visiblePlayer != null,
            65000,
          ) ||
          member('error-change-source') == null) {
        record('no-failure-to-switch');
        return;
      }
      await shot('failed-source');
      await activate('error-change-source');
    } else {
      if (first != null && member('episode-$first') != null) {
        await activate('episode-$first');
        await until(
          () => visiblePlayer != null || member('retry') != null,
          64000,
        );
        await activate('back');
        await until(() => member('play-detail') != null, 4500);
        await frame(350);
      }
      await activate('switch-provider');
    }
    await until(() => names('alternate-$other-').isNotEmpty, 24000);
    await frame(400);
    await shot('other-sources');
    final candidates = names('alternate-$other-');
    record('provider-choices', {
      'count': candidates.length,
      'fromError': failure,
      'total': names('alternate-').length,
    });
    if (candidates.isEmpty) return;
    await activate(candidates.first);
    await until(() => member('play-detail') != null, 34000);
    await frame(720);
    await shot('alternative');
    final ready = member('play-detail')?.widget;
    record('provider-picked', {
      'ready': ready is ButtonStyleButton && ready.onPressed != null,
      'requestedSource': strings().any(
        (s) => s.startsWith(
          controller.sources.firstWhere((v) => v.id == other).name,
        ),
      ),
      'matched': strings().any((s) => s.startsWith('已选')),
      'repeatEpisode': strings().any(
        (s) => s.startsWith('已选') && RegExp(r'0?2集').hasMatch(s),
      ),
      'needsPick': strings().any((s) => s.contains('手动选择')),
    });
    if (ready is! ButtonStyleButton || ready.onPressed == null) return;
  }
  if (env['CINE_SITE_NUMBER'] case final wanted?) {
    final episode = int.parse(wanted);
    final matching = <String>[];
    for (final key in names('episode-')) {
      final button = member(key)?.widget;
      if (button is! FilledButton || button.child is! Text) continue;
      final label = (button.child as Text).data ?? '';
      if (episodeNumber(Episode(id: 'check', title: label)) == episode)
        matching.add(key);
    }
    record('episode-by-label', {
      'number': episode,
      'matches': matching.length,
      'hit': hit + 1,
      'hits': candidates.length,
    });
    if (matching.length != 1) throw StateError('No unique episode');
    first = matching.single.substring('episode-'.length);
  }
  final tests = env['CINE_SITE_LINES'];
  if (tests != null) await _timeLines(controller, tests, player: false);
  if (env['CINE_SITE_AFTER_TEST_LINE'] != null)
    await activate('line-${env['CINE_SITE_AFTER_TEST_LINE']}');
  if (env['CINE_SITE_TEST_ONLY'] == '1') return;
  final playMark = _log.length;
  final direct = first != null && other == null && tests == null;
  record('play-request', {'episodeTap': direct});
  final watch = Stopwatch()..start();
  await activate(direct ? 'episode-$first' : 'play-detail');
  if (direct)
    record('episode-route', {
      'onPlayer': member('stable-video') != null,
      'newDetailRequests': _log
          .skip(playMark)
          .where((e) => e['stage'] == 'page-detail')
          .length,
    });
  if (env['CINE_SITE_DELAY'] == 'index') {
    await until(
      () =>
          strings().any((s) => s.contains('累计')) ||
          visiblePlayer != null ||
          member('retry') != null,
      23000,
    );
    if (strings().any((s) => s.contains('累计'))) {
      record('cumulative-wait', {'visible': true});
      await shot('waiting-total');
    }
  }
  if (env['CINE_SITE_SKIP_WAIT'] == '1') {
    if (await until(() => member('try-next-line') != null, 13000)) {
      await shot('waiting');
      await activate('try-next-line');
    }
  }
  if (env['CINE_SITE_LAYOUT'] == '1') {
    await frame(400);
    await shot('play-pending');
  }
  await until(
    () =>
        visiblePlayer != null &&
            _log.skip(playMark).any((e) => e['stage'] == 'line-ready') ||
        member('retry') != null,
    73000,
  );
  final firstFrameMs = watch.elapsedMilliseconds;
  final player = visiblePlayer;
  final measured =
      _log
              .skip(playMark)
              .where((e) => e['stage'] == 'decoded')
              .lastOrNull?['value']
          as int?;
  if (player == null) {
    record('play-error', {
      'msSincePlay': firstFrameMs,
      'messages': strings()
          .where(
            (s) =>
                s.length <= 64 &&
                !s.contains('://') &&
                RegExp(
                  '重试|登录|验证|受限|失败|未取得|播放地址|不支持|未授权|无法|暂时|连接|申请|拒绝|媒体|播放授权不可用',
                ).hasMatch(s),
          )
          .toList(),
    });
    await shot('error');
    return;
  }
  final before = player.position.inMilliseconds;
  final episodeKeys = names('episode-');
  record('playable-indices', {
    'ids': episodeKeys
        .where((k) => RegExp(r'^episode-[a-zA-Z0-9_-]{1,16}$').hasMatch(k))
        .take(3)
        .toList(),
  });
  await frame(2000);
  final after = player.position.inMilliseconds;
  record('frame', {
    'requestedEpisode':
        !direct || controller.history.firstOrNull?.episodeId == first,
    'firstFrameMs': measured ?? firstFrameMs,
    'fromTapMs': firstFrameMs,
    'slowFromTap': isSlowFirstFrame(firstFrameMs),
    'line': _log.where((e) => e['stage'] == 'line-ready').lastOrNull?['value'],
    'slowFirstFrame': isSlowFirstFrame(measured ?? firstFrameMs),
    'beforeMs': before,
    'afterMs': after,
    'durationMs': player.duration.inMilliseconds,
    'advancing':
        after > before && player.hasVisualFrame && player.failure == null,
  });
  await shot('playing');
  if (env['CINE_SITE_EDGE'] case final at?) {
    await exerciseEdgeTimeline(int.parse(at));
    return;
  }
  if (env['CINE_SITE_SETTINGS'] == 'play') {
    await _revealControls();
    final rateMatches = strings().contains('1.5×');
    if (member('auto-next') == null && member('sound') != null) {
      await activate('sound');
    }
    final control = member('auto-next') != null;
    if (control) await activate('auto-next');
    await controller.flush();
    final persisted = PlaybackPreferences.fromJson(
      await controller.db.setting(PlaybackPreferences.storageKey),
    );
    record('settings-player', {
      'toggle': control,
      'autoNext': persisted.autoNext,
      'displayedRate': rateMatches,
      'rate': persisted.rate,
      'muted': persisted.muted,
      'gain': persisted.gain,
    });
    await shot('settings-player');
    return;
  }
  if (env['CINE_SITE_SAVE_CHECK'] == 'player') {
    await _revealControls();
    if (member('fullscreen') != null) {
      await activate('fullscreen');
      await frame(850);
    }
    await _revealControls();
    await shot('video-controls');
    await activate('download');
    await until(() => member('enqueue') != null, 4000);
    final action = member('enqueue')!;
    await shot('video-download');
    record('video-picker', {
      'enabled': (action.widget as ButtonStyleButton).onPressed != null,
      'playing': player.playing,
      'queued': controller.queue.items.length,
    });
    Navigator.of(action).pop(false);
    await frame(500);
    return;
  }
  if (env['CINE_SITE_SEEK'] case final plan?) {
    if (env['CINE_SITE_PICKER'] == '1' && member('fullscreen') != null) {
      await activate('fullscreen');
      await frame(650);
    }
    await exerciseSeeks(plan);
    return;
  }
  await _revealControls();
  if (env['CINE_SITE_PICKER'] == '1' && member('fullscreen') != null) {
    await activate('fullscreen');
    await frame(450);
  }
  if (env['CINE_SITE_ADVANCE'] != null) {
    if (Platform.isAndroid) await frame(850);
    await _revealControls();
    await _endOfEpisode(player, controller);
    return;
  }
  if (env['CINE_SITE_PICKER'] == '1' && member('episodes') != null) {
    if (Platform.isAndroid) await frame(700);
    await activate('episodes');
    record('picker', {
      'episodes': names('episode-').length,
      'lineOptions': names('player-line-')
          .where((k) => k != 'player-line-tests')
          .length,
      'captionHidden': member('window-close') == null,
    });
    await shot('episodes');
    final test = env['CINE_SITE_PLAYER_LINES'];
    if (test != null) await _timeLines(controller, test, player: true);
    if (Platform.isAndroid) await frame(200);
    final manual = env['CINE_SITE_MANUAL'];
    if (manual != null) {
      final previous = visiblePlayer;
      final position = previous?.position.inMilliseconds ?? 0;
      final from = _log
          .where((e) => e['stage'] == 'line-ready')
          .lastOrNull?['value'];
      final when = Stopwatch()..start();
      await activate('player-line-$manual');
      final manualPick = env['CINE_SITE_MANUAL_EPISODE'];
      if (manualPick != null && member('close-panel') != null) {
        record('choose-required', {'hint': strings().contains('未匹配同集，请选集')});
        await shot('manual-choose');
        await activate('episode-$manualPick');
      }
      await until(
        () =>
            visiblePlayer != null && !identical(previous, visiblePlayer) ||
            member('retry') != null ||
            _log.any((e) => e['stage'] == 'line-restored'),
        70000,
      );
      final now = visiblePlayer;
      final start = now?.position.inMilliseconds ?? 0;
      final elapsed = when.elapsedMilliseconds;
      await frame(2000);
      record('manual', {
        'from': from,
        'to': _log
            .where((e) => e['stage'] == 'line-ready')
            .lastOrNull?['value'],
        'fromTapMs': elapsed,
        'newFrame':
            now != null && !identical(previous, now) && now.hasVisualFrame,
        'beforeMs': position,
        'startMs': start,
        'advanced':
            now != null &&
            now.position.inMilliseconds > start &&
            now.failure == null,
        'fullscreen': member('window-close') == null,
      });
      await shot('manual');
      await _revealControls();
      if (env['CINE_SITE_NEXT'] != null && member('episodes') != null)
        await activate('episodes');
    }
    final basePlayer = visiblePlayer;
    final next = env['CINE_SITE_NEXT'] == 'auto'
        ? names('episode-')
              .where((k) => k != 'episode-range')
              .skip(1)
              .firstOrNull
              ?.substring('episode-'.length)
        : env['CINE_SITE_NEXT'];
    if (next != null && member('episode-$next') != null) {
      final switchTime = Stopwatch()..start();
      await activate('episode-$next');
      await until(
        () =>
            visiblePlayer != null && !identical(visiblePlayer, basePlayer) ||
            member('retry') != null,
        70000,
      );
      final changed = visiblePlayer;
      final initial = changed?.position.inMilliseconds ?? 0;
      final firstMs = switchTime.elapsedMilliseconds;
      await frame(1650);
      final different =
          changed != null &&
          !identical(changed, basePlayer) &&
          changed.hasVisualFrame &&
          changed.failure == null;
      final stamp =
          _log
                  .where((e) => e['stage'] == 'decoded')
                  .skip(1)
                  .lastOrNull?['value']
              as int?;
      record('switch', {
        'newFrame': different,
        'fromTapMs': firstMs,
        'line': _log
            .where((e) => e['stage'] == 'line-ready')
            .lastOrNull?['value'],
        if (different) 'firstFrameMs': stamp ?? firstMs,
        if (different) 'slowFirstFrame': isSlowFirstFrame(stamp ?? firstMs),
        'advanced': different && changed.position.inMilliseconds > initial,
      });
      await shot('switched');
    }
    if (member('close-panel') != null) await activate('close-panel');
    await _revealControls();
    if (member('episodes') != null && member('fullscreen') != null)
      await activate('fullscreen');
  }
  final current = visiblePlayer;
  if (current != null && current.playing) await current.playback(false);
  await frame(150);
  if (env['CINE_SITE_RESUME'] == '1') {
    await activate('back');
    await until(() => member('detail-back') != null, 4000);
    await frame(400);
    await activate('detail-back');
    await frame(430);
    await activate('nav-home');
    await frame(990);
    await shot('resume');
    await activate('nav-library');
    await frame(350);
    await shot('library');
    record('history', {
      'count': controller.history.length,
      'source': controller.history.firstOrNull?.sourceId,
      'line': controller.history.firstOrNull?.lineId,
      'episode': controller.history.firstOrNull?.episodeId,
      'hasProgress': controller.history.any((v) => v.positionMs > 0),
    });
    if (env['CINE_SITE_REOPEN'] == '1' && controller.history.isNotEmpty) {
      final saved = controller.history.first;
      final begin = _log.length;
      await activate('poster-${saved.sourceId}-${saved.videoId}');
      await until(
        () => visiblePlayer != null || member('retry') != null,
        65000,
      );
      final restored = visiblePlayer;
      final initial = restored?.position.inMilliseconds ?? 0;
      await frame(1750);
      record('resumed', {
        'fromMs': saved.positionMs,
        'positionMs': initial,
        'frame': restored != null && restored.hasVisualFrame,
        'advanced':
            restored != null &&
            restored.position.inMilliseconds > initial &&
            restored.failure == null,
        'line': _log
            .skip(begin)
            .where((e) => e['stage'] == 'line-ready')
            .lastOrNull?['value'],
        'firstFrameMs': _log
            .skip(begin)
            .where((e) => e['stage'] == 'selection-ready')
            .lastOrNull?['value'],
      });
      await shot('reopened');
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  _settings = {
    for (final e in Platform.environment.entries)
      if (e.key.startsWith('CINE_SITE_') && e.value.trim().isNotEmpty)
        e.key: e.value,
  };
  final android =
      Platform.isAndroid && const bool.fromEnvironment('CINEISLE_MUTED_TEST');
  if (android) {
    final external = await getExternalStorageDirectory();
    if (external == null) throw StateError('Missing test directory');
    final root = Directory('${external.path}/qa');
    await root.create(recursive: true);
    final settings = File('${root.path}/case.json');
    if (!await settings.exists()) {
      runApp(const SizedBox.shrink());
      return;
    }
    final data = (jsonDecode(await settings.readAsString()) as Map)
        .cast<String, String>();
    _settings = {...data, 'CINE_SITE_DIR': root.path};
  }
  final base = _settings['CINE_SITE_DIR'];
  if ((!Platform.isWindows && !android) ||
      base == null ||
      !Directory(base).isAbsolute ||
      !Directory(base).existsSync())
    throw StateError('CINE_SITE_DIR');
  _folder = Directory(base);
  final seenDomains = <String>{};
  final counts = <String, int>{};
  PublicHttp.timing = (stage, value) {
    if (stage == 'select' || stage == 'switch-select') counts.clear();
    if (counts.update(stage, (n) => n + 1, ifAbsent: () => 1) <=
        (_settings.containsKey('CINE_SITE_SEEK') ? 90 : 6)) {
      record('phase', {'stage': stage, if (value != null) 'value': value});
    }
  };
  PublicHttp.diagnostics = (event, host) {
    if (seenDomains.length < 90 && seenDomains.add('$event|$host')) {
      record(event, {'host': host});
    }
  };
  FlutterError.onError = (d) => record('flutter', {
    'type': d.exception.runtimeType.toString(),
    'overflow': d.exceptionAsString().contains('overflowed'),
  });
  WidgetsBinding.instance.platformDispatcher.onError = (e, s) {
    record('async', {
      'type': e.runtimeType.toString(),
      'classes': RegExp(r'#\d+\s+([\w.<>]+)')
          .allMatches(s.toString())
          .take(4)
          .map((m) => m[1])
          .toList(),
    });
    return true;
  };
  initializeCinePlayer();
  if (!android) {
    await windowManager.ensureInitialized();
    await WindowsFrame.configure();
    await windowManager.setMinimumSize(const Size(640, 440));
    await windowManager.hide();
  }
  final profile = await (android ? await getTemporaryDirectory() : _folder)
      .createTemp('profile-');
  try {
    if (const bool.fromEnvironment('CINEISLE_MUTED_TEST') &&
        _settings.containsKey('CINE_SITE_WEAK')) {
      await exerciseWeakNetwork(_settings['CINE_SITE_WEAK']!)
          .timeout(const Duration(seconds: 180));
      return;
    }
    if (const bool.fromEnvironment('CINEISLE_MUTED_TEST') &&
        _settings['CINE_SITE_OFFLINE'] == 'segments') {
      await exercisePieces(profile).timeout(const Duration(seconds: 150));
      return;
    }
    if (_settings['CINE_SITE_OFFLINE'] == '1' &&
        const bool.fromEnvironment('CINEISLE_MUTED_TEST')) {
      await exerciseDownloads(profile).timeout(const Duration(seconds: 145));
      return;
    }
    final shelf = const bool.fromEnvironment('CINEISLE_MUTED_TEST')
        ? int.tryParse(_settings['CINE_SITE_SHELF'] ?? '')
        : null;
    if (shelf != null && shelf > 0) {
      final fixture = File('${_folder.path}/home-sample.json');
      if (await fixture.length() > 65536)
        throw StateError('Unexpected snapshot size');
      final rows = jsonDecode(await fixture.readAsString()) as List;
      final db = CineStore.open(File('${profile.path}/cineisle.sqlite'));
      await db.ready();
      try {
        for (final row in rows.reversed.take(shelf.clamp(0, 4))) {
          await db.savePoint(WatchPoint.fromJson(row as Map<String, dynamic>));
        }
      } finally {
        await db.close();
      }
    }
    final app = await AppController.open(
      profile,
      installationDirectory: _folder,
    );
    record('layout', {
      'rejected': app.invalidPluginCount,
      'download': app.downloadPath?.endsWith('download'),
    });
    if (app.isDemo) throw StateError('demo');
    if (_settings['CINE_SITE_PROXY'] == '1') await app.setProxyEnabled(true);
    if (_settings['CINE_SITE_PROXY'] == '0') await app.setProxyEnabled(false);
    final limit = int.tryParse(_settings['CINE_SITE_PARALLEL'] ?? '');
    if (limit != null) app.setProbeParallelism(limit);
    final only = _settings['CINE_SITE_ONLY'];
    if (only != null) {
      final enabled = only.split(',');
      for (final s in app.sources) {
        if (s.enabled != enabled.contains(s.id))
          await app.setSourceEnabled(s.id, enabled.contains(s.id));
      }
    }
    final isolated = _settings['CINE_SITE_EDGE'] != null;
    runApp(
      RepaintBoundary(
        key: _root,
        child: IgnorePointer(
          ignoring: isolated,
          child: ExcludeFocus(
            excluding: isolated,
            child: CineIsleApp(bootstrap: () async => app),
          ),
        ),
      ),
    );
    if (shelf != null) {
      await until(() => member('keyword') != null, 6000);
      await until(
        () => app.history.every((item) => app.cachedCover(item) != null),
        10500,
      );
      await frame(650);
      record('shelf-check', {
        'history': app.history.length,
        'covers': app.history.where((v) => app.cachedCover(v) != null).length,
        'scope': member('hero-sources') != null,
        'cards': names('poster-').length,
      });
      await shot('home-filled');
      if (!android) {
        for (final (w, h, label) in [
          (1450, 900, 'wide'),
          (1010, 680, 'medium'),
          (640, 440, 'small'),
        ]) {
          await windowManager.setSize(Size(w.toDouble(), h.toDouble()));
          await frame(620);
          await shot('home-$label');
        }
      }
      return;
    }
    await runCheck(app).timeout(const Duration(seconds: 360));
    if (_settings['CINE_SITE_RELOAD'] == '1' ||
        _settings['CINE_SITE_SETTINGS'] != null) {
      await app.flush();
      runApp(const SizedBox.shrink());
      await frame(450);
      await app.close();
      _settings.remove('CINE_SITE_LINES');
      _settings.remove('CINE_SITE_TEST_ONLY');
      _settings['CINE_SITE_RELOADED'] = '1';
      final restored = await AppController.open(
        profile,
        installationDirectory: _folder,
      );
      runApp(
        RepaintBoundary(
          key: _root,
          child: CineIsleApp(bootstrap: () async => restored),
        ),
      );
      await runCheck(restored).timeout(const Duration(seconds: 180));
    }
  } catch (e, stack) {
    record('exception', {
      'classes': RegExp(r'#\d+\s+([\w.<>]+)')
          .allMatches(stack.toString())
          .take(6)
          .map((m) => m[1])
          .toList(),
      'type': e is SourceException ? e.code : e.runtimeType.toString(),
    });
  } finally {
    if (_settings['CINE_SITE_FRAME_ONLY'] == '1' &&
        member('window-close') != null) {
      record('close-request');
      (member('window-close')!.widget as TextButton).onPressed!();
      await Future<void>.delayed(const Duration(seconds: 3));
      record('close-did-not-exit');
    }
    runApp(const SizedBox.shrink());
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    PublicHttp.timing = null;
    PublicHttp.diagnostics = null;
    record('finished');
    if (android) {
      await SystemNavigator.pop();
    } else {
      await windowManager.close();
    }
  }
}
