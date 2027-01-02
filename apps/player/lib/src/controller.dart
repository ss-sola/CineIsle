import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_database/cineisle_database.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:window_manager/window_manager.dart';
import 'package:file_selector/file_selector.dart' as files;
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'app_updates.dart';
import 'install_folders.dart';
import 'offline_hls_vault.dart';

import 'line_test_dialog.dart';
import 'line_times.dart';
import 'recent_index.dart';
import 'source_import.dart';
import 'source_speed_dialog.dart';
import 'selection.dart';
import 'speed_probe.dart';
import 'speed_test.dart';
import 'transport.dart';
import 'web_reader.dart';
import 'windows_frame.dart';

class AppController extends CineIsleController {
  AppController({
    required this.db,
    required this.directory,
    required this.registry,
    required this.webProfiles,
    this.isDemo = false,
    this.browser,
    this.installation,
  });
  @override
  double get captionWidth => WindowsFrame.enabled ? WindowsFrame.width : 0;
  @override
  Widget dragRegion(Widget child) => WindowsFrame.dragRegion(child);

  AppUpdates? updates;
  @override
  Widget? get updateSettings =>
      updates == null ? null : UpdateSettings(updates!);

  Future<void> enableUpdates() async {
    final platform = UpdatePlatform();
    if (isDemo || !platform.supported || updates != null) return;
    final saved = await db.preference<Map>(AppUpdates.key);
    if (_closed) return;
    updates = AppUpdates(
      saved: saved,
      platform: platform,
      close: close,
      available: () => !_closed && !_playing && !_priority && _probe == null,
      save: (values) => _persist(() => db.setSetting(AppUpdates.key, values)),
    );
    _update();
  }

  final BrowserReader? browser;
  final InstallFolders? installation;
  late final InstallFolders _paths = installation ?? InstallFolders(directory);
  late final PluginFolder pluginFolder = PluginFolder(_paths.plugins);
  @override
  String? get downloadPath => isDemo ? null : _paths.downloads.path;
  @override
  String? get pluginPath => isDemo ? null : pluginFolder.root.path;
  @override
  int get invalidPluginCount => pluginFolder.rejected.length;
  final CineStore db;
  final Directory directory;
  final SourceRegistry registry;
  late final _selection = SelectedEpisodeResolver(registry);

  @override
  void prepareSelection(UiVideo? video) {
    if (_closed) return;
    if (video == null) {
      _selection.clear();
      return;
    }
    final line = video.lineId, ep = video.episodeId;
    if (_playing ||
        _priority ||
        isDemo ||
        line == null ||
        ep == null ||
        !const {'wifi', 'ethernet'}.contains(_network) ||
        queue.items.any(
          (d) =>
              d.sourceId == video.sourceId &&
              d.videoId == video.videoId &&
              d.lineId == line &&
              d.episodeId == ep &&
              d.canPlayOffline,
        ))
      return;
    _selection.prepare(video.sourceId, video.videoId, line, ep);
  }

  final Set<String> webProfiles;
  @override
  final bool isDemo;
  late final DownloadQueue queue;
  late final RecentIndex recent = RecentIndex(db);
  List<UiVideo> _history = [], _favorites = [];
  List<Map<String, dynamic>> _samples = [];
  String _network = 'unknown';
  bool? _explicitProxy;
  bool _autoProxy = false;
  Future<void>? _checkingProxy;
  StreamSubscription<List<ConnectivityResult>>? _networkEvents;
  Timer? _refreshScores, _networkPoll;
  bool _closed = false, _priority = false, _playing = false;
  SourceSpeedProbe? _probe;
  CinePlayerWindow? _playerWindow;
  ({String jobId, SourceProvider provider, Future<MediaTarget> future})?
  _openingMedia;
  final _lineTimes = LineTimes();
  static const _parallelismKey = 'probe-parallelism-v1';
  static const _wifiKey = 'downloads-wifi-v1', _logKey = 'local-activity-v1';
  Timer? _logTimer;
  bool _logDirty = false, _queueReady = false;
  bool _hasWifi = false, _offlineNetwork = false, _onMobile = false;

  void _record(ActivityKind kind, {int? value, String? reason}) {
    if (!_closed && !isDemo)
      activityLog.add(kind, value: value, reason: reason);
  }

  // Merge bursts into one background write. No synchronous disk I/O on
  // the first-frame path. Flush immediately for opt-out, clear and shutdown.
  void _saveLog() {
    if (_closed || isDemo) return;
    _logDirty = true;
    if (!activityLog.enabled ||
        activityLog.length == 0 ||
        activityLog.latestIsError) {
      _flushLog();
    } else {
      _logTimer ??= Timer(const Duration(milliseconds: 650), _flushLog);
    }
  }

  void _flushLog() {
    _logTimer?.cancel();
    _logTimer = null;
    if (!_logDirty) return;
    _logDirty = false;
    final data = activityLog.snapshot();
    // Do not send a failed log write back into the logger.
    _writes = _writes.then((_) => db.setSetting(_logKey, data)).catchError((
      Object _,
    ) {
      debugPrint('CineIsle diagnostic storage unavailable');
    });
  }

  @override
  bool get canExportLog => Platform.isWindows || Platform.isMacOS;
  @override
  Future<bool> exportLog(String contents) async {
    if (_closed || !canExportLog || contents.isEmpty) return false;
    final dest = await files.getSaveLocation(
      suggestedName: 'CineIsle-${DateTime.now().millisecondsSinceEpoch}.txt',
      acceptedTypeGroups: const [
        files.XTypeGroup(label: '运行日志', extensions: ['txt']),
      ],
    );
    if (dest == null) return false;
    await File(dest.path).writeAsString(contents, flush: true);
    return true;
  }

  @override
  void setAutoResumeWifi(bool value) {
    if (_closed || value == autoResumeWifi) return;
    super.setAutoResumeWifi(value);
    if (_queueReady) _syncDownloads();
    if (!isDemo) _persist(() => db.setSetting(_wifiKey, value));
  }

  void _syncDownloads() {
    final pending = queue.items.where((j) => j.waitingForWifi).toSet();
    queue.updateNetwork(
      wifi: _hasWifi,
      disconnected: _offlineNetwork,
      autoResume: autoResumeWifi,
      mobile: _onMobile,
    );
    final count = pending
        .where(
          (j) =>
              j.state == DownloadState.queued ||
              j.state == DownloadState.resolving,
        )
        .length;
    if (count > 0) _record(ActivityKind.resumed, value: count);
  }

  @override
  void setProbeParallelism(int value) {
    if (_closed ||
        value == probeParallelism ||
        !CineIsleController.probeLimits.contains(value))
      return;
    super.setProbeParallelism(value);
    if (!isDemo) _persist(() => db.setSetting(_parallelismKey, value));
  }

  bool _saveControlsQueued = false;
  @override
  void updatePlaybackPreferences(PlaybackPreferences prefs) {
    if (_closed) return;
    super.updatePlaybackPreferences(prefs);
    if (isDemo || _saveControlsQueued) return;
    _saveControlsQueued = true;
    _persist(() async {
      _saveControlsQueued = false;
      await db.setSetting(
        PlaybackPreferences.storageKey,
        playbackPreferences.toJson(),
      );
    });
  }

  Future<void> _writes = Future.value();
  final _covers = <Uri, MemoryImage>{};
  final _inflight = <Uri, PublicHttp>{};
  final _badCovers = <Uri, DateTime>{};
  final _cachedDetails = Expando<bool>('recent detail snapshot');
  void _cancelCovers() {
    for (final client in _inflight.values) {
      client.close();
    }
    _inflight.clear();
  }

  static Future<AppController> open(
    Directory dir, {
    bool preview = false,
    Directory? installationDirectory,
    Iterable<SourceProvider> fixtures = const [],
  }) async {
    final db = preview
        ? CineStore.memory()
        : CineStore.open(File('${dir.path}/cineisle.sqlite'));
    final registry = SourceRegistry();
    final webProfiles = <String>{};
    final controller = AppController(
      db: db,
      directory: dir,
      registry: registry,
      webProfiles: webProfiles,
      isDemo: preview,
      browser: preview ? null : BrowserReader(dir),
      installation: installationDirectory != null
          ? InstallFolders(installationDirectory)
          : (preview ? InstallFolders(dir) : InstallFolders.resolve(dir)),
    );
    try {
      await db.ready();
      if (preview) {
        for (final source in fixtures) registry.register(source);
      } else {
        await controller._readPlugins();
      }
      await controller.initialize();
      return controller;
    } catch (_) {
      registry.dispose();
      await db.close();
      rethrow;
    }
  }

  SourceProvider _provider(InstalledPlugin plugin) {
    final m = plugin.manifest;
    if (plugin.rules != null && browser != null) {
      return WebSourceProvider(
        manifest: m,
        rules: plugin.rules!,
        readPage: (request) async {
          if (request.rules.documentPlayback != null) {
            final checking = _checkingProxy;
            if (checking != null) await checking;
            if (request.isCancelled || _closed)
              throw const SourceException('CANCELLED');
          }
          return browser!.read(request);
        },
      );
    }
    if (m.type != 'http') throw const SourceException('POLICY_DENIED');
    return _http(m);
  }

  Future<void> _readPlugins() async {
    final files = await pluginFolder.scan();
    final disabled = <String>{};
    var recoverDisabled = false;
    try {
      final data = await db.setting('disabled');
      if (data != null) {
        if (data is! List || data.any((id) => id is! String))
          throw const FormatException();
        disabled.addAll(data.cast<String>());
      }
    } on FormatException {
      // Unreadable opt-out settings never reactivate a previously stopped
      // plugin. Preserve the row until the user makes an explicit choice.
      recoverDisabled = true;
    }
    for (final plugin in files) {
      final m = plugin.manifest;
      try {
        final key = 'origin:${m.id}';
        final previous = await db.setting(key);
        if (previous != null && previous != m.baseUrl.toString()) {
          throw const SourceException('POLICY_DENIED');
        }
        final p = _provider(plugin);
        if (previous == null) await db.setSetting(key, m.baseUrl.toString());
        registry.register(
          p,
          enabled: !recoverDisabled && !disabled.contains(m.id),
        );
        if (p is WebSourceProvider) webProfiles.add(m.id);
      } on SourceException {
        pluginFolder.rejected.add(m.id);
      } on FormatException {
        // An unreadable stored origin cannot grant a new site this ID.
        pluginFolder.rejected.add(m.id);
      }
    }
    // Migrate only HTTP providers that the user installed before 0.3.
    if (recoverDisabled) return;
    final old = await db.preference<List>('imports') ?? const [];
    final unresolved = <Object?>[];
    for (final row in old) {
      try {
        final plugin = InstalledPlugin.fromJson(row as JsonMap);
        final m = plugin.manifest;
        if (m.type != 'http') continue;
        if (registry.contains(m.id)) continue;
        final prev = await db.setting('origin:${m.id}');
        if (prev != null && prev != m.baseUrl.toString()) continue;
        await pluginFolder.add(plugin);
        registry.register(_http(m), enabled: !disabled.contains(m.id));
      } catch (_) {
        unresolved.add(row);
      }
    }
    if (old.isNotEmpty) await db.setSetting('imports', unresolved);
  }

  HttpSourceProvider _http(SourceManifest m) => HttpSourceProvider(
    manifest: m,
    post: (uri, payload) => postJson(m, uri, payload),
  );

  Future<void> initialize({
    bool monitorNetwork = true,
    Transport Function()? downloadTransport,
  }) async {
    queue = DownloadQueue(
      root: _paths.downloads,
      hlsVault: const DeviceHlsVault(),
      legacyRoot: Directory('${directory.path}/offline'),
      resolve: _grant,
      transportFactory: downloadTransport ?? HttpsTransport.new,
      cancelItemResolution: (item) =>
          registry.cancelDownloadResolution(item.id),
      save: db.saveDownload,
      delete: db.deleteDownload,
      onChange: _update,
      traceFor: isDemo
          ? null
          : (item) => activityLog.trace(sourceId: item.sourceId),
      enabled: (id) =>
          registry.isEnabled(id) &&
          registry.provider(id).manifest.supportsPlayback,
    );
    await queue.initialize(await db.downloads());
    super.setAutoResumeWifi(await db.preference<bool>(_wifiKey) ?? true);
    activityLog.restore(await db.preference<Map>(_logKey));
    activityLog.addListener(_saveLog);
    if (!isDemo)
      registry.traceFor = (source) => activityLog.trace(sourceId: source);
    _queueReady = true;
    _record(ActivityKind.started);
    if (supportsLocalProxy) {
      _explicitProxy = await db.preference<bool>(
        'localProxy',
        ifInvalid: false,
      );
      _applyProxy(_explicitProxy == true);
    }
    await recent.load();
    final storedTests = await db.preference<List>(LineTimes.setting);
    _lineTimes.load(storedTests);
    final currentTests = _lineTimes.snapshot();
    if (storedTests != null && storedTests.length != currentTests.length) {
      _persist(() => db.setSetting(LineTimes.setting, currentTests));
    }
    final storedLimit = await db.preference<int>(_parallelismKey);
    super.setProbeParallelism(
      CineIsleController.probeLimits.contains(storedLimit)
          ? storedLimit!
          : (Platform.isAndroid || Platform.isIOS ? 2 : 3),
    );
    super.updatePlaybackPreferences(
      PlaybackPreferences.fromJson(
        await db.preference<Map>(PlaybackPreferences.storageKey),
      ),
    );
    _samples = await db.speedSamples();
    await _refreshLibrary();
    if (!monitorNetwork || isDemo) return;
    _refreshScores = Timer.periodic(
      const Duration(minutes: 5),
      (_) => _update(),
    );
    try {
      final connectivity = Connectivity();
      Future<void> check() async {
        try {
          _onNetwork(await connectivity.checkConnectivity());
        } catch (_) {}
      }

      if (Platform.isWindows) {
        // See windows/connectivity_check.cpp. This is a local adapter check.
        _networkPoll = Timer.periodic(
          const Duration(seconds: 10),
          (_) => unawaited(check()),
        );
      } else {
        _networkEvents = connectivity.onConnectivityChanged.listen(
          _onNetwork,
          onError: (_) {},
        );
      }
      unawaited(check());
    } catch (_) {
      /* The player remains usable without network telemetry. */
    }
  }

  Future<void> refreshNetwork() async {
    if (_closed || isDemo || !_queueReady) return;
    try {
      _onNetwork(await Connectivity().checkConnectivity());
    } catch (_) {}
  }

  @visibleForTesting
  void setNetworkForTest(List<ConnectivityResult> kinds) => _onNetwork(kinds);

  void _onNetwork(List<ConnectivityResult> kinds) {
    if (_closed) return;
    const priority = [
      ConnectivityResult.vpn,
      ConnectivityResult.ethernet,
      ConnectivityResult.wifi,
      ConnectivityResult.mobile,
    ];
    final next = priority.where(kinds.contains).firstOrNull?.name ?? 'unknown';
    final connectedWifi = kinds.contains(ConnectivityResult.wifi);
    final offline =
        kinds.length == 1 && kinds.contains(ConnectivityResult.none);
    final cellular =
        kinds.contains(ConnectivityResult.mobile) && !connectedWifi;
    if (next == _network &&
        connectedWifi == _hasWifi &&
        offline == _offlineNetwork &&
        cellular == _onMobile)
      return;
    _hasWifi = connectedWifi;
    _offlineNetwork = offline;
    _onMobile = cellular;
    _record(
      offline
          ? ActivityKind.offline
          : connectedWifi
          ? ActivityKind.wifi
          : cellular
          ? ActivityKind.mobile
          : next == 'ethernet'
          ? ActivityKind.ethernet
          : ActivityKind.otherNetwork,
    );
    if (_queueReady) _syncDownloads();
    if (_network != 'unknown') {
      _probe?.invalidateNetwork();
      _sourceScores.clear();
    }
    _selection.clear();
    _openingMedia = null;
    _network = next;
    _selection.released();
    _cancelCovers();
    _badCovers.clear();
    browser?.dropIdleConnections();
    _update();
  }

  void _update() {
    if (!_closed) notifyListeners();
  }

  void _persist(Future<void> Function() f) {
    if (_closed) return;
    _writes = _writes.then((_) => f()).catchError((Object e, StackTrace stack) {
      if (!_closed && !isDemo) {
        activityLog.trace().record(
          RuntimeStage.storageError,
          level: LogLevel.error,
          code: 'FILE_IO',
          error: e,
          stack: stack,
        );
      }
    });
  }

  Future<void> flush() {
    _flushLog();
    return _writes;
  }

  Future<void>? _shuttingDown;

  /// Callers that reopen this library in-process can wait for the database
  /// and queue to release their handles rather than sleeping for a delay.
  Future<void> close() {
    dispose();
    return _shuttingDown!;
  }

  @override
  void dispose() {
    if (_closed) return;
    activityLog.removeListener(_saveLog);
    _flushLog();
    _closed = true;
    updates?.dispose();
    _playerWindow?.close();
    _playerWindow = null;
    _refreshScores?.cancel();
    _cancelCovers();
    _networkPoll?.cancel();
    _probe?.dispose();
    _openingMedia = null;
    _selection.released();
    _selection.clear();
    browser?.close();
    unawaited(_networkEvents?.cancel());
    registry.dispose();
    unawaited(_shuttingDown = _shutdown());
    super.dispose();
  }

  Future<void> _shutdown() async {
    await queue.close();
    await flush();
    await db.close();
  }

  WebSourceProvider? _web(String id) {
    if (isDemo ||
        browser == null ||
        _closed ||
        !webProfiles.contains(id) ||
        !registry.isEnabled(id))
      return null;
    final source = registry.provider(id);
    return source is WebSourceProvider ? source : null;
  }

  @override
  bool canVerify(String id, SourceException? challenge) =>
      challenge != null && _web(id)?.challengeEntry(challenge) != null;

  @override
  Future<bool> verify(
    BuildContext context,
    String id,
    SourceException challenge,
  ) async {
    final web = _web(id);
    if (web == null || !context.mounted) return false;
    final entry = web.challengeEntry(challenge);
    // Renew an expired ticket via the original, host-owned request.
    if (entry == null) return true;
    final retry = await browser!.present(
      context,
      web.manifest,
      entry,
      visit: challenge.code == 'LOGIN_REQUIRED'
          ? SiteVisit.loginRequired
          : SiteVisit.verification,
    );
    return retry && context.mounted && identical(_web(id), web);
  }

  @override
  Future<void> login(BuildContext context, String id) async {
    final web = _web(id);
    final entry = web?.loginEntry;
    if (web == null || entry == null || !context.mounted) return;
    await browser!.present(
      context,
      web.manifest,
      entry,
      visit: SiteVisit.login,
    );
  }

  @override
  bool get canClearSiteCookies =>
      !isDemo && browser != null && webProfiles.isNotEmpty;

  @override
  Future<void> clearSiteCookies() async {
    if (!canClearSiteCookies || _closed) return;
    final sites = registry.manifests
        .where((m) => webProfiles.contains(m.id) && m.type == 'web')
        .toList();
    await browser!.clearCookies(sites);
    for (final m in sites) {
      final source = registry.provider(m.id);
      if (source is WebSourceProvider) source.invalidate();
    }
    _update();
  }

  @override
  List<UiSource> get sources => [
    for (final m in registry.manifests)
      UiSource(
        id: m.id,
        name: m.name,
        domain: m.baseUrl.host,
        enabled: registry.isEnabled(m.id),
        allowsDownload: m.supportsPlayback && !isDemo,
        removable: !isDemo,
        canLogin: _web(m.id)?.loginEntry != null,
        autoSearch: _web(m.id)?.autoSearch ?? true,
      ),
  ];
  @override
  List<UiVideo> get history => _history;
  @override
  List<UiVideo> get favorites => _favorites;
  @override
  bool hasOffline(UiVideo video) =>
      video.lineId != null &&
      video.episodeId != null &&
      queue.hasCompleted(
        video.sourceId,
        video.videoId,
        video.lineId!,
        video.episodeId!,
      );
  @override
  bool get canClearHistory => !isDemo;
  @override
  Future<void> clearHistory() async {
    if (_closed || _playing) return;
    await flush();
    await db.transaction(() async {
      await db.clearHistory();
      await recent.clear();
    });
    await _refreshLibrary();
  }

  @override
  bool get canClearMeasurements => !isDemo;
  @override
  Future<void> clearMeasurements() async {
    if (_closed || _playing || _probe != null) return;
    await flush();
    await db.transaction(() async {
      await db.clearSpeed();
      await db.setSetting(LineTimes.setting, []);
    });
    _lineTimes.load(const []);
    _sourceScores.clear();
    _samples = [];
    _update();
  }

  @override
  bool get canRemoveHistory => true;
  @override
  bool get canInstall => !isDemo;
  @override
  bool get supportsLocalProxy =>
      !isDemo &&
      (Platform.isWindows ||
          Platform.isMacOS ||
          Platform.isAndroid ||
          Platform.isIOS);
  @override
  bool get proxyEnabled => supportsLocalProxy && (_explicitProxy ?? _autoProxy);
  void _applyProxy(bool enabled) {
    _selection.released();
    _selection.clear();
    _cancelCovers();
    browser?.dropIdleConnections();
    PublicHttp.localProxyHosts = Set.unmodifiable({
      if (enabled)
        for (final m in registry.manifests)
          if (webProfiles.contains(m.id)) m.baseUrl.host,
    });
    _badCovers.clear();
  }

  // Windows hosts running a local TUN proxy can return benchmark-only
  // addresses. Detect it only on a requested web search and only when there
  // is no explicit preference. No global DNS or proxy settings are changed.
  void _detectForRequestedPage(String? id) {
    if (!Platform.isWindows ||
        isDemo ||
        _closed ||
        _explicitProxy != null ||
        _autoProxy ||
        _checkingProxy != null)
      return;
    final m = registry.manifests
        .where(
          (m) =>
              webProfiles.contains(m.id) &&
              registry.isEnabled(m.id) &&
              (id != null ? m.id == id : _web(m.id)?.autoSearch == true),
        )
        .firstOrNull;
    if (m == null) return;
    _checkingProxy = _detectLocal(m.baseUrl.host)
        .whenComplete(() => _checkingProxy = null);
  }

  Future<void> _detectLocal(String host) async {
    try {
      final addresses = await InternetAddress.lookup(host)
          .timeout(const Duration(seconds: 2));
      if (!addresses.any(PublicHttp.isProxyAddress)) return;
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        7897,
        timeout: const Duration(milliseconds: 400),
      );
      socket.destroy();
      if (_closed || _explicitProxy != null) return;
      _autoProxy = true;
      _applyProxy(true);
      _update();
    } catch (_) {
      // The default remains a direct connection.
    }
  }

  @override
  bool get proxyDetected => _autoProxy;
  @override
  bool get canRestoreProxyDetection =>
      supportsLocalProxy && Platform.isWindows && _explicitProxy != null;

  @override
  Future<void> restoreProxyDetection() async {
    if (canRestoreProxyDetection) await _setLocalProxy(null);
  }

  @override
  Future<void> setProxyEnabled(bool enabled) => _setLocalProxy(enabled);

  Future<void> _setLocalProxy(bool? enabled) async {
    if (!supportsLocalProxy || _closed) return;
    await db.setSetting('localProxy', enabled);
    if (_closed) return;
    _probe?.invalidateNetwork();
    _sourceScores.clear();
    _explicitProxy = enabled;
    _autoProxy = false;
    _applyProxy(enabled == true);
    _update();
  }

  @override
  bool canTestLines(String sourceId) =>
      !isDemo &&
      !_closed &&
      registry.isEnabled(sourceId) &&
      registry.provider(sourceId).manifest.supportsPlayback;

  @override
  Map<String, LineTiming> lineTimings(
    String sourceId,
    VideoDetail detail,
    LineChoice selected,
  ) {
    if (!canTestLines(sourceId)) return const {};
    return _lineTimes.values(
      registry.provider(sourceId).manifest,
      _speedNetwork(sourceId),
      detail,
      selected,
    );
  }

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
    if (_probe != null || !canTestLines(sourceId) || _playing != inPlayer)
      return null;
    if (detail.pluginId != null && detail.pluginId != sourceId) return null;
    final provider = registry.provider(sourceId);
    final targets = <ProbeTarget>[];
    for (final line in detail.lines) {
      final episode = matchingEpisode(selected, line);
      if (episode != null) {
        targets.add(
          ProbeTarget(
            provider,
            website: webProfiles.contains(sourceId),
            selection: (detail: detail, choice: (line: line, episode: episode)),
          ),
        );
      }
    }
    if (targets.isEmpty) return null;
    final initialNetwork = _network;
    final probe = _probe = SourceSpeedProbe(
      targets,
      parallelism: probeParallelism,
      skipAds: playbackPreferences.skipAds,
      network: _speedNetwork,
      onBusy: (busy) {
        if (_closed) return;
        if (busy) _selection.clear();
        _playbackPriority(busy);
      },
      checkSource: (id) {
        if (!canTestLines(id) || !identical(registry.provider(id), provider))
          throw const SourceException('CANCELLED');
        _detectForRequestedPage(id);
      },
      onMeasured: (row) {
        if (!canTestLines(sourceId) ||
            !identical(registry.provider(sourceId), provider) ||
            initialNetwork != 'unknown' && _network != initialNetwork ||
            const {
              'CANCELLED',
              'LOGIN_REQUIRED',
              'VERIFICATION_REQUIRED',
              'RATE_LIMITED',
            }.contains(row.errorCode))
          return;
        final choice = row.target.selection!.choice;
        _lineTimes.record(
          provider.manifest,
          _speedNetwork(sourceId),
          detail,
          choice,
          row.success ? row.frameMs : null,
        );
        _persist(() => db.setSetting(LineTimes.setting, _lineTimes.snapshot()));
        _update();
      },
    );
    try {
      return await showDialog<PlayLine>(
        context: context,
        barrierDismissible: false,
        builder: (_) => LineTestDialog(
          probe: probe,
          detail: detail,
          selected: selected,
          timings: () => lineTimings(sourceId, detail, selected),
          single: single,
          inPlayer: inPlayer,
          fullscreen: fullscreen,
          captionInset: WindowsFrame.enabled && !fullscreen
              ? WindowsFrame.height
              : 0,
        ),
      );
    } finally {
      probe.dispose();
      _probe = null;
    }
  }

  final _sourceScores = <String, double>{};
  @override
  Map<String, double> get sourceScores => Map.unmodifiable(_sourceScores);
  @override
  bool get canTestAllSources =>
      !isDemo && !_closed && !_playing && _probe == null;

  @override
  Future<void> testAllSources(BuildContext context) async {
    if (!canTestAllSources) return;
    final disabled = <SourceManifest>[];
    final targets = <String, ProbeTarget>{};
    for (final m in registry.manifests) {
      if (registry.isEnabled(m.id)) {
        targets[m.id] = ProbeTarget(
          registry.provider(m.id),
          website: webProfiles.contains(m.id),
        );
      } else {
        disabled.add(m);
      }
    }
    if (targets.isEmpty) return;
    bool current(ProbeTarget t) {
      final id = t.provider.manifest.id;
      return !_closed &&
          registry.isEnabled(id) &&
          identical(t.provider, registry.provider(id));
    }

    // Resolve the desktop proxy once, before any of the timed requests.
    final website = targets.values.where((t) => t.website).firstOrNull;
    if (website != null) _detectForRequestedPage(website.provider.manifest.id);
    late final SourceSpeedProbe probe;
    probe = _probe = SourceSpeedProbe(
      targets.values.toList(),
      parallelism: probeParallelism,
      skipAds: playbackPreferences.skipAds,
      network: _speedNetwork,
      homepage: measureHomepage,
      checkSource: (id) {
        if (!current(targets[id]!)) {
          throw const SourceException('CANCELLED');
        }
      },
      onBusy: (busy) {
        if (_closed) return;
        if (busy) _selection.clear();
        _playbackPriority(busy, keepSearch: true);
        if (!busy && !probe.interrupted) {
          _sourceScores.clear();
          for (final row in probe.rows) {
            final score = row.scoreMs;
            if (score != null && current(row.target)) {
              _sourceScores[row.manifest.id] = score;
            }
          }
        }
      },
    );
    try {
      final checking = _checkingProxy;
      if (checking != null) await checking;
      if (_closed || !context.mounted) return;
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SourceSpeedDialog(
          probe: probe,
          disabled: disabled,
          captionInset: WindowsFrame.enabled ? WindowsFrame.height : 0,
          verifyOriginal: (dialogContext, row) async {
            final reader = browser;
            if (reader == null ||
                !current(row.target) ||
                !probe.rows.contains(row) ||
                probe.running ||
                probe.interrupted ||
                !row.needsVerification) {
              throw const SourceException('CANCELLED');
            }
            final entry = row.verificationPage;
            // A stale ticket can only trigger a fresh probe, not navigation.
            if (entry == null) return true;
            final retry = await reader.present(
              dialogContext,
              row.manifest,
              entry,
              visit: SiteVisit.verification,
            );
            return retry && dialogContext.mounted && current(row.target);
          },
          openOriginal: (dialogContext, row) async {
            final page = row.playbackPage;
            final reader = browser;
            if (page == null ||
                reader == null ||
                !current(row.target) ||
                !probe.rows.contains(row) ||
                probe.running) {
              throw const SourceException('CANCELLED');
            }
            await reader.present(
              dialogContext,
              row.manifest,
              page,
              visit: SiteVisit.playback,
            );
          },
          disableSlow: () async {
            final slow = probe.slowSources;
            if (slow.isEmpty || !slow.every((r) => current(r.target))) {
              throw const SourceException('CANCELLED');
            }
            await setSourcesEnabled([
              for (final r in slow) r.manifest.id,
            ], false);
          },
        ),
      );
    } finally {
      probe.dispose();
      _probe = null;
      _update();
    }
  }

  @override
  bool get canCompareSources => !isDemo && !_closed;
  @override
  Object get comparisonContext => (_network, proxyEnabled);

  @override
  Future<SourceComparison?> compareSources(
    BuildContext context,
    List<UiVideo> items, {
    int episode = 1,
  }) async {
    if (!canCompareSources || _playing || _probe != null || items.isEmpty)
      return null;
    final title = items.first.title;
    final targets = resultProbeTargets(items, registry, webProfiles);
    if (targets.length < 2) return null;
    final providers = {
      for (final t in targets) t.provider.manifest.id: t.provider,
    };
    bool current(String id) =>
        !_closed &&
        registry.isEnabled(id) &&
        identical(providers[id], registry.provider(id));
    final scope = comparisonContext;
    final probe = _probe = SourceSpeedProbe(
      targets,
      parallelism: probeParallelism,
      skipAds: playbackPreferences.skipAds,
      network: _speedNetwork,
      onBusy: (busy) {
        if (_closed) return;
        if (busy) _selection.clear();
        // Unrelated slow providers may still be finishing the original
        // search. Measuring this card must not turn them into errors.
        _playbackPriority(busy, keepSearch: true);
      },
      checkSource: (id) {
        if (!current(id)) throw const SourceException('CANCELLED');
        _detectForRequestedPage(id);
      },
    );
    try {
      final picked = await showDialog<ProbeResult>(
        context: context,
        barrierDismissible: false,
        builder: (_) => SpeedTestDialog(
          probe: probe,
          title: title,
          initialEpisode: episode,
          captionInset: WindowsFrame.enabled ? WindowsFrame.height : 0,
        ),
      );
      probe.stop();
      if (_closed ||
          !probe.hasRun ||
          scope != comparisonContext ||
          !providers.keys.every(current))
        return null;
      final readings = <(String, String), ResultReading>{};
      for (final row in probe.rows) {
        if (!row.success && row.stage != ProbeStage.failed) continue;
        readings[(row.manifest.id, row.target.hit!.videoId)] = (
          frameMs: row.success ? row.frameMs : null,
          problem: row.problem,
        );
      }
      if (readings.isEmpty) return null;
      ComparisonStart? start;
      final resolved = picked?.resolved;
      if (picked != null &&
          picked.success &&
          resolved != null &&
          probe.rows.contains(picked) &&
          !probe.interrupted) {
        final id = picked.manifest.id;
        final video = items.firstWhere(
          (v) => v.sourceId == id && v.videoId == resolved.detail.id,
        );
        final provider = providers[id];
        if (provider is WebSourceProvider) provider.prime(resolved.detail);
        start = (
          detail: resolved.detail,
          video: UiVideo(
            sourceId: id,
            videoId: video.videoId,
            title: resolved.detail.title,
            cover: video.cover ?? resolved.detail.cover,
            lineId: resolved.choice.line.id,
            episodeId: resolved.choice.episode.id,
            episodeTitle: resolved.choice.episode.title,
            manualLine: true,
          ),
        );
      }
      return SourceComparison(
        episode: probe.testedEpisode,
        readings: readings,
        interrupted: probe.interrupted,
        start: start,
      );
    } finally {
      probe.dispose();
      _probe = null;
      _update();
    }
  }

  @override
  bool get canRemoveSource => !isDemo;
  String _speedNetwork(String id) => proxyEnabled && webProfiles.contains(id)
      ? '$_network+local-proxy'
      : _network;

  @override
  String? speedLabel(String sourceId, {String? lineId}) =>
      _rating(sourceId, lineId, false)?.label;

  SpeedBadge? _rating(String sourceId, String? lineId, bool warm) {
    if (isDemo || !registry.isEnabled(sourceId) || _network == 'unknown')
      return null;
    return speedBadge(_samples, {
      'sourceId': sourceId,
      'version': registry.provider(sourceId).manifest.version,
      'network': _speedNetwork(sourceId),
      'platform': defaultTargetPlatform.name,
      'startMode': warm ? 'warm' : 'cold',
      'quality': 'auto',
      if (lineId != null) 'lineId': lineId,
    });
  }

  @override
  ImageProvider? cachedCover(UiVideo video) {
    final uri = video.cover;
    if (uri == null ||
        _closed ||
        isDemo ||
        !registry.isEnabled(video.sourceId) ||
        !registry.provider(video.sourceId).manifest.allowsImage(uri))
      return null;
    return _covers[uri];
  }

  @override
  ImageProvider? coverFor(UiVideo video) {
    final url = video.cover;
    if (url == null || _closed || isDemo || !registry.isEnabled(video.sourceId))
      return null;
    final m = registry.provider(video.sourceId).manifest;
    if (!m.allowsImage(url)) return null;
    if (_covers.containsKey(url)) return _covers[url];
    if (!_priority &&
        !_playing &&
        _probe == null &&
        _inflight.length < 3 &&
        !(_badCovers[url]?.isAfter(DateTime.now()) ?? false) &&
        !_inflight.containsKey(url)) {
      final client = PublicHttp(
        builtIn: webProfiles.contains(m.id) || m.type == 'web',
        playbackProxy: (u) =>
            PublicHttp.localProxyHosts.contains(m.baseUrl.host) &&
            u.host == url.host &&
            m.allowsImage(u),
      );
      _inflight[url] = client;
      unawaited(_loadImage(m, url, client));
    }
    return null;
  }

  Future<void> _loadImage(SourceManifest m, Uri url, PublicHttp client) async {
    try {
      final bytes = await fetchCover(m, url, client: client);
      if (_closed ||
          !identical(_inflight[url], client) ||
          !registry.isEnabled(m.id))
        return;
      final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      try {
        final image = await ui.ImageDescriptor.encoded(buffer);
        try {
          if (image.width * image.height > 16000000)
            throw const FormatException();
        } finally {
          image.dispose();
        }
      } finally {
        buffer.dispose();
      }
      if (!identical(_inflight[url], client) ||
          _closed ||
          !registry.isEnabled(m.id))
        return;
      if (_covers.length >= 36) _covers.remove(_covers.keys.first);
      _badCovers.remove(url);
      _covers[url] = MemoryImage(bytes);
    } catch (_) {
      if (!identical(_inflight[url], client)) return;
      if (_badCovers.length >= 96) _badCovers.clear();
      _badCovers[url] = DateTime.now().add(const Duration(seconds: 45));
    } finally {
      client.close();
      if (identical(_inflight[url], client)) {
        _inflight.remove(url);
        _update();
      }
    }
  }

  @override
  Stream<UiSearchGroup> search(String keyword, {String? sourceId}) =>
      _searchSources(
        keyword,
        sourceId == null
            ? {
                for (final m in registry.manifests)
                  if (registry.isEnabled(m.id) &&
                      _web(m.id)?.autoSearch != false)
                    m.id,
              }
            : {sourceId},
      );

  @override
  Stream<UiSearchGroup> searchSubset(String keyword, Set<String> sources) =>
      _searchSources(keyword, sources.where(registry.isEnabled).toSet());

  Stream<UiSearchGroup> _searchSources(String keyword, Set<String> ids) {
    _detectForRequestedPage(ids.where(webProfiles.contains).firstOrNull);
    final stream = registry.search(keyword, sourceIds: ids);
    return stream.map((r) {
      return UiSearchGroup(
        sourceId: r.sourceId,
        errorCode: r.error?.code,
        challenge: canVerify(r.sourceId, r.error) ? r.error : null,
        items: [
          for (final s
              in r.data?.items ??
                  _web(r.sourceId)?.recentSearch(keyword, r.error)?.items ??
                  const <VideoSummary>[])
            UiVideo(
              sourceId: r.sourceId,
              videoId: s.id,
              title: s.title,
              cover: s.cover,
              remark: s.remark,
              year: s.year,
            ),
        ],
      );
    });
  }

  @override
  Future<VideoDetail> detail(UiVideo video) async {
    try {
      return await registry.detail(video.sourceId, video.videoId);
    } on SourceException catch (e) {
      final prior = _web(video.sourceId)?.recentDetail(video.videoId, e);
      if (prior == null) rethrow;
      _cachedDetails[prior] = true;
      return prior;
    }
  }

  @override
  bool isCachedDetail(VideoDetail? d) => d != null && _cachedDetails[d] == true;
  UiVideo _saved(LibraryTitle s, [WatchPoint? p]) => UiVideo(
    sourceId: s.sourceId,
    videoId: s.videoId,
    title: s.title,
    episodeCount: s.episodeCount,
    cover: s.cover == null ? null : Uri.tryParse(s.cover!),
    lineId: p?.lineId,
    episodeId: p?.episodeId,
    episodeTitle: p?.episodeLabel,
    positionMs: p?.resumeMs ?? 0,
    durationMs: p?.durationMs ?? 0,
    completed: p?.completed ?? false,
    next: p?.next,
  );
  LibraryTitle _snapshot(UiVideo v) => LibraryTitle(
    sourceId: v.sourceId,
    videoId: v.videoId,
    title: v.title,
    cover: v.cover?.toString(),
    episodeCount: v.episodeCount,
    sourceName: registry.contains(v.sourceId)
        ? registry.provider(v.sourceId).manifest.name
        : '已移除',
  );
  Future<void> _refreshLibrary() async {
    _history = [for (final p in await db.history()) _saved(p.video, p)];
    _favorites = [for (final v in await db.favorites()) _saved(v)];
    _update();
  }

  @override
  Future<void> setFavorite(UiVideo video, bool favorite) async {
    await db.setFavorite(_snapshot(video), favorite);
    await _refreshLibrary();
  }

  @override
  Future<void> removeHistory(UiVideo video) async {
    await flush();
    await db.removeHistory(video.sourceId, video.videoId);
    await recent.forget(video.sourceId, video.videoId);
    await _refreshLibrary();
  }

  @override
  Future<void> setSourceEnabled(String id, bool enabled) =>
      setSourcesEnabled([id], enabled);

  Future<void> setSourcesEnabled(List<String> ids, bool enabled) async {
    if (_closed || !ids.every(registry.contains)) {
      throw const SourceException('CANCELLED');
    }
    final changed = ids
        .where((id) => registry.isEnabled(id) != enabled)
        .toSet();
    _selection.clear();
    for (final id in changed) {
      registry.setEnabled(id, enabled);
    }
    try {
      if (!enabled) {
        for (final id in changed) {
          await queue.pauseSource(id);
          await recent.forget(id);
        }
      }
      await _saveSources();
    } catch (_) {
      if (!_closed) {
        for (final id in changed) {
          if (registry.contains(id)) registry.setEnabled(id, !enabled);
        }
      }
      rethrow;
    } finally {
      _update();
    }
  }

  Future<void> _saveSources() => db.transaction(() async {
    await db.setSetting('disabled', [
      for (final m in registry.manifests)
        if (!registry.isEnabled(m.id)) m.id,
    ]);
  });
  @override
  Future<void> installSource(BuildContext context) async {
    if (isDemo || _installing || _closed) return;
    final selected = await promptSource(
      context,
      registry.manifests.map((m) => m.id).toSet(),
    );
    if (selected == null || selected.isEmpty || _closed) return;
    await installBatch(selected);
    if (context.mounted) {
      ScaffoldMessenger.maybeOf(
        context,
      )?.showSnackBar(SnackBar(content: Text('已安装并启用 ${selected.length} 个片源')));
    }
  }

  Future<void> importManifest(SourceManifest m) =>
      installPlugin(InstalledPlugin.fromJson(m.toJson()));

  Future<void> installPlugin(InstalledPlugin plugin) => installBatch([plugin]);

  bool _installing = false;

  /// Preflight the complete selection before writing any file. A registry
  /// entry is never replaced, and a failed commit rolls back only new IDs.
  Future<void> installBatch(List<InstalledPlugin> input) async {
    if (isDemo || _closed || _installing || input.isEmpty)
      throw const SourceException('POLICY_DENIED');
    if (registry.manifests.length + input.length > PluginFolder.maxPlugins)
      throw const SourceException('PLUGIN_LIMIT');
    _installing = true;
    final providers = <String, SourceProvider>{};
    final added = <String>[], registered = <String>[];
    try {
      final plugins = input
          .map((p) => InstalledPlugin.fromJson(p.toJson()))
          .toList();
      for (final plugin in plugins) {
        final m = plugin.manifest;
        if (registry.contains(m.id) || providers.containsKey(m.id))
          throw const SourceException('POLICY_DENIED');
        final origin = await db.setting('origin:${m.id}');
        if (origin != null && origin != m.baseUrl.toString())
          throw const SourceException('PLUGIN_ORIGIN_CHANGED');
        providers[m.id] = _provider(plugin);
      }
      await pluginFolder.requireSpace(plugins.length);
      for (final plugin in plugins) {
        if (_closed) throw const SourceException('CANCELLED');
        await pluginFolder.add(plugin);
        added.add(plugin.manifest.id);
      }
      await db.transaction(() async {
        for (final m in providers.values.map((v) => v.manifest)) {
          await db.setSetting('origin:${m.id}', m.baseUrl.toString());
        }
        if (_closed) throw const SourceException('CANCELLED');
        for (final entry in providers.entries) {
          registry.register(entry.value);
          registered.add(entry.key);
          if (entry.value is WebSourceProvider) webProfiles.add(entry.key);
        }
        await db.setSetting('disabled', [
          for (final item in registry.manifests)
            if (!registry.isEnabled(item.id)) item.id,
        ]);
      });
    } catch (_) {
      for (final id in registered.reversed) {
        if (!_closed && registry.contains(id)) registry.remove(id);
        webProfiles.remove(id);
      }
      var incomplete = false;
      for (final id in added.reversed) {
        try {
          await pluginFolder.detach(id);
        } catch (_) {
          incomplete = true;
        }
      }
      if (incomplete) throw const SourceException('PLUGIN_ROLLBACK_FAILED');
      rethrow;
    } finally {
      _installing = false;
    }
    if (supportsLocalProxy) _applyProxy(_explicitProxy ?? _autoProxy);
    _update();
  }

  @override
  Future<void> removeSource(String id) async {
    if (isDemo || _closed || !registry.contains(id))
      throw const SourceException('POLICY_DENIED');
    await pluginFolder.detach(id);
    registry.setEnabled(id, false);
    await queue.pauseSource(id);
    await recent.forget(id);
    _lineTimes.forget(id);
    _sourceScores.remove(id);
    await db.setSetting(LineTimes.setting, _lineTimes.snapshot());
    registry.remove(id);
    webProfiles.remove(id);
    await _saveSources();
    if (supportsLocalProxy) _applyProxy(_explicitProxy ?? _autoProxy);
    _update();
  }

  void _playbackPriority(
    bool busy, {
    bool keepSearch = false,
    DownloadPlayback? starting,
  }) {
    _priority = busy;
    if (busy) updates?.feed.cancel();
    final window = _playerWindow;
    final source = window?.request.sourceId;
    var playing = starting;
    if (busy &&
        _probe == null &&
        window != null &&
        source != null &&
        window.request.source != null) {
      final choice = window.session.requestedChoice;
      playing = queue.playbackFor(
        source,
        window.request.detail.id,
        choice.line.id,
        choice.episode.id,
      );
    }
    queue.prioritizePlayback(busy, playing: playing);
    if (busy) {
      if (!keepSearch) registry.cancelSearch();
      _cancelCovers();
    }
  }

  void _saveProgress(UiVideo v, VideoDetail d, PlaybackProgress p) {
    final episode = d.episode(p.lineId, p.episodeId);
    final line = d.lines.firstWhere((e) => e.id == p.lineId);
    final prior = _history
        .followedBy(_favorites)
        .where(v.sameVideo)
        .firstOrNull;
    final title = LibraryTitle(
      sourceId: v.sourceId,
      videoId: d.id,
      title: d.title,
      sourceName: registry.contains(v.sourceId)
          ? registry.provider(v.sourceId).manifest.name
          : '已移除',
      episodeCount: d.complete
          ? line.episodes.length
          : (prior?.episodeCount ?? v.episodeCount),
      // Reuse the verified thumbnail already shown by the detail page. Some
      // providers supply a different, uncached image on the detail endpoint.
      cover:
          (_covers.containsKey(v.cover)
                  ? v.cover
                  : d.cover ?? v.cover ?? prior?.cover)
              ?.toString(),
    );
    final next = p.completed
        ? nextNumberedEpisode((line: line, episode: episode))?.episode
        : null;
    final point = WatchPoint(
      video: title,
      next: next == null || !isSafeCatalogId(next.title)
          ? null
          : (id: next.id, title: next.title, number: episodeNumber(next)!),
      lineId: p.lineId,
      episodeId: p.episodeId,
      episodeLabel: episode.title,
      positionMs: p.positionMs.clamp(0, 1 << 52).toInt(),
      durationMs: p.durationMs.clamp(0, 1 << 52).toInt(),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
      completed: p.completed,
    );
    _persist(() async {
      await db.savePoint(point);
      _history = [
        _saved(title, point),
        ..._history.where((e) => !e.sameVideo(v)),
      ];
      _update();
    });
  }

  void _recordAttempt(Map<String, dynamic> s) {
    if (_closed ||
        isDemo ||
        _network == 'unknown' ||
        s['network'] != _speedNetwork(s['sourceId'] as String))
      return;
    _persist(() async {
      await db.recordSpeed(s['attemptId'] as String, s['at'] as int, s);
      _samples = await db.speedSamples();
      _update();
    });
  }

  @override
  Future<void> play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
  }) => _play(context, video, detail: detail);

  @override
  Future<void> playWithRecovery(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
    ValueChanged<int?>? requestAnother,
  }) => _play(context, video, detail: detail, requestAnother: requestAnother);

  /// Offline history and the download screen use one stable canonical list.
  /// Never make a network request just to reopen a completed local episode.
  Future<VideoDetail?> localDetail(UiVideo v) async {
    final lineId = v.lineId, episodeId = v.episodeId;
    if (lineId == null || episodeId == null) return null;
    final siblings = queue.completedLine(v.sourceId, v.videoId, lineId);
    final selected = siblings
        .where((d) => d.episodeId == episodeId)
        .firstOrNull;
    if (selected == null || await queue.local(selected.id) == null) return null;
    return VideoDetail(
      id: v.videoId,
      title: v.title,
      pluginId: v.sourceId,
      complete: false,
      lines: [
        PlayLine(
          id: lineId,
          name: '离线',
          episodes: [
            for (final j in siblings)
              Episode(
                id: j.episodeId,
                title: j.episodeLabel,
                number: j.episodeNumber,
              ),
          ],
        ),
      ],
    );
  }

  Future<VideoDetail> _loadForPlayback(
    BuildContext context,
    UiVideo video,
  ) async {
    if (!context.mounted) throw const SourceException('CANCELLED');
    final nav = Navigator.of(context);
    DialogRoute<void>? notice;
    final delay = Timer(const Duration(milliseconds: 350), () {
      if (!context.mounted || _closed || !nav.mounted) return;
      final route = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) registry.cancelDetails();
          },
          child: AlertDialog(
            title: const Text('正在获取选集'),
            content: const LinearProgressIndicator(),
            actions: [
              TextButton(
                onPressed: registry.cancelDetails,
                child: const Text('取消'),
              ),
            ],
          ),
        ),
      );
      notice = route;
      unawaited(nav.push(route));
    });
    try {
      return await detail(video);
    } finally {
      delay.cancel();
      if (nav.mounted && notice?.isActive == true) nav.removeRoute(notice!);
    }
  }

  Future<void> _play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
    bool offline = false,
    ValueChanged<int?>? requestAnother,
  }) async {
    if (_closed || _probe != null) return;
    final existing = _playerWindow;
    if (existing?.floating == true) {
      final target = existing!.session.requestedChoice;
      final same =
          existing.request.sourceId == video.sourceId &&
          existing.request.detail.id == video.videoId &&
          (video.lineId == null || target.line.id == video.lineId) &&
          (video.episodeId == null || target.episode.id == video.episodeId);
      if (same) {
        await existing.restore();
        return;
      }
      existing.close();
    }
    if (_playing) return;
    final watch = Stopwatch()..start();
    _playing = true;
    final id = video.sourceId;
    final diagnostics = isDemo ? null : activityLog.trace(sourceId: id);
    final starting = !offline && video.lineId != null && video.episodeId != null
        ? queue.playbackFor(id, video.videoId, video.lineId!, video.episodeId!)
        : null;
    _playbackPriority(true, starting: starting);
    final playbackNetwork = _network;
    Future<VideoDetail> loadDetail() => diagnostics == null
        ? _loadForPlayback(context, video)
        : diagnostics.run<Future<VideoDetail>>(
            () => _loadForPlayback(context, video),
          );
    try {
      if (detail == null) {
        detail = await localDetail(video);
        if (detail != null) offline = true;
      }
      if (offline && detail == null) throw const SourceException('NOT_FOUND');
      if (!offline && !registry.isEnabled(id))
        throw const SourceException('CANCELLED');
      if (!offline) _detectForRequestedPage(id);
      final adapter = offline ? null : registry.provider(id);
      if (detail == null &&
          adapter is WebSourceProvider &&
          video.lineId != null &&
          video.episodeId != null) {
        detail = recent.restore(
          adapter,
          video.videoId,
          video.lineId!,
          video.episodeId!,
        );
      }
      if (detail == null) {
        try {
          detail = await loadDetail();
        } on SourceException catch (e) {
          if (!context.mounted || !canVerify(id, e)) rethrow;
          // Opening a saved title can require verification before the player
          // route exists. Prompt first, then retry this detail request once.
          final go = await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: Text(e.code == 'LOGIN_REQUIRED' ? '此片源需要登录' : '此片源需要验证'),
              content: Text('前往${adapter!.manifest.name}操作后，继续播放所选剧集。'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('前往原站'),
                ),
              ],
            ),
          );
          if (go != true ||
              !context.mounted ||
              !await verify(context, id, e) ||
              !context.mounted)
            return;
          watch.reset();
          detail = await loadDetail();
        }
      }
      final d = detail;
      if (!context.mounted || _closed) return;
      if (d.id != video.videoId || (d.pluginId != null && d.pluginId != id)) {
        throw const SourceException('INVALID_RESPONSE');
      }
      final l = d.lines
          .where(
            (l) =>
                l.episodes.isNotEmpty &&
                (video.lineId == null || l.id == video.lineId),
          )
          .firstOrNull;
      if (l == null) throw const SourceException('NOT_FOUND');
      final ep = d.episode(l.id, video.episodeId ?? l.episodes.first.id);
      final hint = video.suggestedNumber;
      if (hint != null &&
          (episodeNumber(ep) != hint ||
              l.episodes
                      .where((e) => episodeNumber(e) == hint)
                      .take(2)
                      .length !=
                  1)) {
        throw const SourceException('EPISODE_CHANGED');
      }
      final source = offline ? null : registry.provider(id);
      final point = await db.point(id, d.id, l.id, ep.id);
      if (!context.mounted || _closed) return;
      Future<Uri?> cached(PlayLine actual, Episode e) async {
        final job = queue.items
            .where(
              (j) =>
                  j.sourceId == id &&
                  j.videoId == d.id &&
                  j.lineId == actual.id &&
                  j.episodeId == e.id &&
                  j.canPlayOffline,
            )
            .firstOrNull;
        final local = job == null ? null : await queue.local(job.id);
        if (local == null && offline) throw const SourceException('NOT_FOUND');
        return local;
      }

      Future<MediaTarget> resolve(PlayLine actual, Episode e) {
        if (offline) throw const SourceException('NOT_FOUND');
        final future = _selection.resolve(id, d.id, actual.id, e.id);
        _openingMedia = (
          jobId: queue.playbackFor(id, d.id, actual.id, e.id).id,
          provider: registry.provider(id),
          future: future,
        );
        return future;
      }

      void prepareCandidate(PlayLine line, Episode episode) {
        if (_closed ||
            !registry.isEnabled(id) ||
            _probe != null ||
            !const {'wifi', 'ethernet'}.contains(_network) ||
            queue.hasCompleted(id, d.id, line.id, episode.id))
          return;
        _selection.prepare(id, d.id, line.id, episode.id);
      }

      final request = PlayerRequest(
        hlsVault: queue.hlsVault,
        detail: d,
        lineId: l.id,
        episodeId: ep.id,
        preferences: playbackPreferences,
        onPreferences: updatePlaybackPreferences,
        canPrepare: () =>
            !offline &&
            !isDemo &&
            !_closed &&
            const {'wifi', 'ethernet'}.contains(_network),
        preparedMedia: !offline && !isDemo
            ? (line, episode) => _selection.peek(id, d.id, line.id, episode.id)
            : null,
        prepareNext: !offline && !isDemo ? prepareCandidate : null,
        source: source,
        sourceId: id,
        builtIn: webProfiles.contains(id),
        segmentOrigins: _web(id)?.rules.segmentOrigins ?? const [],
        resolveLine: resolve,
        downloadFor: offline || isDemo
            ? null
            : (line, episode) {
                final reader = queue.playbackFor(id, d.id, line.id, episode.id);
                if (_priority) queue.prioritizePlayback(true, playing: reader);
                return reader;
              },
        automaticLines: !offline && !isDemo,
        manualLine: video.manualLine,
        onLineUnavailable: (choice) {
          if (_closed ||
              source == null ||
              _network != playbackNetwork ||
              !canTestLines(id))
            return;
          if (!_lineTimes.invalidate(
            source.manifest,
            _speedNetwork(id),
            d,
            choice,
          ))
            return;
          _persist(
            () => db.setSetting(LineTimes.setting, _lineTimes.snapshot()),
          );
          _update();
        },
        lineTimings: offline || !canTestLines(id)
            ? null
            : (choice) => lineTimings(id, d, choice),
        measureLines: offline || !canTestLines(id)
            ? null
            : (context, choice, fullscreen, single) => testLines(
                context,
                id,
                d,
                choice,
                single: single,
                fullscreen: fullscreen,
                inPlayer: true,
              ),
        lineRating: (line, warm) => _rating(id, line, warm),
        cancelResolve: registry.cancelPlayback,
        cancelPreparation: _selection.clear,
        prepareAlternative: !offline && !isDemo ? prepareCandidate : null,
        requestAnother: !offline && sources.any((s) => s.enabled && s.id != id)
            ? requestAnother
            : null,
        onChallenge: !offline && _web(id) != null
            ? (context, error) => verify(context, id, error)
            : null,
        localOnLine: cached,
        savedDuration: Duration(
          milliseconds: video.positionMs > 0 && video.durationMs > 0
              ? video.durationMs
              : point?.durationMs ?? 0,
        ),
        startAt: Duration(
          milliseconds: video.positionMs > 0
              ? video.positionMs
              : point?.resumeMs ?? 0,
        ),
        preview: isDemo,
        onActiveMedia: (line, episode, target) {
          _openingMedia = null;
          _selection.promoted(id, d.id, line.id, episode.id, target);
        },
        onEpisodeChanged: (e) {
          if (adapter is WebSourceProvider && registry.isEnabled(id)) {
            _persist(() async {
              if (registry.isEnabled(id)) await recent.remember(adapter, d);
            });
          }
        },
        onProgress: (p) => _saveProgress(video, d, p),
        diagnostics: diagnostics,
        onSignal: (signal, value, code) {
          if (signal == PlayerSignal.failed) _openingMedia = null;
        },
        onAttempt: (sample) {
          if (_network == playbackNetwork) _recordAttempt(sample);
        },
        onPlaybackPriority: _playbackPriority,
        startedAt: watch,
        network: _speedNetwork(id),
        captionWidth: captionWidth,
        dragRegion: WindowsFrame.enabled ? dragRegion : null,
        onScreenMode: WindowsFrame.enabled
            ? WindowsFrame.fullscreen
            : (Platform.isWindows || Platform.isMacOS)
            ? windowManager.setFullScreen
            : null,
        onDownloadLine: !offline && canDownload(video)
            ? (ctx, actual, e) async {
                final queued = await showDownloadPicker(
                  ctx,
                  controller: this,
                  video: video,
                  detail: d,
                  line: actual,
                  episodeId: e.id,
                );
                if (queued && ctx.mounted) {
                  ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(
                    const SnackBar(
                      duration: Duration(seconds: 2),
                      content: Text('已加入下载队列，可在「下载」中查看进度'),
                    ),
                  );
                }
              }
            : null,
      );
      late final CinePlayerWindow window;
      window = CinePlayerWindow(
        request,
        onClose: () {
          if (_playerWindow != window) return;
          _playerWindow = null;
          _finishPlayback();
        },
      );
      _playerWindow = window;
      await window.open(context);
    } on SourceException catch (e, stack) {
      if (e.code != 'CANCELLED')
        diagnostics?.record(
          RuntimeStage.playbackError,
          level: LogLevel.error,
          code: e.code,
          ms: watch.elapsedMilliseconds,
          error: e,
          stack: stack,
        );
      rethrow;
    } finally {
      // Minimizing returns control to the underlying page. Keep ownership of
      // the stream and history callbacks until this particular session ends.
      if (_playerWindow == null && _playing) _finishPlayback();
      await flush();
    }
  }

  void _finishPlayback() {
    if (_closed || !_playing) return;
    _openingMedia = null;
    _selection.released();
    _selection.clear();
    registry.cancelPlayback();
    _playing = false;
    _playbackPriority(false);
    _update();
  }

  Future<TransferGrant> _grant(DownloadItem item) async {
    final id = item.sourceId;
    if (!registry.isEnabled(id) ||
        !registry.provider(id).manifest.supportsPlayback) {
      throw const TransferFailure('DOWNLOAD_DENIED');
    }
    try {
      final source = registry.provider(id);
      MediaTarget? target = _selection.takeForDownload(
        id,
        item.videoId,
        item.lineId,
        item.episodeId,
      );
      // A user can enqueue the current episode before the first frame. Join
      // only the matching in-flight resolution, without owning its cancel token.
      final opening = _openingMedia;
      if (target == null &&
          opening?.jobId == item.id &&
          identical(opening?.provider, source)) {
        _openingMedia = null;
        try {
          final pending = await opening!.future.timeout(
            const Duration(seconds: 3),
          );
          if (!pending.isExpired(margin: const Duration(seconds: 15)))
            target = pending;
        } catch (_) {
          // The player may have switched lines. The job has its own resolver.
        }
        if (_closed ||
            !registry.isEnabled(id) ||
            !identical(registry.provider(id), source) ||
            item.state != DownloadState.resolving)
          throw const TransferFailure('CANCELLED');
      }
      target ??= await registry.resolveDownload(
        id,
        downloadId: item.id,
        videoId: item.videoId,
        lineId: item.lineId,
        episodeId: item.episodeId,
      );
      target.validateFor(source.manifest);
      if (target.isExpired(margin: const Duration(seconds: 15)))
        throw const TransferFailure('EXPIRED');
      return TransferGrant.playback(
        url: target.url,
        media: target,
        allowOfflineKeys: !target.downloadForbidden,
        expiresAt: target.expiresAt,
        skipAds: playbackPreferences.skipAds,
        format: target.type,
        manifest: source.manifest,
        segmentOrigins: _web(id)?.rules.segmentOrigins ?? const [],
      );
    } on SourceException catch (e) {
      throw TransferFailure(e.code);
    }
  }

  @override
  bool get supportsQueueControls => !isDemo;
  @override
  bool get changingQueue => queue.batchBusy;
  @override
  int get ignoredDownloads => queue.unreadableRows;
  @override
  Future<int> changeQueue(UiQueueAction action) async {
    try {
      return await switch (action) {
        UiQueueAction.pauseAll => queue.pauseAll(),
        UiQueueAction.resumePaused => queue.resumePaused(),
        UiQueueAction.retryFailed => queue.retryFailed(),
      };
    } on TransferFailure catch (e) {
      throw SourceException(e.code);
    }
  }

  @override
  List<UiDownload> get downloads => [
    for (final d in queue.items)
      UiDownload(
        id: d.id,
        video: UiVideo(
          sourceId: d.sourceId,
          videoId: d.videoId,
          title: d.title,
          lineId: d.lineId,
          episodeId: d.episodeId,
          episodeTitle: d.episodeLabel,
        ),
        state: UiDownloadState.values.byName(d.state.name),
        bytes: d.bytes,
        bytesPerSecond: d.bytesPerSecond,
        partCount: d.partCount,
        partsDone: d.partsDone,
        workers: d.workers,
        joining: d.joining,
        encrypted: d.encrypted,
        waitingForWifi: d.waitingForWifi && autoResumeWifi,
        offlineUntil: d.offlineUntil,
        secondsLeft: d.secondsLeft,
        totalBytes: d.total,
        quality: d.quality == 'auto' ? null : d.quality,
        errorCode: d.failure,
      ),
  ];
  @override
  Future<void> enqueue(
    UiVideo v,
    VideoDetail detail,
    PlayLine line,
    List<Episode> episodes,
  ) async {
    if (isDemo ||
        !registry.isEnabled(v.sourceId) ||
        detail.id != v.videoId ||
        (detail.pluginId != null && detail.pluginId != v.sourceId)) {
      throw const SourceException('POLICY_DENIED');
    }
    final m = registry.provider(v.sourceId).manifest;
    if (!m.supportsPlayback || !canDownload(v))
      throw const SourceException('POLICY_DENIED');
    for (final e in episodes) {
      final actual = detail.episode(line.id, e.id);
      await queue.enqueue(
        DownloadItem(
          sourceId: v.sourceId,
          videoId: v.videoId,
          lineId: line.id,
          episodeId: actual.id,
          title: detail.title,
          sourceName: m.name,
          episodeLabel: actual.title,
          episodeNumber: actual.number,
          episodeOrder: line.episodes.indexWhere((ep) => ep.id == e.id),
        ),
      );
    }
  }

  /// The queue already knows the exact episode and route. Opening it must
  /// not wait for a second request for the source's detail page.
  Future<void> _playTransfer(BuildContext context, UiDownload row) async {
    final job = queue.items.where((j) => j.id == row.id).firstOrNull;
    if (job == null) throw const SourceException('NOT_FOUND');
    if (job.canPlayOffline) {
      await _play(context, row.video, offline: true);
      return;
    }
    if (!canDownload(row.video) ||
        job.storedOnly ||
        job.state == DownloadState.failed) {
      throw const SourceException('UNAVAILABLE');
    }
    if (job.state == DownloadState.paused) {
      try {
        await queue.resume(job.id);
      } on TransferFailure catch (error) {
        throw SourceException(error.code);
      }
    }
    if (!context.mounted || _closed) return;
    final siblings =
        queue.items
            .where(
              (j) =>
                  j.sourceId == job.sourceId &&
                  j.videoId == job.videoId &&
                  j.lineId == job.lineId &&
                  j.quality == job.quality &&
                  (!j.storedOnly && j.state != DownloadState.failed),
            )
            .toList()
          ..sort(
            (a, b) => (a.episodeOrder ?? a.created).compareTo(
              b.episodeOrder ?? b.created,
            ),
          );
    final detail = VideoDetail(
      id: job.videoId,
      title: job.title,
      pluginId: job.sourceId,
      complete: false,
      lines: [
        PlayLine(
          id: job.lineId,
          name: '下载列表',
          episodes: [
            for (final item in siblings)
              Episode(
                id: item.episodeId,
                title: item.episodeLabel,
                number: item.episodeNumber,
              ),
          ],
        ),
      ],
    );
    await _play(context, row.video, detail: detail);
  }

  @override
  Future<void> downloadAction(
    BuildContext context,
    UiDownload download,
    UiDownloadAction action,
  ) async {
    if (queue.batchBusy && action != UiDownloadAction.play)
      throw const SourceException('QUEUE_BUSY');
    final id = download.id;
    switch (action) {
      case UiDownloadAction.stream:
        await _playTransfer(context, download);
      case UiDownloadAction.pause:
        await queue.pause(id);
      case UiDownloadAction.resume:
        await queue.resume(id);
      case UiDownloadAction.remove:
        await queue.remove(id);
      case UiDownloadAction.verify:
        final check = activityLog.trace(sourceId: download.video.sourceId);
        final clock = Stopwatch()..start();
        try {
          await queue.verifySaved(id);
          check.record(
            RuntimeStage.fileCheck,
            ms: clock.elapsedMilliseconds,
            bytes: download.bytes,
          );
        } on TransferFailure catch (e, stack) {
          check.record(
            RuntimeStage.fileCheck,
            level: LogLevel.error,
            ms: clock.elapsedMilliseconds,
            code: e.code,
            error: e,
            stack: stack,
          );
          throw SourceException(e.code);
        }
        if (context.mounted) {
          ScaffoldMessenger.maybeOf(
            context,
          )?.showSnackBar(const SnackBar(content: Text('文件和索引校验通过，未验证离线播放')));
        }
      case UiDownloadAction.play:
        final v = download.video;
        final d = await localDetail(v);
        if (d == null) {
          final code = queue.items
              .where((j) => j.id == id)
              .firstOrNull
              ?.failure;
          throw SourceException(code ?? 'NOT_FOUND');
        }
        if (!context.mounted) return;
        await _play(context, v, detail: d, offline: true);
    }
  }
}
