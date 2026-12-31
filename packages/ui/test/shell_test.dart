import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _a = UiSource(
  id: 'a',
  name: '甲源',
  domain: 'a.example.org',
  enabled: true,
  allowsDownload: true,
);
const _b = UiSource(
  id: 'b',
  name: '乙源',
  domain: 'b.example.org',
  enabled: true,
);
const _v = UiVideo(
  sourceId: 'a',
  videoId: '42',
  title: '海岸来信',
  lineId: 'hd',
  episodeId: '377',
  episodeTitle: '第 2 集',
  positionMs: 442000,
  durationMs: 1440000,
);
const _other = UiVideo(sourceId: 'b', videoId: '42', title: '海岸来信');
const _detail = VideoDetail(
  id: '42',
  title: '海岸来信',
  lines: [
    PlayLine(
      id: 'hd',
      name: '任意原站名',
      episodes: [
        Episode(id: '367', title: '第 1 集', number: 1),
        Episode(id: '377', title: '第 2 集', number: 2),
        Episode(id: '363', title: '第 3 集', number: 3),
      ],
    ),
    PlayLine(
      id: 'alt',
      name: '备份',
      episodes: [
        Episode(id: 'q', title: '第 1 集', number: 1),
        Episode(id: 'z', title: '第 2 集', number: 2),
        Episode(id: 'k', title: '第 3 集', number: 3),
      ],
    ),
  ],
);

class _Host extends CineIsleController {
  @override
  List<UiSource> sources = [_a, _b];
  @override
  List<UiVideo> history = [_v];
  @override
  List<UiVideo> favorites = [];
  @override
  List<UiDownload> downloads = [];
  @override
  bool get canRemoveHistory => true;
  String? badge;
  @override
  String? speedLabel(String sourceId, {String? lineId}) => badge;

  bool allowExport = false;
  String? exported;
  @override
  bool get canExportLog => allowExport;
  @override
  Future<bool> exportLog(String contents) async {
    exported = contents;
    return true;
  }

  int detailCalls = 0;
  UiVideo? played;
  VideoDetail? playedDetail;
  String? error;
  List<List<Episode>> enqueued = [];
  List<UiDownloadAction> actions = [];
  final streams = <StreamController<UiSearchGroup>>[];
  final calls = <(String, String?)>[];

  @override
  Stream<UiSearchGroup> search(String keyword, {String? sourceId}) {
    calls.add((keyword, sourceId));
    final s = StreamController<UiSearchGroup>();
    streams.add(s);
    return s.stream;
  }

  @override
  Future<VideoDetail> detail(UiVideo video) async {
    detailCalls++;
    if (error != null) throw SourceException(error!);
    return _detail;
  }

  @override
  Future<void> play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
  }) async {
    played = video;
    playedDetail = detail;
  }

  @override
  Future<void> setFavorite(UiVideo video, bool favorite) async {
    favorites = favorite ? [video] : [];
    notifyListeners();
  }

  @override
  Future<void> removeHistory(UiVideo video) async {
    history.removeWhere((item) => item.sameVideo(video));
    notifyListeners();
  }

  @override
  Future<void> setSourceEnabled(String sourceId, bool enabled) async {
    sources = [
      for (final s in sources)
        s.id != sourceId
            ? s
            : UiSource(
                id: s.id,
                name: s.name,
                domain: s.domain,
                enabled: enabled,
                allowsDownload: s.allowsDownload,
              ),
    ];
    notifyListeners();
  }

  @override
  Future<void> enqueue(
    UiVideo video,
    VideoDetail detail,
    PlayLine line,
    List<Episode> episodes,
  ) async {
    enqueued.add(episodes);
    downloads.addAll(
      episodes.map(
        (e) => UiDownload(
          id: e.id,
          video: UiVideo(
            sourceId: video.sourceId,
            videoId: video.videoId,
            title: video.title,
            lineId: line.id,
            episodeId: e.id,
            episodeTitle: e.title,
          ),
          state: UiDownloadState.queued,
        ),
      ),
    );
    notifyListeners();
  }

  @override
  Future<void> downloadAction(
    BuildContext context,
    UiDownload download,
    UiDownloadAction action,
  ) async {
    actions.add(action);
  }
}

final _keyword = find.byKey(const Key('keyword'));
Finder _nav(String s) => find.byKey(ValueKey('nav-$s'));
Finder _id(String s) => find.byKey(ValueKey(s));

Future<_Host> _boot(
  WidgetTester t, {
  _Host? host,
  Size size = const Size(390, 844),
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  final app = host ?? _Host();
  await t.pumpWidget(
    MaterialApp(
      theme: cineIsleTheme(),
      home: CineIsleShell(controller: app),
    ),
  );
  await t.pumpAndSettle();
  return app;
}

Future<void> _press(WidgetTester t, Finder f) async {
  await t.ensureVisible(f);
  await t.pump();
  await t.tap(f);
  await t.pumpAndSettle();
}

Future<void> _search(WidgetTester t, String q) async {
  await t.enterText(_keyword, q);
  await t.testTextInput.receiveAction(TextInputAction.search);
  await t.pump();
}

Future<void> _detailFromHistory(WidgetTester t) async {
  await _press(t, _id('caption-a-42'));
  expect(find.text('作品详情'), findsOneWidget);
}

class _GateHost extends _Host {
  bool proceed = false, requireDetailLogin = false;
  int presentations = 0;
  final ticket = SourceException(
    'VERIFICATION_REQUIRED',
    pageUrl: Uri.parse('https://b.example.org/search?q=demo'),
  );
  @override
  bool canVerify(String id, SourceException? e) => e?.isChallenge == true;
  @override
  Future<bool> verify(
    BuildContext context,
    String id,
    SourceException e,
  ) async {
    presentations++;
    if (proceed) requireDetailLogin = false;
    return proceed;
  }

  @override
  Future<VideoDetail> detail(UiVideo v) async {
    if (requireDetailLogin)
      throw SourceException(
        'LOGIN_REQUIRED',
        pageUrl: Uri.parse('https://a.example.org/view/42'),
      );
    return super.detail(v);
  }
}

class _LongSeries extends _Host {
  @override
  Future<VideoDetail> detail(UiVideo video) async => VideoDetail(
    id: '42',
    title: video.title,
    description: List.filled(35, '海岸来信的故事。').join(),
    lines: [
      for (final line in ['hd', 'alt'])
        PlayLine(
          id: line,
          name: line,
          episodes: List.generate(
            171,
            (i) => Episode(
              id: '${line}x${171 - i}',
              title: '第 ${i + 1} 集',
              number: i + 1,
            ),
          ),
        ),
    ],
  );
}

class _Folders extends _Host {
  @override
  String get downloadPath =>
      '/storage/emulated/0/Android/data/org.cineisle.player/files/download';
  @override
  String get pluginPath =>
      '/storage/emulated/0/Android/data/org.cineisle.player/files/plugins';
  @override
  bool get supportsLocalProxy => true;
}

class _PreferencesHost extends _Folders {
  bool? proxy;
  @override
  bool get proxyEnabled => proxy == true;
  @override
  bool get canRestoreProxyDetection => proxy != null;
  @override
  Future<void> restoreProxyDetection() async {
    proxy = null;
    notifyListeners();
  }

  @override
  Future<void> setProxyEnabled(bool enabled) async {
    proxy = enabled;
    notifyListeners();
  }
}

class _ProbeHost extends _Host {
  @override
  bool get canInstall => true;
  @override
  bool get canCompareSources => true;
  @override
  Object comparisonContext = 'wifi';
  final batches = <List<UiVideo>>[];
  final episodes = <int>[];
  bool launch = false;
  bool stopped = false;
  @override
  Future<SourceComparison?> compareSources(
    BuildContext context,
    List<UiVideo> items, {
    int episode = 1,
  }) async {
    batches.add(items);
    episodes.add(episode);
    return SourceComparison(
      episode: 2,
      interrupted: stopped,
      readings: const {
        ('a', '42'): (frameMs: 15001, problem: null),
        ('b', '42'): (frameMs: 1360, problem: null),
      },
      start: launch
          ? (
              video: const UiVideo(
                sourceId: 'b',
                videoId: '42',
                title: '海岸来信',
                lineId: 'hd',
                episodeId: '377',
                episodeTitle: '第 2 集',
                manualLine: true,
              ),
              detail: _detail,
            )
          : null,
    );
  }
}

class _SourceTestHost extends _ProbeHost {
  int runs = 0;
  Map<String, double> results = const {};
  @override
  bool canTestAllSources = true;
  @override
  Map<String, double> sourceScores = const {};
  @override
  Future<void> testAllSources(BuildContext context) async {
    runs++;
    if (error != null) throw StateError(error!);
    sourceScores = results;
    notifyListeners();
  }
}

class _TapHost extends _Host {
  final gate = Completer<void>();
  int opens = 0;
  @override
  Future<void> play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
  }) async {
    opens++;
    await super.play(context, video, detail: detail);
    await gate.future;
  }
}

class _LineTestHost extends _Host {
  final measured = <String, LineTiming>{};
  final tested = <String?>[];

  @override
  bool canTestLines(String sourceId) => sourceId == 'a';
  @override
  Map<String, LineTiming> lineTimings(
    String sourceId,
    VideoDetail detail,
    LineChoice selected,
  ) => measured;
  @override
  Future<PlayLine?> testLines(
    BuildContext context,
    String sourceId,
    VideoDetail detail,
    LineChoice selected, {
    String? single,
    bool fullscreen = false,
    bool inPlayer = false,
  }) async {
    tested.add(single);
    expect(selected.episode.number, 2);
    if (single == null || single == 'hd')
      measured['hd'] = const LineTiming(5100);
    if (single == null || single == 'alt')
      measured['alt'] = const LineTiming(1050);
    return null;
  }
}

class _OtherSite extends _Host {
  bool ambiguous = false, simulateFailure = false;
  @override
  Future<VideoDetail> detail(UiVideo video) async {
    if (video.sourceId == 'a') return super.detail(video);
    return VideoDetail(
      id: video.videoId,
      title: '海岸来信',
      pluginId: 'b',
      lines: [
        PlayLine(
          id: 'other',
          name: '不同线路',
          episodes: [
            const Episode(id: '377', title: '第 1 集', number: 1),
            const Episode(id: 'other-two', title: '第02集v2'),
            if (ambiguous)
              const Episode(id: 'double', title: '第 2 集', number: 2),
          ],
        ),
      ],
    );
  }

  @override
  Future<void> playWithRecovery(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
    ValueChanged<int?>? requestAnother,
  }) async {
    if (simulateFailure) {
      requestAnother?.call(2);
      return;
    }
    await play(context, video, detail: detail);
  }
}

class _TestTransfers extends _Host {
  final queueActions = <UiQueueAction>[];
  @override
  bool get supportsQueueControls => true;
  @override
  Future<int> changeQueue(UiQueueAction action) async {
    queueActions.add(action);
    return 1;
  }
}

class _LibraryHost extends _Host {
  int clears = 0, resetTimes = 0;
  @override
  bool get canClearHistory => true;
  @override
  bool get canClearMeasurements => true;
  @override
  Future<void> clearHistory() async {
    history = [];
    clears++;
    notifyListeners();
  }

  @override
  Future<void> clearMeasurements() async {
    resetTimes++;
    notifyListeners();
  }
}

void main() {
  test(
    'log entries are bounded and do not retain a raw failure, URI or keyword',
    () {
      final log = ActivityLog();
      for (var i = 0; i < ActivityLog.limit + 32; i++) {
        log.add(ActivityKind.firstFrame, value: i);
      }
      const secret = 'https://example.org/test?token=secret-private-query';
      log.add(ActivityKind.playbackError, reason: secret);
      expect(log.entries, hasLength(ActivityLog.limit));
      expect(log.entries.first.reason, 'UNKNOWN');
      expect(
        log.snapshot().toString(),
        isNot(contains('secret-private-query')),
      );
      final copy = ActivityLog()..restore(log.snapshot());
      expect(copy.entries.first.reason, 'UNKNOWN');
      expect(copy.entries[1].value, ActivityLog.limit + 31);
      copy.setEnabled(false);
      copy.clear();
      copy.add(ActivityKind.started);
      expect(copy.entries, isEmpty);
      copy.restore({
        'entries': [
          {'k': 'downloadFailed', 't': 10000, 'r': secret},
          {'k': 'fake', 't': 40, 'r': secret},
        ],
      });
      expect(copy.entries.single.reason, 'UNKNOWN');
      expect(copy.snapshot().toString(), isNot(contains(secret)));
      log.dispose();
      copy.dispose();
    },
  );

  for (final size in const [Size(320, 568), Size(1024, 720)]) {
    testWidgets('Wi-Fi and log controls, filter and clear at $size', (t) async {
      final c = await _boot(t, size: size);
      c.activityLog.add(ActivityKind.firstFrame, value: 726);
      c.activityLog.add(
        ActivityKind.stored,
        reason: 'OFFLINE_CACHE_UNSPECIFIED',
      );
      await _press(t, _id('open-settings'));
      await _press(t, _id('settings-wifi-downloads'));
      expect(c.autoResumeWifi, false);
      await _press(t, _id('settings-logging'));
      expect(c.activityLog.enabled, false);
      await _press(t, _id('settings-view-logs'));
      expect(_id('activity-page'), findsOneWidget);
      expect(find.textContaining('726 毫秒'), findsOneWidget);
      expect(find.textContaining('未提供授权缓存期限'), findsOneWidget);
      await _press(t, _id('log-filter-download'));
      expect(find.textContaining('726 毫秒'), findsNothing);
      expect(find.textContaining('未提供授权缓存期限'), findsOneWidget);
      await _press(t, _id('activity-clear'));
      await _press(t, find.widgetWithText(FilledButton, '清空'));
      expect(c.activityLog.entries, isEmpty);
      expect(find.text('暂无日志'), findsOneWidget);
      await _press(t, _id('activity-back'));
      expect(_id('settings-page'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  for (final width in [320.0, 760.0, 1440.0]) {
    testWidgets(
      'stream an incomplete download without losing its queue controls at $width',
      (t) async {
        final c = await _boot(
          t,
          host: _Host()
            ..downloads = [
              const UiDownload(
                id: 'partial',
                video: _v,
                state: UiDownloadState.downloading,
                bytes: 100,
                totalBytes: 400,
                workers: 4,
              ),
              const UiDownload(
                id: 'held',
                video: _v,
                state: UiDownloadState.paused,
              ),
            ],
          size: Size(width, 720),
        );
        await _press(t, _nav('downloads'));
        expect(find.text('边下边播'), findsOneWidget);
        expect(find.text('继续并播放'), findsOneWidget);
        await _press(t, _id('download-partial-stream'));
        await _press(t, _id('download-held-stream'));
        await _press(t, _id('download-partial-pause'));
        expect(c.actions, [
          UiDownloadAction.stream,
          UiDownloadAction.stream,
          UiDownloadAction.pause,
        ]);
        expect(t.takeException(), isNull);
      },
    );
  }

  test('runtime reports use one trace, safe frames and bounded fields after restart', () {
    final log = ActivityLog();
    addTearDown(log.dispose);
    log.configureBuild('0.9.6', '18');
    const secret = 'https://example.org/private?access_token=never-record';
    final trace = log.trace(sourceId: 'org.example.plugin').forLine(2);
    trace.record(RuntimeStage.resolve, ms: 23, format: MediaFormat.hls);
    trace.record(
      RuntimeStage.mediaSegment,
      level: LogLevel.error,
      status: 403,
      ms: 560,
      code: 'ACCESS_DENIED',
      error: StateError(secret),
      stack: StackTrace.fromString(
        '#0  play (package:cineisle_player/src/session.dart:251:17)\n#1 $secret\n#2 (file:///C:/users/private/token.dart:1:3)',
      ),
    );
    expect(log.entries.first.frames, [
      'package:cineisle_player/src/session.dart:251:17',
    ]);
    expect(log.entries.first.traceId, log.entries.last.traceId);
    expect(log.entries.first.level, LogLevel.error);
    expect(log.export(log.entries), contains('0.9.6+18'));
    final copy = ActivityLog()..restore(log.snapshot());
    addTearDown(copy.dispose);
    expect(copy.entries.first.source, 'org.example.plugin');
    expect(copy.entries.first.status, 403);
    expect(copy.entries.first.line, 2);
    expect(copy.entries.first.ms, 560);
    expect(copy.entries.first.frames, log.entries.first.frames);
    final output = copy.export(copy.entries);
    expect(output.indexOf('resolve'), lessThan(output.indexOf('mediaSegment')));
    expect(output, isNot(contains('private')));
    expect(output, isNot(contains('never-record')));
    final old = copy.entries.first.traceId;
    copy
        .trace(sourceId: secret)
        .record(
          RuntimeStage.storageError,
          code: secret,
          status: 999,
          error: ArgumentError(secret),
          stack: StackTrace.fromString(secret),
        );
    expect(copy.entries.first.traceId, isNot(old));
    expect(copy.entries.first.source, isNull);
    expect(copy.entries.first.status, isNull);
    expect(copy.snapshot().toString(), isNot(contains('never-record')));
    copy.restore({
      'entries': [
        {'k': 'floating', 't': 102},
        {'k': 'sourceRemoved', 't': 103},
        {
          'k': 'playbackError',
          't': 104,
          'at': [secret],
          'r': secret,
          's': secret,
          'ex': secret,
        },
      ],
    });
    expect(copy.entries, hasLength(1));
    expect(copy.export(copy.entries), isNot(contains('never-record')));
    expect(copy.entries.single.reason, 'UNKNOWN');
  });

  for (final size in const [Size(320, 568), Size(1280, 720)]) {
    testWidgets('filter runtime errors and inspect one whole trace at $size', (
      t,
    ) async {
      final c = await _boot(t, host: _Host()..allowExport = true, size: size);
      final trace = c.activityLog.trace(sourceId: 'org.example.test');
      trace.record(RuntimeStage.resolve, ms: 40);
      trace
          .forLine(1)
          .record(
            RuntimeStage.playlist,
            level: LogLevel.error,
            status: 403,
            code: 'ACCESS_DENIED',
            ms: 107,
          );
      c.activityLog.trace().record(RuntimeStage.fileCheck, bytes: 345);
      await _press(t, _id('open-settings'));
      await _press(t, _id('settings-view-logs'));
      await _press(t, _id('log-level'));
      await _press(t, _id('log-level-error'));
      expect(find.text('本地文件校验'), findsNothing);
      expect(find.textContaining('HTTP 403'), findsOneWidget);
      await t.enterText(_id('log-search'), 'ACCESS_DENIED');
      await t.pumpAndSettle();
      await _press(t, _id('activity-export'));
      expect(c.exported, contains('HTTP 403'));
      expect(c.exported, isNot(contains('fileCheck')));
      expect(c.exported, isNot(contains('resolve')));
      await _press(t, find.text('播放清单响应'));
      await _press(t, _id('log-related'));
      expect(find.text('播放地址解析'), findsOneWidget);
      expect(find.text('本地文件校验'), findsNothing);
      expect(_id('log-trace-clear'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('ciphertext-only downloads do not claim verified playback', (
    t,
  ) async {
    final c = await _boot(
      t,
      host: _Host()
        ..downloads = [
          const UiDownload(
            id: 'only',
            video: _v,
            state: UiDownloadState.completed,
            encrypted: true,
            errorCode: 'OFFLINE_CACHE_UNSPECIFIED',
            bytes: 3200,
            totalBytes: 3200,
          ),
        ],
      size: const Size(320, 568),
    );
    await _press(t, _nav('downloads'));
    await _press(t, find.text('已完成 1'));
    expect(find.textContaining('离线播放未验证'), findsOneWidget);
    expect(find.text('播放'), findsNothing);
    await _press(t, find.byTooltip('校验文件'));
    await _press(t, find.text('更新授权'));
    expect(c.actions, [UiDownloadAction.verify, UiDownloadAction.resume]);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'protected media offers only local integrity checking even with no plugin',
    (t) async {
      final c = await _boot(
        t,
        host: _Host()
          ..downloads = [
            const UiDownload(
              id: 'opaque',
              video: UiVideo(
                title: '示例',
                sourceId: 'org.removed',
                videoId: 'opaque',
              ),
              state: UiDownloadState.completed,
              encrypted: true,
              errorCode: 'OFFLINE_ENCRYPTED_ONLY',
              bytes: 3200,
              totalBytes: 3200,
            ),
          ],
        size: const Size(320, 568),
      );
      await _press(t, _nav('downloads'));
      await _press(t, find.text('已完成 1'));
      expect(find.textContaining('离线播放未验证'), findsOneWidget);
      expect(find.text('播放'), findsNothing);
      expect(find.text('更新授权'), findsNothing);
      await _press(t, find.text('校验文件'));
      expect(c.actions, [UiDownloadAction.verify]);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a previously blocked partial episode offers manual retry and keeps the checkpoint',
    (t) async {
      final c = _Host()
        ..downloads = [
          const UiDownload(
            id: 'resume',
            video: _v,
            state: UiDownloadState.failed,
            errorCode: 'PROTECTED_MEDIA',
            partCount: 10,
            partsDone: 4,
            bytes: 2048,
          ),
        ];
      await _boot(t, host: c);
      await _press(t, _nav('downloads'));
      expect(find.textContaining('已保留分片'), findsOneWidget);
      expect(find.textContaining('4/10'), findsOneWidget);
      expect(c.actions, isEmpty);
      await _press(t, find.text('重试').first);
      expect(c.actions, [UiDownloadAction.resume]);
      expect(t.takeException(), isNull);
    },
  );

  for (final size in [
    const Size(320, 568),
    const Size(844, 390),
    const Size(950, 650),
    const Size(1440, 900),
  ]) {
    testWidgets('settings edit, mute, restore and return at $size', (t) async {
      final host = _PreferencesHost();
      await _boot(t, host: host, size: size);
      await _press(t, _id('open-settings'));
      expect(_id('settings-page'), findsOneWidget);
      expect(t.widget<SwitchListTile>(_id('settings-auto-next')).value, isTrue);
      expect(t.widget<SwitchListTile>(_id('settings-skip-ads')).value, isTrue);
      final headphones = _id('settings-headphone-pause');
      expect(t.widget<SwitchListTile>(headphones).value, isTrue);
      await _press(t, headphones);
      expect(host.playbackPreferences.pauseOnHeadphoneLoss, isFalse);
      await _press(t, _id('settings-skip-ads'));
      expect(host.playbackPreferences.skipAds, isFalse);
      await _press(t, _id('settings-auto-next'));
      expect(host.playbackPreferences.autoNext, isFalse);
      await _press(t, _id('settings-rate-1.5'));
      expect(host.playbackPreferences.rate, 1.5);
      final slider = _id('settings-volume');
      t.widget<Slider>(slider).onChanged!(.42);
      await t.pumpAndSettle();
      expect(find.text('42%'), findsOneWidget);
      await _press(t, _id('settings-mute'));
      expect(find.text('0%'), findsOneWidget);
      expect(host.playbackPreferences.gain, .42);
      await _press(t, _id('settings-mute'));
      expect(host.playbackPreferences.output, .42);
      await _press(t, _id('settings-parallel-4'));
      expect(host.probeParallelism, 4);
      await _press(t, _id('builtin-proxy'));
      expect(host.proxy, isTrue);
      expect(_id('settings-download-location'), findsOneWidget);
      expect(_id('settings-plugin-location'), findsOneWidget);
      await _press(t, _id('settings-back'));
      expect(_id('settings-page'), findsNothing);
      await _press(t, _id('open-settings'));
      expect(
        t.widget<SwitchListTile>(_id('settings-auto-next')).value,
        isFalse,
      );
      expect(t.widget<Slider>(slider).value, .42);
      expect(t.widget<SwitchListTile>(_id('settings-skip-ads')).value, isFalse);
      expect(t.widget<SwitchListTile>(headphones).value, isFalse);
      await _press(t, _id('settings-restore-playback'));
      await _press(t, find.text('取消'));
      expect(host.playbackPreferences.rate, 1.5);
      await _press(t, _id('settings-restore-playback'));
      await _press(
        t,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('恢复默认'),
        ),
      );
      expect(
        host.playbackPreferences.toJson(),
        const PlaybackPreferences().toJson(),
      );
      expect(host.proxy, isTrue);
      await t.pump(const Duration(seconds: 6));
      expect(host.probeParallelism, 4);
      await _press(t, _id('settings-proxy-auto'));
      expect(host.proxy, isNull);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(_id('settings-page'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('settings preserve the current result and do not search again', (
    t,
  ) async {
    final c = await _boot(t);
    await _search(t, '海岸来信');
    c.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
    await c.streams.single.close();
    await t.pumpAndSettle();
    expect(_id('poster-a-42'), findsOneWidget);
    await _press(t, _id('open-settings'));
    expect(_id('builtin-proxy'), findsNothing);
    expect(_id('settings-plugin-location'), findsNothing);
    await _press(t, _id('settings-rate-0.75'));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(_id('poster-a-42'), findsOneWidget);
    expect(c.playbackPreferences.rate, .75);
    expect(c.calls, hasLength(1));
  });

  testWidgets(
    'stop retains completed cards, resume asks only the missing plugin',
    (t) async {
      final c = await _boot(t, size: const Size(320, 700));
      await _search(t, '海岸来信');
      c.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      await t.pump();
      await t.pump(const Duration(milliseconds: 150));
      await t.tap(_id('stop-pending-search'));
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(_id('poster-a-42'), findsOneWidget);
      expect(find.textContaining('已停止等待'), findsOneWidget);
      c.streams.first.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      expect(c.streams.first.hasListener, isFalse);
      unawaited(c.streams.first.close());
      await t.pump();
      expect(_id('poster-b-42'), findsNothing);
      await t.tap(_id('resume-pending-search'));
      await t.pump();
      expect(c.calls.last, ('海岸来信', 'b'));
      expect(_id('poster-a-42'), findsOneWidget);
      c.streams.last.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.last.close();
      await t.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 5),
      );
      expect(_id('poster-b-42'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'search results have no search-only mode and keep all enabled sources',
    (t) async {
      final c = await _boot(t);
      await _search(t, '海岸来信');
      c.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      c.streams.single.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.single.close();
      await t.pumpAndSettle();
      expect(_id('hide-search-only'), findsNothing);
      expect(find.text('仅检索'), findsNothing);
      expect(_id('poster-a-42'), findsOneWidget);
      expect(_id('poster-b-42'), findsOneWidget);
      expect(c.calls, hasLength(1));
    },
  );

  testWidgets(
    'completed items offer the verified next episode on home while library shows the actual episode',
    (t) async {
      const done = UiVideo(
        sourceId: 'a',
        videoId: '42',
        title: '测试作品',
        completed: true,
        lineId: 'hd',
        episodeId: '367',
        episodeTitle: '第01集',
        next: (id: '377', title: '第02集', number: 2),
      );
      final c = _Host()..history = [done];
      await _boot(t, host: c, size: const Size(1280, 820));
      expect(find.textContaining('第02集'), findsWidgets);
      await _press(t, _id('poster-a-42'));
      expect(c.played?.episodeId, '377');
      expect(c.played?.suggestedNumber, 2);
      expect(c.played?.positionMs, 0);
      expect(c.history.single.episodeId, '367');
      await _press(t, _nav('library'));
      expect(find.textContaining('第01集'), findsWidgets);
      expect(find.textContaining('第02集'), findsNothing);
    },
  );

  testWidgets(
    'local history filtering and clearing never searches a website or edits favorites',
    (t) async {
      const finished = UiVideo(
        sourceId: 'b',
        videoId: '2',
        title: '月亮山',
        completed: true,
      );
      final host = _LibraryHost()
        ..history = [_v, finished]
        ..favorites = [finished];
      await _boot(t, host: host, size: const Size(320, 660));
      await _press(t, _nav('library'));
      await _press(t, _id('filter-library'));
      await t.enterText(_id('library-filter'), '月亮');
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsNothing);
      expect(_id('poster-b-2'), findsOneWidget);
      await t.enterText(_id('library-filter'), '');
      await t.pump();
      await _press(t, _id('library-watching'));
      expect(_id('poster-a-42'), findsOneWidget);
      expect(_id('poster-b-2'), findsNothing);
      expect(host.calls, isEmpty);
      await _press(t, _id('clear-history'));
      await _press(t, find.text('取消'));
      expect(host.clears, 0);
      expect(host.history.length, 2);
      await _press(t, _id('clear-history'));
      await _press(t, find.text('清空历史'));
      expect(host.clears, 1);
      expect(host.history, isEmpty);
      expect(host.favorites, [finished]);
      expect(host.resetTimes, 0);
      expect(host.calls, isEmpty);
    },
  );
  testWidgets(
    'resume still opens a completed local file after removal of the source',
    (t) async {
      final host = _LibraryHost()
        ..sources = [_b]
        ..downloads = [
          const UiDownload(
            id: 'offline',
            video: _v,
            state: UiDownloadState.completed,
          ),
        ];
      await _boot(t, host: host, size: const Size(1280, 860));
      await _press(t, _nav('library'));
      await _press(t, _id('filter-library'));
      await _press(t, _id('library-local'));
      await _press(t, _id('poster-a-42'));
      expect(host.played?.sourceId, 'a');
      expect(host.played?.episodeId, '377');
      expect(host.calls, isEmpty);
      await _press(t, _nav('sources'));
      await _press(t, _id('clear-measurements'));
      await _press(t, find.text('清除记录'));
      expect(host.resetTimes, 1);
      expect(host.history.length, 1);
      expect(host.downloads.length, 1);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'alternate picker reuses results, preserves season and never reuses a foreign progress key',
    (t) async {
      final c = _OtherSite()..badge = '流畅';
      await _boot(t, host: c);
      await _search(t, '海岸来信');
      c.streams.single.add(
        const UiSearchGroup(
          sourceId: 'a',
          items: [
            _v,
            UiVideo(sourceId: 'a', videoId: 'same-site', title: '海岸来信'),
          ],
        ),
      );
      c.streams.single.add(
        const UiSearchGroup(
          sourceId: 'b',
          items: [
            _other,
            UiVideo(sourceId: 'b', videoId: '98', title: '海岸来信 第二季'),
          ],
        ),
      );
      await c.streams.single.close();
      await t.pumpAndSettle();
      await _detailFromHistory(t);
      await _press(t, _id('switch-provider'));
      expect(_id('alternate-b-42'), findsOneWidget);
      expect(_id('alternate-b-98'), findsNothing);
      expect(_id('alternate-a-same-site'), findsNothing);
      expect(
        find.descendant(of: _id('alternate-b-42'), matching: find.text('流畅')),
        findsOneWidget,
      );
      expect(c.calls.length, 1);
      await _press(t, _id('alternate-b-42'));
      expect(find.textContaining('已选第02集v2'), findsOneWidget);
      await _press(t, _id('play-detail'));
      expect(c.played?.sourceId, 'b');
      expect(c.played?.episodeId, 'other-two');
      expect(c.played?.lineId, 'other');
      expect(c.played?.positionMs, 0);
      expect(c.history.single.positionMs, 442000);
    },
  );
  testWidgets(
    'switching provider does not query gated sites or the failing provider again',
    (t) async {
      final c = _OtherSite()
        ..sources = [
          _a,
          const UiSource(
            id: 'c',
            name: '丙源',
            domain: 'c.example.org',
            autoSearch: false,
            enabled: true,
          ),
        ];
      await _boot(t, host: c, size: const Size(320, 600));
      await _detailFromHistory(t);
      await _press(t, _id('switch-provider'));
      expect(c.calls, isEmpty);
      expect(find.textContaining('其他片源需要单独搜索'), findsOneWidget);
      expect(
        t.widget<IconButton>(_id('refresh-alternatives')).onPressed,
        isNull,
      );
      await _press(t, _id('close-alternatives'));
      expect(c.played, isNull);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'playback recovery offers alternatives but ambiguous numbering requires selection',
    (t) async {
      final c = _OtherSite()
        ..ambiguous = true
        ..simulateFailure = true;
      await _boot(t, host: c, size: const Size(320, 620));
      await _detailFromHistory(t);
      await t.tap(_id('play-detail'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(c.calls, [('海岸来信', 'b')]);
      c.streams.single.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.single.close();
      await t.pumpAndSettle();
      await _press(t, _id('alternate-b-42'));
      expect(find.textContaining('未能确认第 2 集'), findsOneWidget);
      expect(t.widget<FilledButton>(_id('play-detail')).onPressed, isNull);
      c.simulateFailure = false;
      await _press(t, _id('episode-other-two'));
      expect(c.played?.episodeId, 'other-two');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'download controls expose queue actions, active transfer estimate and local filter',
    (t) async {
      final c = _TestTransfers()
        ..downloads = [
          for (int i = 0; i < 8; i++)
            UiDownload(
              id: '$i',
              video: UiVideo(sourceId: 'a', videoId: '$i', title: '测试作品$i'),
              state: i == 0
                  ? UiDownloadState.downloading
                  : i == 1
                  ? UiDownloadState.failed
                  : UiDownloadState.paused,
              bytes: 1024,
              totalBytes: 4096,
              bytesPerSecond: i == 0 ? 1024 : 0,
              secondsLeft: i == 0 ? 3 : null,
            ),
        ];
      await _boot(t, host: c, size: const Size(320, 740));
      await _press(t, _nav('downloads'));
      expect(find.textContaining('约 3 秒'), findsOneWidget);
      for (final a in UiQueueAction.values) {
        await _press(t, _id('queue-${a.name}'));
      }
      expect(c.queueActions, UiQueueAction.values);
      await t.enterText(_id('download-filter'), '作品7');
      await t.pump();
      expect(find.text('测试作品7'), findsOneWidget);
      expect(find.text('测试作品0'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  for (final size in [const Size(320, 640), const Size(1280, 720)]) {
    testWidgets(
      'detail shows first frames and selects the fastest, but honors a manual choice at $size',
      (t) async {
        final host = _LineTestHost();
        await _boot(t, host: host, size: size);
        await _detailFromHistory(t);
        expect(_id('detail-time-hd'), findsNothing);
        await _press(t, _id('detail-line-tests'));
        expect(find.text('5.100 秒'), findsOneWidget);
        expect(find.text('1.050 秒'), findsOneWidget);
        await _press(t, _id('play-detail'));
        expect(host.played?.lineId, 'alt');
        expect(host.played?.episodeId, 'z');
        expect(host.played?.positionMs, 442000);
        expect(host.played?.manualLine, false);
        await _press(t, _id('line-hd'));
        await _press(t, _id('detail-probe-alt'));
        await _press(t, _id('play-detail'));
        expect(host.tested, [null, 'alt']);
        expect(host.played?.lineId, 'hd');
        expect(host.played?.manualLine, true);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final size in [
    const Size(320, 568),
    const Size(760, 500),
    const Size(1280, 720),
  ]) {
    testWidgets('search cards stay fixed while providers scroll at $size', (
      t,
    ) async {
      final app = _ProbeHost();
      await _boot(t, host: app, size: size);
      await _search(t, '海岸');
      app.streams.single.add(
        const UiSearchGroup(
          sourceId: 'a',
          items: [
            _v,
            UiVideo(sourceId: 'a', videoId: 'second', title: '海岸来信'),
            UiVideo(sourceId: 'a', videoId: 'other', title: '海岸来信 第二季'),
          ],
        ),
      );
      await t.pump();
      await t.pump();
      final card = _id('match-card-海岸来信');
      final height = t.getSize(card).height;
      app.streams.single.add(
        UiSearchGroup(
          sourceId: 'b',
          items: [
            for (var i = 0; i < 12; i++)
              UiVideo(sourceId: 'b', videoId: 'v$i', title: '海岸来信'),
          ],
        ),
      );
      await app.streams.single.close();
      await t.pumpAndSettle();
      expect(t.getSize(card).height, height);
      expect(t.getSize(_id('match-card-海岸来信第二季')).height, height);
      final list = _id('match-sources-海岸来信');
      await t.ensureVisible(list);
      await t.pumpAndSettle();
      final fixed = [
        card,
        _id('poster-a-42'),
        _id('compare-a-42'),
        find.text('海岸来信').first,
      ];
      final before = fixed.map(t.getTopLeft).toList();
      final first = t.getTopLeft(_id('caption-a-42'));
      await t.drag(list, const Offset(0, -380));
      await t.pumpAndSettle();
      expect(t.getTopLeft(_id('caption-a-42')).dy, lessThan(first.dy));
      expect(fixed.map(t.getTopLeft), orderedEquals(before));
      await t.ensureVisible(_id('caption-b-v11'));
      await t.pumpAndSettle();
      expect(_id('caption-b-v11').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    });
    testWidgets(
      'two matching search results compare in place and show their own measured times at $size',
      (t) async {
        final app = _ProbeHost();
        await _boot(t, host: app, size: size);
        await _search(t, '海岸');
        app.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
        await t.pump();
        expect(_id('compare-a-42'), findsNothing);
        app.streams.single.add(
          const UiSearchGroup(sourceId: 'b', items: [_other]),
        );
        await app.streams.single.close();
        await t.pumpAndSettle();
        await _press(t, _id('compare-a-42'));
        expect(app.calls, hasLength(1));
        expect(app.detailCalls, 0);
        expect(app.played, isNull);
        expect(app.batches.single, [_v, _other]);
        expect(app.episodes, [1]);
        expect(find.text('15.001 秒 · 缓慢'), findsOneWidget);
        expect(find.text('1.360 秒 · 最快'), findsOneWidget);
        expect(find.text('第 2 集 · 首帧'), findsOneWidget);
        app.launch = true;
        await _press(t, _id('compare-a-42'));
        expect(app.episodes, [1, 2]);
        expect(app.played?.sourceId, 'b');
        expect(app.played?.episodeId, '377');
        expect(app.played?.manualLine, isTrue);
        expect(app.playedDetail, same(_detail));
        expect(app.detailCalls, 0);
        app.comparisonContext = 'mobile';
        app.notifyListeners();
        await t.pumpAndSettle();
        expect(_id('comparison-b-42'), findsNothing);
        await _press(t, _nav('sources'));
        expect(_id('test-source-a'), findsNothing);
        expect(_id('test-all'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'only the first version gets a reading and only this work participates, with no ratings for a stopped probe',
    (t) async {
      final app = _ProbeHost()
        ..stopped = true
        ..sources = [
          _a,
          _b,
          const UiSource(
            id: 'only',
            name: '已禁用',
            domain: 'c.example.org',
            enabled: false,
          ),
        ];
      await _boot(t, host: app, size: const Size(320, 640));
      await _search(t, '海岸');
      app.streams.single.add(
        const UiSearchGroup(
          sourceId: 'a',
          items: [
            _v,
            UiVideo(sourceId: 'a', videoId: '99', title: '海岸来信'),
            UiVideo(sourceId: 'a', videoId: 'other', title: '海岸来信 第二季'),
          ],
        ),
      );
      app.streams.single.add(
        const UiSearchGroup(sourceId: 'b', items: [_other]),
      );
      app.streams.single.add(
        const UiSearchGroup(
          sourceId: 'only',
          items: [UiVideo(sourceId: 'only', videoId: 'cd', title: '海岸来信')],
        ),
      );
      await app.streams.single.close();
      await t.pumpAndSettle();
      await _press(t, _id('compare-a-42'));
      expect(app.batches.single.map((v) => v.videoId), ['42', '99', '42']);
      expect(_id('comparison-a-42'), findsOneWidget);
      expect(_id('comparison-a-99'), findsNothing);
      expect(_id('comparison-only-cd'), findsNothing);
      expect(_id('compare-a-other'), findsNothing);
      expect(find.textContaining('最快'), findsNothing);
      expect(find.textContaining('已停止'), findsOneWidget);
      await _search(t, '其他');
      app.streams.last.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      app.streams.last.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await app.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('comparison-a-42'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'two versions of one plugin and a stale disabled result cannot be compared',
    (t) async {
      final app = _ProbeHost()
        ..sources = [
          _a,
          const UiSource(
            id: 'b',
            name: '已禁用',
            domain: 'b.example.org',
            enabled: false,
          ),
        ];
      await _boot(t, host: app);
      await _search(t, '海岸');
      app.streams.single.add(
        const UiSearchGroup(
          sourceId: 'a',
          items: [
            _v,
            UiVideo(sourceId: 'a', videoId: '90', title: '海岸来信'),
          ],
        ),
      );
      app.streams.single.add(
        const UiSearchGroup(sourceId: 'b', items: [_other]),
      );
      await app.streams.single.close();
      await t.pumpAndSettle();
      expect(_id('compare-a-42'), findsNothing);
      expect(_id('caption-b-42'), findsNothing);
      expect(app.played, isNull);
      expect(_id('play-detail'), findsNothing);
    },
  );
  testWidgets(
    'tapping an already highlighted episode plays exactly once with the correct resume position',
    (t) async {
      final app = _TapHost();
      await _boot(t, host: app);
      await _detailFromHistory(t);
      final f = _id('episode-377');
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.tap(f);
      await t.pump();
      expect(app.opens, 1);
      expect(app.played?.episodeId, '377');
      expect(app.played?.positionMs, 442000);
      expect(app.detailCalls, 1);
      app.gate.complete();
      await t.pumpAndSettle();
      await _press(t, _id('episode-363'));
      expect(app.opens, 2);
      expect(app.played?.positionMs, 0);
      expect(app.played?.episodeId, '363');
      expect(app.detailCalls, 1);
    },
  );

  testWidgets('long paths keep the leaf visible and copy the whole value', (
    t,
  ) async {
    final app = _Folders();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    String? copied;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await _boot(t, host: app, size: const Size(320, 720));
    for (final (page, key, title, path) in [
      ('sources', 'plugin-location', '插件目录', app.pluginPath),
      ('downloads', 'download-location', '保存位置', app.downloadPath),
    ]) {
      await _press(t, _nav(page));
      final shown = t.widget<Text>(_id(key)).data!;
      expect(shown, endsWith(path.split('/').last));
      expect(shown.length, lessThan(path.length));
      await _press(t, find.byTooltip('复制$title'));
      expect(copied, path);
    }
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'search shows source progress and no premature zero-result state',
    (t) async {
      final c = await _boot(t, size: const Size(320, 680));
      await _search(t, '测试片名');
      expect(_id('search-pending'), findsOneWidget);
      expect(find.text('搜索结果 · 0'), findsNothing);
      c.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      await t.pump();
      expect(_id('search-pending'), findsNothing);
      expect(_id('caption-a-42'), findsOneWidget);
      await c.streams.single.close();
      await t.pumpAndSettle();
    },
  );

  testWidgets('narrow source rows keep edition numbers visible and distinct', (
    t,
  ) async {
    final c = await _boot(t, size: const Size(320, 710));
    await _search(t, '海岸');
    c.streams.single.add(
      const UiSearchGroup(
        sourceId: 'a',
        items: [
          _v,
          UiVideo(
            sourceId: 'a',
            videoId: '43',
            title: '海岸来信',
            remark: '第 12 集',
          ),
          UiVideo(sourceId: 'a', videoId: '44', title: '海岸来信 第二季'),
        ],
      ),
    );
    c.streams.single.add(const UiSearchGroup(sourceId: 'b'));
    await c.streams.single.close();
    await t.pumpAndSettle();
    expect(find.text('版本 1'), findsOneWidget);
    expect(find.text('版本 2'), findsOneWidget);
    expect(_id('caption-a-42'), findsOneWidget);
    expect(_id('caption-a-43'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('network failure is distinct from an empty search result', (
    t,
  ) async {
    final c = await _boot(t, size: const Size(320, 680));
    await _search(t, '测试片名');
    c.streams.single
      ..add(const UiSearchGroup(sourceId: 'a', errorCode: 'UNAVAILABLE'))
      ..add(const UiSearchGroup(sourceId: 'b', errorCode: 'TIMEOUT'));
    await c.streams.single.close();
    await t.pumpAndSettle();
    expect(find.textContaining('请检查网络'), findsOneWidget);
    expect(find.text('搜索结果 · 0'), findsNothing);
    expect(find.text('没有找到相关影片'), findsNothing);
    expect(find.text('重试'), findsNWidgets(2));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'large text and long episode list keep mobile controls accessible',
    (t) async {
      t.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final app = _LongSeries();
      await _boot(t, host: app, size: const Size(320, 700));
      await _detailFromHistory(t);
      await _press(t, _id('episode-range'));
      await _press(t, _id('range-2'));
      expect(find.text('61–90 集'), findsOneWidget);
      expect(_id('detail-actions'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  for (final size in [const Size(320, 680), const Size(1280, 790)]) {
    testWidgets('long episode ranges restore and preserve selection at $size', (
      t,
    ) async {
      final host = _LongSeries()
        ..history = [
          const UiVideo(
            sourceId: 'a',
            videoId: '42',
            title: '海岸来信',
            lineId: 'hd',
            episodeId: 'hdx111',
            episodeTitle: '第 61 集',
            positionMs: 442000,
            durationMs: 1440000,
          ),
        ];
      await _boot(t, host: host, size: size);
      await _detailFromHistory(t);
      expect(find.text('61–90 集'), findsOneWidget);
      expect(find.text('续播'), findsOneWidget);
      await _press(t, _id('read-description'));
      expect(find.text('剧情简介'), findsOneWidget);
      await _press(t, find.text('关闭'));
      await _press(t, _id('episode-range'));
      await _press(t, _id('range-1'));
      expect(find.text('31–60 集'), findsOneWidget);
      await _press(t, _id('play-detail'));
      expect(host.played?.episodeId, 'hdx111');
      await _press(t, _id('order'));
      expect(find.text('151–171 集'), findsOneWidget);
      await _press(t, _id('episode-hdx1'));
      expect(host.played?.episodeId, 'hdx1');
      await _press(t, _id('line-alt'));
      expect(find.text('151–171 集'), findsOneWidget);
      await _press(t, _id('play-detail'));
      expect(host.played?.episodeId, 'altx1');
      expect(host.played?.positionMs, 0);
      expect(t.takeException(), isNull);
    });
  }
  test('range labels do not invent numbers for specials and gaps', () {
    final items = List.generate(
      61,
      (i) => Episode(id: 'k$i', title: 'e$i', number: i == 3 ? null : 100 + i),
    );
    final ranges = EpisodeRanges(items);
    expect(ranges.label(0), '1–30 项');
    expect(ranges.label(1), '130–159 集');
    expect(ranges.label(2), '第 160 集');
    expect(EpisodeRanges(items.take(40).toList()).end(0), 40);
  });

  testWidgets(
    'empty install shows install action and no sample titles or search box',
    (t) async {
      final c = _Host()
        ..sources = []
        ..history = [];
      await _boot(t, host: c);
      expect(find.byKey(const Key('enable-sources')), findsOneWidget);
      expect(find.byKey(const Key('keyword')), findsNothing);
      expect(find.text('海岸来信'), findsNothing);
      await _press(t, find.byKey(const Key('enable-sources')));
      expect(find.text('暂未安装片源'), findsOneWidget);
    },
  );
  testWidgets(
    'selecting an on-demand source that asks for verification continues on available sources',
    (t) async {
      final c = _GateHost()
        ..sources = [
          _a,
          const UiSource(
            id: 'b',
            name: '乙源',
            domain: 'b.example.org',
            enabled: true,
            autoSearch: false,
          ),
        ];
      await _boot(t, host: c, size: const Size(1100, 800));
      await _search(t, '样本');
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      await c.streams.first.close();
      await t.pumpAndSettle();
      expect(find.textContaining('正在搜索'), findsNothing);
      await t.tap(find.text('乙源 · 按需'));
      await t.pump();
      expect(c.calls.last, ('样本', 'b'));
      c.streams.last.add(
        UiSearchGroup(
          sourceId: 'b',
          errorCode: c.ticket.code,
          challenge: c.ticket,
        ),
      );
      await t.pump();
      await t.pump();
      // The earlier automatic group is already complete. It must return
      // immediately without asking the same plugin for the same query.
      expect(c.calls, [('样本', null), ('样本', 'b')]);
      expect(_id('poster-a-42'), findsOneWidget);
      expect(c.presentations, 0);
      await c.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsOneWidget);
    },
  );
  testWidgets(
    'same-title groups keep each source addressable and seasons apart',
    (t) async {
      final third = const UiVideo(
        sourceId: 'b',
        videoId: '98',
        title: '海岸来信 第二季',
      );
      final c = await _boot(t, size: const Size(1280, 720));
      await _search(t, '海岸来信');
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      c.streams.first.add(UiSearchGroup(sourceId: 'b', items: [_other, third]));
      await c.streams.first.close();
      await t.pumpAndSettle();
      expect(find.text('搜索结果 · 2 组'), findsOneWidget);
      expect(find.text('海岸来信 第二季'), findsOneWidget);
      expect(_id('caption-a-42'), findsOneWidget);
      expect(_id('caption-b-42'), findsOneWidget);
      await _press(t, _id('caption-b-42'));
      await _press(t, _id('play-detail'));
      expect(c.played?.sourceId, 'b');
      expect(c.played?.videoId, '42');
    },
  );
  testWidgets(
    'manual verification waits for consent then retries only the source that failed',
    (t) async {
      final c = _GateHost();
      await _boot(t, host: c);
      await _search(t, '样本');
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      c.streams.first.add(
        UiSearchGroup(
          sourceId: 'b',
          errorCode: c.ticket.code,
          challenge: c.ticket,
        ),
      );
      await c.streams.first.close();
      await t.pumpAndSettle();
      expect(c.presentations, 0);
      await _press(t, find.text('去验证'));
      expect(c.presentations, 1);
      expect(c.calls, hasLength(1));
      expect(_id('poster-a-42'), findsOneWidget);
      c.proceed = true;
      await t.tap(find.text('去验证'));
      await t.pump();
      expect(c.calls, [('样本', null), ('样本', 'b')]);
      c.streams.last.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsOneWidget);
      expect(_id('poster-b-42'), findsOneWidget);
      expect(find.text('去验证'), findsNothing);
    },
  );
  testWidgets(
    'challenge can start while other searches finish without discarding late results',
    (t) async {
      final c = _GateHost()..proceed = true;
      await _boot(t, host: c);
      await _search(t, '样本');
      c.streams.first.add(
        UiSearchGroup(
          sourceId: 'b',
          errorCode: c.ticket.code,
          challenge: c.ticket,
        ),
      );
      await t.pump();
      await t.tap(find.text('去验证'));
      await t.pump();
      expect(c.calls, hasLength(1));
      expect(c.streams.first.hasListener, isTrue);
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      await c.streams.first.close();
      await t.pump();
      expect(c.calls.last, ('样本', 'b'));
      await c.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsOneWidget);
    },
  );
  testWidgets(
    'detail login cancellation keeps the user on the original title',
    (t) async {
      final c = _GateHost()..requireDetailLogin = true;
      await _boot(t, host: c);
      await _detailFromHistory(t);
      await _press(t, find.text('去登录'));
      expect(c.detailCalls, 0);
      expect(find.text('去登录'), findsOneWidget);
      c.proceed = true;
      await _press(t, find.text('去登录'));
      expect(c.detailCalls, 1);
      expect(_id('play-detail'), findsOneWidget);
    },
  );
  testWidgets(
    'source catalog opens without querying other sources on a narrow screen',
    (t) async {
      final c = _Host()
        ..sources = [
          const UiSource(
            id: 'b',
            name: '日本动画经典',
            domain: 'animation.filmarchives.jp',
            enabled: true,
            catalogSize: 15,
          ),
          _a,
        ];
      await _boot(t, host: c, size: const Size(340, 760));
      await _press(t, _nav('sources'));
      await t.tap(find.text('查看片单'));
      await t.pump();
      expect(c.calls, [('日本动画经典', 'b')]);
      c.streams.single.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.single.close();
      await t.pumpAndSettle();
      expect(_id('poster-b-42'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'a homepage scope choice is local until submit and restricts the query to that source',
    (t) async {
      final c = await _boot(t, size: const Size(390, 800));
      await _press(t, _id('hero-sources'));
      await _press(t, _id('scope-b'));
      expect(c.calls, isEmpty);
      await t.enterText(_keyword, '海岸来信');
      await t.tap(_id('submit-search'));
      await t.pump();
      expect(c.calls, [('海岸来信', 'b')]);
      await c.streams.single.close();
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
    },
  );
  for (final size in [
    const Size(320, 620),
    const Size(880, 660),
    const Size(1024, 690),
    const Size(1512, 900),
  ]) {
    testWidgets(
      'home lead, four continuing items and non-duplicate favorites at $size',
      (t) async {
        final c = _Host()
          ..badge = '流畅'
          ..history = [
            _v,
            for (int i = 1; i <= 3; i++)
              UiVideo(
                sourceId: 'a',
                videoId: 'v$i',
                title: '这是一个很长的片名，应该正确截断 $i',
                episodeTitle: '第 42 集',
                episodeId: 'e',
                positionMs: 60000,
                durationMs: 200000,
              ),
          ]
          ..favorites = [_v, _other];
        await _boot(t, size: size, host: c);
        expect(_id('poster-a-42'), findsOneWidget);
        expect(_id('home-favorite-a-42'), findsNothing);
        expect(_id('home-favorite-b-42'), findsOneWidget);
        expect(find.text('流畅'), findsNWidgets(4));
        expect(c.calls, isEmpty);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'few download choices fit their content on desktop, full selection still works',
    (t) async {
      final c = await _boot(t, size: const Size(1280, 900));
      await _detailFromHistory(t);
      await _press(t, _id('pick-download'));
      expect(t.getSize(find.byType(BottomSheet)).height, lessThan(415));
      expect(find.textContaining('最多 4 路并发'), findsOneWidget);
      await _press(t, _id('select-all'));
      await _press(t, _id('enqueue'));
      expect(c.enqueued.single, hasLength(3));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'home is empty without history and no fallback records are invented',
    (t) async {
      final c = await _boot(t, host: _Host()..history = []);
      expect(find.text('今天看什么？'), findsOneWidget);
      expect(find.text('继续观看'), findsNothing);
      expect(find.text('海岸来信'), findsNothing);
      expect(c.calls, isEmpty);
    },
  );
  testWidgets(
    'home uses separate resume and detail targets without repeated action rows',
    (t) async {
      final c = await _boot(t);
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('7:22'), findsOneWidget);
      expect(find.text('续播'), findsNothing);
      expect(find.text('下载'), findsOneWidget);
      await _press(t, _id('poster-a-42'));
      expect(c.played?.episodeId, '377');
      expect(c.played?.positionMs, 442000);
      expect(c.detailCalls, 0);
      await _detailFromHistory(t);
      expect(c.detailCalls, 1);
      expect(find.text('续播'), findsOneWidget);
      expect(find.text('线路 1'), findsOneWidget);
      expect(find.text('任意原站名'), findsNothing);
    },
  );
  testWidgets(
    'parallel search keeps first source visible and isolates challenge and retry',
    (t) async {
      final c = await _boot(t);
      await t.enterText(_keyword, '样本');
      await t.pump();
      expect(c.calls, isEmpty);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
      expect(c.calls, [('样本', null)]);
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v, _v]));
      await t.pump();
      expect(_id('poster-a-42'), findsOneWidget);
      expect(find.textContaining('正在搜索'), findsOneWidget);
      c.streams.first.add(
        const UiSearchGroup(sourceId: 'b', errorCode: 'VERIFICATION_REQUIRED'),
      );
      await c.streams.first.close();
      await t.pumpAndSettle();
      expect(find.textContaining('需要验证'), findsOneWidget);
      await t.tap(find.text('重试'));
      await t.pump();
      expect(c.calls.last, ('样本', 'b'));
      expect(_id('poster-a-42'), findsOneWidget);
      c.streams.last.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      await c.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsOneWidget);
      expect(_id('poster-b-42'), findsOneWidget);
      await _press(t, find.widgetWithText(FilledButton, '乙源'));
      expect(_id('poster-a-42'), findsNothing);
      await _press(t, _id('poster-b-42'));
      expect(_id('pick-download'), findsNothing);
      expect(c.played, isNull);
    },
  );
  testWidgets(
    'new search cancels the prior subscription; stale results cannot replace fresh ones',
    (t) async {
      final c = await _boot(t);
      await _search(t, '旧搜索');
      await _search(t, '新搜索');
      expect(c.streams.first.hasListener, isFalse);
      c.streams.first.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      c.streams.last.add(const UiSearchGroup(sourceId: 'b', items: [_other]));
      c.streams.last.add(const UiSearchGroup(sourceId: 'a'));
      await c.streams.last.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsNothing);
      expect(_id('poster-b-42'), findsOneWidget);
      await _press(t, find.text('清空'));
      expect(find.text('今天看什么？'), findsOneWidget);
    },
  );
  testWidgets(
    'line switch resolves matching episode number, preserves opaque IDs and resets progress',
    (t) async {
      final c = await _boot(t);
      await _detailFromHistory(t);
      await _press(t, _id('line-alt'));
      await _press(t, _id('play-detail'));
      expect(c.played?.episodeId, 'z');
      expect(c.played?.lineId, 'alt');
      expect(c.played?.positionMs, 0);
      expect(c.playedDetail?.id, '42');
      await _press(t, _id('order'));
      expect(
        t.getTopLeft(_id('episode-k')).dx,
        lessThan(t.getTopLeft(_id('episode-q')).dx),
      );
      await _press(t, _id('episode-k'));
      expect(c.played?.episodeId, 'k');
      await _press(t, _id('favorite'));
      expect(c.favorites.single.videoId, '42');
      expect(find.text('已收藏'), findsOneWidget);
    },
  );
  testWidgets('missing prior ID requires explicit selection', (t) async {
    final c = await _boot(
      t,
      host: _Host()
        ..history = [
          const UiVideo(
            sourceId: 'a',
            videoId: '42',
            title: '海岸来信',
            lineId: 'hd',
            episodeId: 'obsolete',
          ),
        ],
    );
    await _detailFromHistory(t);
    expect(find.textContaining('上次播放'), findsOneWidget);
    expect(t.widget<FilledButton>(_id('play-detail')).onPressed, isNull);
    await _press(t, _id('episode-367'));
    expect(c.played?.episodeId, '367');
  });
  testWidgets(
    'failed detail can be retried without exposing raw server strings',
    (t) async {
      final c = await _boot(t, host: _Host()..error = 'LOGIN_REQUIRED');
      await _detailFromHistory(t);
      expect(find.textContaining('需要登录'), findsOneWidget);
      c.error = null;
      await _press(t, find.text('重试'));
      expect(c.detailCalls, 2);
      expect(_id('play-detail'), findsOneWidget);
    },
  );
  testWidgets(
    'picker disables duplicates and queues only selected IDs, then navigates to downloads',
    (t) async {
      final c = await _boot(
        t,
        host: _Host()
          ..downloads = [
            const UiDownload(
              id: '377',
              video: _v,
              state: UiDownloadState.paused,
            ),
          ],
      );
      await _detailFromHistory(t);
      await _press(t, _id('pick-download'));
      expect(t.widget<FilledButton>(_id('pick-377')).onPressed, isNull);
      await _press(t, _id('select-all'));
      await _press(t, _id('enqueue'));
      expect(c.enqueued.single.map((e) => e.id), ['367', '363']);
      expect(find.text('进行中 3'), findsOneWidget);
      await _press(t, _id('download-367-pause'));
      await _press(t, _id('download-377-resume'));
      expect(c.actions, [UiDownloadAction.pause, UiDownloadAction.resume]);
    },
  );
  testWidgets(
    'AES offline items show device scope and the actual grant deadline',
    (t) async {
      await _boot(
        t,
        host: _Host()
          ..downloads = [
            UiDownload(
              id: 'offline_aes',
              video: _v,
              state: UiDownloadState.completed,
              bytes: 8192,
              totalBytes: 8192,
              encrypted: true,
              offlineUntil: DateTime(2099, 3, 12, 18, 5),
            ),
          ],
        size: const Size(320, 568),
      );
      await _press(t, _nav('downloads'));
      await _press(t, find.text('已完成 1'));
      expect(find.textContaining('加密离线 · 仅限本机'), findsOneWidget);
      expect(find.textContaining('有效至 2099-03-12 18:05'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'finished items can open locally even after source was disabled',
    (t) async {
      final c = await _boot(
        t,
        host: _Host()
          ..downloads = [
            const UiDownload(
              id: 'a1',
              video: _v,
              state: UiDownloadState.completed,
              bytes: 512,
              totalBytes: 512,
            ),
          ],
      );
      await c.setSourceEnabled('a', false);
      await t.pumpAndSettle();
      await _press(t, _nav('downloads'));
      await _press(t, find.text('已完成 1'));
      await _press(t, _id('download-a1-play'));
      expect(c.actions.single, UiDownloadAction.play);
    },
  );
  testWidgets('one-click test ranks only the management list by valid times', (
    t,
  ) async {
    const ids = 'abcdefghi';
    final app = _SourceTestHost()
      ..sources = [
        for (final id in ids.split(''))
          UiSource(
            id: id,
            name: '片源$id',
            domain: '$id.example.org',
            enabled: id != 'b' && id != 'h',
          ),
      ]
      ..results = const {
        'b': 1,
        'c': 15000.1,
        'd': double.nan,
        'e': 15000,
        'f': -1,
        'g': double.infinity,
        'i': 15000,
      };
    await _boot(t, host: app, size: const Size(1280, 800));
    await _press(t, _nav('sources'));
    void expectOrder(String order) {
      expect(t.widgetList<Switch>(find.byType(Switch)).map((s) => s.key), [
        for (final id in order.split('')) ValueKey('source-$id'),
      ]);
    }

    expectOrder('acdefgibh');
    await _press(t, _id('test-all'));
    expect(app.runs, 1);
    expectOrder('eicadfgbh');
    expect(app.sources.map((s) => s.id).join(), ids);
    expect(find.text('综合 15.000 秒'), findsNWidgets(2));
    expect(find.text('综合 15.0001 秒'), findsOneWidget);
    await _press(t, _id('source-e'));
    expectOrder('icadfgbeh');
    expect(find.textContaining('综合 '), findsNWidgets(2));
    app.sourceScores = const {};
    app.notifyListeners();
    await t.pumpAndSettle();
    expectOrder('acdfgibeh');
    expect(find.textContaining('综合 '), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('one-click test fits narrow screens and guards host errors', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    final app = _SourceTestHost()..error = 'private-token';
    await _boot(t, host: app, size: const Size(320, 640));
    await _press(t, _nav('sources'));
    expect(find.text('添加片源'), findsOneWidget);
    expect(find.text('一键测速'), findsOneWidget);
    await _press(t, _id('test-all'));
    expect(app.runs, 1);
    expect(find.text('暂时无法使用，请稍后再试'), findsOneWidget);
    expect(find.textContaining('private-token'), findsNothing);
    app.canTestAllSources = false;
    app.notifyListeners();
    await t.pumpAndSettle();
    expect(_id('test-all'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('one-click test requires at least one enabled source', (t) async {
    final app = _SourceTestHost()..sources = [];
    await _boot(t, host: app, size: const Size(320, 568));
    await _press(t, _nav('sources'));
    final test = _id('test-all');
    expect(t.widget<OutlinedButton>(test).onPressed, isNull);
    app.sources = [_a];
    await app.setSourceEnabled('a', false);
    await t.pumpAndSettle();
    expect(t.widget<OutlinedButton>(test).onPressed, isNull);
    await _press(t, _id('source-a'));
    await _press(t, test);
    expect(app.runs, 1);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'source switch excludes unavailable records and no score placeholder appears',
    (t) async {
      final c = await _boot(t);
      await _press(t, _nav('sources'));
      expect(find.textContaining('不足'), findsNothing);
      expect(find.text('极速'), findsNothing);
      await _press(t, _id('source-a'));
      await _press(t, _id('source-b'));
      await _press(t, _nav('home'));
      expect(_keyword, findsNothing);
      expect(find.text('启用片源'), findsOneWidget);
      expect(find.text('继续观看'), findsNothing);
      await _press(t, find.text('启用片源'));
      c.badge = '流畅';
      await _press(t, _id('source-a'));
      expect(find.text('流畅'), findsOneWidget);
      await _press(t, _nav('home'));
      expect(find.text('流畅'), findsOneWidget);
    },
  );
  testWidgets(
    'slash focuses desktop search and cover interactions work at 1366 px',
    (t) async {
      final c = await _boot(t, size: const Size(1366, 768));
      await t.sendKeyEvent(LogicalKeyboardKey.slash);
      await t.pumpAndSettle();
      expect(t.widget<TextField>(_keyword).focusNode!.hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      await _press(t, _id('poster-a-42'));
      expect(c.played?.episodeId, '377');
    },
  );
  for (final size in [
    const Size(320, 700),
    const Size(844, 390),
    const Size(1024, 768),
    const Size(1440, 900),
  ]) {
    testWidgets('home and detail layout at $size', (t) async {
      await _boot(t, size: size);
      expect(t.takeException(), isNull);
      await _detailFromHistory(t);
      expect(t.takeException(), isNull);
      await _press(t, _id('pick-download'));
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'arrow navigation chooses a local suggestion without a premature query',
    (t) async {
      final c = await _boot(t, size: const Size(1280, 800));
      await t.tap(_keyword);
      await t.pumpAndSettle();
      expect(find.byIcon(Icons.history), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      expect(c.calls, isEmpty);
      await t.testTextInput.receiveAction(TextInputAction.search);
      await t.pump();
      expect(c.calls, [('海岸来信', null)]);
      c.streams.single.add(const UiSearchGroup(sourceId: 'a', items: [_v]));
      c.streams.single.add(const UiSearchGroup(sourceId: 'b'));
      await c.streams.single.close();
      await t.pumpAndSettle();
      expect(_id('poster-a-42'), findsOneWidget);
    },
  );

  testWidgets('tapping a local title launches exactly one search', (t) async {
    final c = await _boot(t);
    await t.tap(_keyword);
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.history));
    await t.pump();
    expect(c.calls, [('海岸来信', null)]);
    await _press(t, _nav('library'));
    expect(c.streams.single.hasListener, isFalse);
    await _press(t, find.byTooltip('移除记录'));
    await _press(t, find.widgetWithText(FilledButton, '移除记录'));
    expect(c.history, isEmpty);
    expect(find.text('还没有观看记录'), findsOneWidget);
  });

  testWidgets(
    'no search leakage when all sources are disabled or query is blank',
    (t) async {
      final c = await _boot(t);
      await _search(t, '     ');
      await t.pumpAndSettle();
      expect(c.calls, isEmpty);
      await c.setSourceEnabled('a', false);
      await c.setSourceEnabled('b', false);
      await t.pumpAndSettle();
      expect(_keyword, findsNothing);
      expect(c.calls, isEmpty);
    },
  );

  testWidgets('survives larger accessibility text on a narrow device', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await _boot(t, size: const Size(320, 700));
    await _detailFromHistory(t);
    await _press(t, _id('pick-download'));
    expect(t.takeException(), isNull);
  });
}
