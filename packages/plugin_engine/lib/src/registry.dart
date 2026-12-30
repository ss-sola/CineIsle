part of '../cineisle_plugin_engine.dart';

final class SourceSearchResult {
  const SourceSearchResult.success(this.sourceId, SearchPage value)
      : data = value,
        error = null;
  const SourceSearchResult.failure(this.sourceId, SourceException failure)
      : error = failure,
        data = null;
  final String sourceId;
  final SearchPage? data;
  final SourceException? error;
  bool get isSuccess => data != null;
}

class _CancelToken {
  _CancelToken([this.downloadId]);
  final String? downloadId;
  static final _key = Object();
  static _CancelToken? get current => Zone.current[_key] as _CancelToken?;
  final _done = Completer<void>();
  bool get isCancelled => _done.isCompleted;
  Future<void> get cancelled => _done.future;
  String _code = 'CANCELLED';
  void cancel([String code = 'CANCELLED']) {
    if (isCancelled) return;
    _code = code;
    _done.complete();
  }

  void check() {
    if (isCancelled) throw SourceException(_code);
  }

  Future<T> run<T>(Future<T> Function() task, Duration timeout) async {
    check();
    final timer = Timer(timeout, () => cancel('TIMEOUT'));
    try {
      final work = runZoned<Future<T>>(
        () => Future<T>.sync(task),
        zoneValues: {_key: this},
      );
      final stopped = cancelled.then<T>((_) => throw SourceException(_code));
      final result = await Future.any<T>([work, stopped]);
      check();
      return result;
    } finally {
      timer.cancel();
    }
  }
}

class _Slot {
  _Slot(this.provider, this.enabled);
  final SourceProvider provider;
  bool enabled;
  int revision = 0;
  final tasks = <_CancelToken>{};

  void invalidate() {
    revision++;
    for (final t in tasks) {
      t.cancel();
    }
    tasks.clear();
    final adapter = provider;
    if (adapter is WebSourceProvider) adapter.invalidate();
  }
}

/// Instance-scoped search scheduler. A new query supersedes all previous search
/// callbacks but never queues behind a detail or playback request.
class SourceRegistry {
  SourceRegistry({
    Iterable<SourceProvider> providers = const [],
    this.concurrency = 4,
    this.timeout = const Duration(seconds: 20),
    this.detailTimeout = const Duration(seconds: 30),
    this.playTimeout = const Duration(seconds: 60),
  }) {
    if (concurrency < 1 || concurrency > 4)
      throw RangeError.range(concurrency, 1, 4, 'concurrency');
    if ([timeout, detailTimeout, playTimeout].any((d) => d <= Duration.zero)) {
      throw ArgumentError('Timeout must be positive');
    }
    for (final provider in providers) {
      register(provider);
    }
  }

  /// Bind transport cleanup to this invocation. Outside the registry there is no token.
  static Future<void>? get currentCancellation =>
      _CancelToken.current?.cancelled;

  /// Set only by the host. Child work inherits the playback or download trace.
  RuntimeTrace Function(String sourceId)? traceFor;
  final int concurrency;
  final Duration timeout, detailTimeout, playTimeout;
  final _slots = <_Slot>[];
  final _playback = <_CancelToken>{};
  final _details = <_CancelToken>{};
  void Function()? _cancelRound;
  bool _disposed = false;

  List<SourceManifest> get manifests =>
      List.unmodifiable(_slots.map((s) => s.provider.manifest));
  bool isEnabled(String id) => _find(id)?.enabled ?? false;
  bool contains(String id) => _find(id) != null;

  _Slot? _find(String id) {
    for (final s in _slots) {
      if (s.provider.manifest.id == id) return s;
    }
    return null;
  }

  _Slot _require(String id) {
    if (_disposed) throw const SourceException('CANCELLED');
    final s = _find(id);
    if (s == null) throw const SourceException('NOT_FOUND');
    return s;
  }

  SourceProvider provider(String id) => _require(id).provider;

  void _checkCapabilities(SourceProvider provider) {
    if (!provider.manifest.supportsPlayback) {
      throw const SourceException('INVALID_ARGUMENT', field: 'capabilities');
    }
  }

  void register(SourceProvider provider, {bool enabled = true}) {
    _checkCapabilities(provider);
    if (_disposed) throw StateError('Registry disposed');
    final id = provider.manifest.id;
    if (contains(id))
      throw const SourceException('INVALID_ARGUMENT', field: 'id');
    _slots.add(_Slot(provider, enabled));
  }

  /// Use only after checking identity and pinning the site origin.
  void replace(SourceProvider provider) {
    _checkCapabilities(provider);
    final s = _require(provider.manifest.id);
    s.invalidate();
    _slots[_slots.indexOf(s)] = _Slot(provider, s.enabled);
  }

  void setEnabled(String id, bool enabled) {
    final slot = _require(id);
    if (slot.enabled == enabled) return;
    slot.enabled = enabled;
    slot.invalidate();
  }

  void remove(String id) {
    final slot = _require(id);
    slot.invalidate();
    _slots.remove(slot);
  }

  Future<T> _invoke<T>(_Slot slot, Set<_CancelToken> group, Duration deadline,
      Future<T> Function(SourceProvider) fn,
      [String? downloadId]) async {
    if (_disposed || !slot.enabled) throw const SourceException('CANCELLED');
    final token = _CancelToken(downloadId);
    slot.tasks.add(token);
    group.add(token);
    final stage = identical(group, _details)
        ? RuntimeStage.detail
        : identical(group, _downloads)
            ? RuntimeStage.downloadResolve
            : identical(group, _playback)
                ? RuntimeStage.resolve
                : RuntimeStage.search;
    final trace =
        RuntimeTrace.current ?? traceFor?.call(slot.provider.manifest.id);
    final clock = trace == null ? null : (Stopwatch()..start());
    try {
      Future<T> invoke() => token.run(() => fn(slot.provider), deadline);
      final result = await (trace == null ? invoke() : trace.run(invoke));
      trace?.record(stage,
          ms: clock?.elapsedMilliseconds,
          value: result is SearchPage
              ? result.items.length
              : result is VideoDetail
                  ? result.lines.length
                  : null,
          format: result is MediaTarget
              ? MediaFormat.values
                  .where((f) => f.name == result.type)
                  .firstOrNull
              : null);
      return result;
    } catch (error, stack) {
      final code = error is SourceException
          ? error.code
          : error is TimeoutException
              ? 'TIMEOUT'
              : 'UNAVAILABLE';
      if (code != 'CANCELLED') {
        trace?.record(
            stage == RuntimeStage.search ? RuntimeStage.searchFailed : stage,
            level: LogLevel.error,
            code: code,
            ms: clock?.elapsedMilliseconds,
            error: error,
            stack: stack);
      }
      if (error is SourceException) rethrow;
      throw SourceException(code);
    } finally {
      slot.tasks.remove(token);
      group.remove(token);
    }
  }

  /// Every enabled source receives at most one task per round. Result identity
  /// is source ID + video ID; never coalesce two sources or seasons by title.
  Stream<SourceSearchResult> search(
    String keyword, {
    int page = 1,
    Iterable<String>? sourceIds,
  }) {
    if (_disposed) throw StateError('Registry disposed');
    cancelSearch();
    final query = normalizeKeyword(keyword);
    if (page < 1)
      throw const SourceException('INVALID_ARGUMENT', field: 'page');
    final requested = sourceIds?.toSet();
    final jobs = <(_Slot, int)>[
      for (final s in _slots)
        if (s.enabled &&
            (requested == null || requested.contains(s.provider.manifest.id)))
          (s, s.revision),
    ];
    final group = <_CancelToken>{};
    bool stopped = false;
    int next = 0;
    late final StreamController<SourceSearchResult> output;
    void stop() {
      if (stopped) return;
      stopped = true;
      for (final token in group) {
        token.cancel();
      }
      if (!output.isClosed) unawaited(output.close());
    }

    bool valid(_Slot slot, int revision) =>
        !stopped && slot.enabled && slot.revision == revision;
    Future<void> worker() async {
      while (!stopped && next < jobs.length) {
        final (slot, revision) = jobs[next++];
        if (!valid(slot, revision)) continue;
        final source = slot.provider.manifest.id;
        try {
          final data = await _invoke(
            slot,
            group,
            timeout,
            (p) => p.search(query, page: page),
          );
          if (!valid(slot, revision)) continue;
          final seen = <String>{};
          final unique = data.items.where((item) => seen.add(item.id)).toList();
          final result = SearchPage.fromJson(
            SearchPage(
              page: data.page,
              items: unique,
              hasMore: data.hasMore,
            ).toJson(),
            expectedPage: page,
            manifest: slot.provider.manifest,
          );
          output.add(SourceSearchResult.success(source, result));
        } on SourceException catch (e) {
          if (valid(slot, revision))
            output.add(SourceSearchResult.failure(source, e));
        } catch (_) {
          if (valid(slot, revision))
            output.add(
              SourceSearchResult.failure(
                source,
                const SourceException('INVALID_RESPONSE'),
              ),
            );
        }
      }
    }

    void listen() {
      if (stopped) return;
      unawaited(
        Future.wait([for (int i = 0; i < concurrency; i++) worker()])
            .then<void>((_) {
          if (!output.isClosed) unawaited(output.close());
        }),
      );
    }

    output = StreamController<SourceSearchResult>(
      onListen: listen,
      onCancel: stop,
    );
    _cancelRound = stop;
    return output.stream.where(
      (event) => jobs.any(
        (job) =>
            job.$1.provider.manifest.id == event.sourceId &&
            valid(job.$1, job.$2),
      ),
    );
  }

  void cancelSearch() {
    _cancelRound?.call();
    _cancelRound = null;
  }

  // Downloads have a separate cancellation group. Yielding download bandwidth
  // must not abort the very playback request that caused the interruption.
  final _downloads = <_CancelToken>{};
  void cancelDownloadResolution([String? downloadId]) {
    for (final token in _downloads) {
      if (downloadId == null || token.downloadId == downloadId) token.cancel();
    }
  }

  Future<MediaTarget> resolveDownload(
    String sourceId, {
    String? downloadId,
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    _id(videoId);
    _id(lineId);
    _id(episodeId);
    final slot = _require(sourceId);
    final m = slot.provider.manifest;
    if (!m.supportsPlayback) throw const SourceException('POLICY_DENIED');
    final target = await _invoke(
        slot,
        _downloads,
        playTimeout,
        (p) => p.play(videoId: videoId, lineId: lineId, episodeId: episodeId),
        downloadId);
    target.validateFor(m);
    // Preserve the provider declaration for the host's format-aware check.
    // A playlist must be inspected before its encryption state is known.
    return target;
  }

  void cancelPlayback() {
    for (final t in _playback) {
      t.cancel();
    }
  }

  void cancelDetails() {
    for (final t in _details) {
      t.cancel();
    }
  }

  Future<VideoDetail> detail(String sourceId, String videoId) async {
    _id(videoId);
    final slot = _require(sourceId);
    final detail = await _invoke(
      slot,
      _details,
      detailTimeout,
      (p) => p.detail(videoId),
    );
    return VideoDetail.fromJson(
      detail.toJson(),
      manifest: slot.provider.manifest,
      expectedId: videoId,
    );
  }

  Future<MediaTarget> play(
    String sourceId, {
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    _id(videoId);
    _id(lineId);
    _id(episodeId);
    final slot = _require(sourceId);
    final target = await _invoke(
      slot,
      _playback,
      playTimeout,
      (p) => p.play(videoId: videoId, lineId: lineId, episodeId: episodeId),
    );
    target.validateFor(slot.provider.manifest);
    return target;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    traceFor = null;
    cancelSearch();
    for (final slot in _slots) {
      slot.invalidate();
    }
    _slots.clear();
  }
}
