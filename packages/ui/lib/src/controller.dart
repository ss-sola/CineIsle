import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';

import 'activity.dart';

/// The app owns persistence and playback. The shell only manages routes,
/// search input, filters, and the currently selected line and episode.
abstract class CineIsleController extends ChangeNotifier {
  List<UiSource> get sources;
  List<UiVideo> get history;
  List<UiVideo> get favorites;
  List<UiDownload> get downloads;
  final activityLog = ActivityLog();
  Widget? get updateSettings => null;
  bool get canExportLog => false;
  Future<bool> exportLog(String contents) async => false;
  bool _autoWifi = true;
  bool get autoResumeWifi => _autoWifi;
  void setAutoResumeWifi(bool value) {
    if (_autoWifi == value) return;
    _autoWifi = value;
    notifyListeners();
  }

  @override
  void dispose() {
    activityLog.dispose();
    super.dispose();
  }

  /// Emit one result per source, in arrival order. On cancellation stop work.
  Stream<UiSearchGroup> search(String keyword, {String? sourceId});
  Stream<UiSearchGroup> searchSubset(String keyword, Set<String> sources) =>
      search(
        keyword,
        sourceId: sources.length == 1 ? sources.single : null,
      ).where((g) => sources.contains(g.sourceId));
  Future<VideoDetail> detail(UiVideo video);
  bool isCachedDetail(VideoDetail? detail) => false;

  /// The host may prepare only the selected episode's public metadata.
  /// A null selection cancels any outstanding preparation.
  void prepareSelection(UiVideo? video) {}

  /// Push the player with [context]. Resume calls include video.lineId and
  /// video.episodeId, even when [detail] is omitted.
  Future<void> play(BuildContext context, UiVideo video, {VideoDetail? detail});
  Future<void> playWithRecovery(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
    ValueChanged<int?>? requestAnother,
  }) => play(context, video, detail: detail);
  Future<void> setFavorite(UiVideo video, bool favorite);
  Future<void> setSourceEnabled(String sourceId, bool enabled);

  /// Optional actions. The UI hides controls for unavailable capabilities.
  bool canVerify(String id, SourceException? challenge) => false;
  Future<bool> verify(
    BuildContext context,
    String id,
    SourceException challenge,
  ) async => false;
  Future<void> login(BuildContext context, String id) async {}
  bool get canClearSiteCookies => false;
  Future<void> clearSiteCookies() async {}
  bool canDownload(UiVideo video) => sources.any(
    (s) => s.id == video.sourceId && s.enabled && s.allowsDownload,
  );
  PlaybackPreferences _preferences = const PlaybackPreferences();
  PlaybackPreferences get playbackPreferences => _preferences;
  void updatePlaybackPreferences(PlaybackPreferences value) {
    _preferences = value;
    notifyListeners();
  }

  // Host window chrome is optional and has no footprint on mobile.
  double get captionWidth => 0;
  Widget dragRegion(Widget child) => child;

  String? get downloadPath => null;
  String? get pluginPath => null;
  int get invalidPluginCount => 0;
  bool canTestLines(String sourceId) => false;
  Map<String, LineTiming> lineTimings(
    String sourceId,
    VideoDetail detail,
    LineChoice selected,
  ) => const {};
  Future<PlayLine?> testLines(
    BuildContext context,
    String sourceId,
    VideoDetail detail,
    LineChoice selected, {
    String? single,
    bool fullscreen = false,
    bool inPlayer = false,
  }) async => null;
  static const probeLimits = [2, 3, 4];
  int _probeParallelism = 3;
  int get probeParallelism => _probeParallelism;
  void setProbeParallelism(int value) {
    if (!probeLimits.contains(value) || value == _probeParallelism) return;
    _probeParallelism = value;
    notifyListeners();
  }

  bool get canCompareSources => false;
  Object? get comparisonContext => null;
  Future<SourceComparison?> compareSources(
    BuildContext context,
    List<UiVideo> items, {
    int episode = 1,
  }) async => null;
  bool get canTestAllSources => false;
  Future<void> testAllSources(BuildContext context) async {}

  /// Session-only composite times in milliseconds, keyed by source ID.
  Map<String, double> get sourceScores => const {};
  bool get canInstall => false;
  Future<void> installSource(BuildContext context) async {}
  bool hasOffline(UiVideo video) =>
      video.lineId != null &&
      video.episodeId != null &&
      downloads.any(
        (d) =>
            d.state == UiDownloadState.completed &&
            !d.storedOnly &&
            d.video.sameVideo(video) &&
            d.video.lineId == video.lineId &&
            d.video.episodeId == video.episodeId,
      );
  bool get canClearHistory => false;
  Future<void> clearHistory() async {}
  bool get canClearMeasurements => false;
  Future<void> clearMeasurements() async {}
  bool get canRemoveHistory => false;
  Future<void> removeHistory(UiVideo video) async {}
  bool get canRemoveSource => false;
  Future<void> removeSource(String sourceId) async {}
  bool get isDemo => false;
  bool get supportsLocalProxy => false;
  bool get proxyEnabled => false;
  bool get proxyDetected => false;
  bool get canRestoreProxyDetection => false;
  Future<void> restoreProxyDetection() async {}
  Future<void> setProxyEnabled(bool enabled) async {}
  String? speedLabel(String sourceId, {String? lineId}) => null;

  /// Return an image only after validating the artwork domain and redirects.
  ImageProvider? coverFor(UiVideo video) => null;

  /// Already validated artwork only, without scheduling any network work.
  ImageProvider? cachedCover(UiVideo video) => null;
  Future<void> enqueue(
    UiVideo video,
    VideoDetail detail,
    PlayLine line,
    List<Episode> episodes,
  ) => Future.error(UnsupportedError('Downloads are unavailable'));
  bool get supportsQueueControls => false;
  bool get changingQueue => false;
  int get ignoredDownloads => 0;
  Future<int> changeQueue(UiQueueAction action) async => 0;
  Future<void> downloadAction(
    BuildContext context,
    UiDownload download,
    UiDownloadAction action,
  ) => Future.error(UnsupportedError('Downloads are unavailable'));
}

class UiSource {
  const UiSource({
    required this.id,
    required this.name,
    required this.domain,
    required this.enabled,
    this.allowsDownload = false,
    this.removable = false,
    this.canLogin = false,
    this.autoSearch = true,
    this.catalogSize,
  });
  final String id;
  final String name;
  final String domain;
  final bool enabled;
  final bool allowsDownload;
  final bool removable;
  final bool canLogin;
  final bool autoSearch;
  final int? catalogSize;
}

class UiVideo {
  const UiVideo({
    required this.sourceId,
    required this.videoId,
    required this.title,
    this.cover,
    this.remark,
    this.year,
    this.lineId,
    this.episodeId,
    this.episodeTitle,
    this.episodeCount,
    this.positionMs = 0,
    this.durationMs = 0,
    this.completed = false,
    this.manualLine = false,
    this.next,
    this.suggestedNumber,
  });
  final String sourceId, videoId, title;
  final Uri? cover;
  final String? remark;
  final int? year;
  final String? lineId, episodeId, episodeTitle;
  final int? episodeCount;
  final int positionMs, durationMs;
  final bool completed, manualLine;
  final ({String id, String title, int number})? next;
  final int? suggestedNumber;
  UiVideo? get continueTarget {
    if (!completed) return this;
    final offer = next;
    if (offer == null || lineId == null || offer.id == episodeId) return null;
    return UiVideo(
      sourceId: sourceId,
      videoId: videoId,
      title: title,
      cover: cover,
      lineId: lineId,
      episodeId: offer.id,
      episodeTitle: offer.title,
      episodeCount: episodeCount,
      suggestedNumber: offer.number,
    );
  }

  bool sameVideo(UiVideo other) =>
      sourceId == other.sourceId && videoId == other.videoId;
}

/// Explicit measurements live only in the search that requested them.
/// The source AND item ID must match. A second version cannot inherit a time.
typedef ResultReading = ({int? frameMs, String? problem});
typedef ComparisonStart = ({UiVideo video, VideoDetail detail});

class SourceComparison {
  SourceComparison({
    required this.episode,
    required Map<(String, String), ResultReading> readings,
    this.interrupted = false,
    this.start,
  }) : readings = Map.unmodifiable(readings);
  final int episode;
  final Map<(String, String), ResultReading> readings;
  final bool interrupted;
  final ComparisonStart? start;
  ResultReading? forItem(UiVideo item) =>
      readings[(item.sourceId, item.videoId)];
  SourceComparison withoutStart() => start == null
      ? this
      : SourceComparison(
          episode: episode,
          readings: readings,
          interrupted: interrupted,
        );
}

class UiSearchGroup {
  const UiSearchGroup({
    required this.sourceId,
    this.items = const [],
    this.errorCode,
    this.challenge,
  });
  final String sourceId;
  final List<UiVideo> items;
  final SourceException? challenge;
  final String? errorCode;
}

enum UiDownloadState {
  queued,
  resolving,
  downloading,
  paused,
  completed,
  failed,
}

enum UiQueueAction { pauseAll, resumePaused, retryFailed }

enum UiDownloadAction { pause, resume, remove, play, verify, stream }

class UiDownload {
  const UiDownload({
    required this.id,
    required this.video,
    required this.state,
    this.bytes = 0,
    this.bytesPerSecond = 0,
    this.partCount = 0,
    this.partsDone = 0,
    this.workers = 0,
    this.joining = false,
    this.encrypted = false,
    this.waitingForWifi = false,
    this.offlineUntil,
    this.secondsLeft,
    this.totalBytes,
    this.quality,
    this.errorCode,
  });
  final String id;
  final UiVideo video;
  final UiDownloadState state;
  final int bytes, bytesPerSecond;
  final int partCount, partsDone, workers;
  final bool joining, encrypted, waitingForWifi;
  bool get storedOnly =>
      state == UiDownloadState.completed &&
      encrypted &&
      offlineUntil == null &&
      errorCode != null;
  final DateTime? offlineUntil;
  final int? totalBytes, secondsLeft;
  final String? quality;
  final String? errorCode;
}
