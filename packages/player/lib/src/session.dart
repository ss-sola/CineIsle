import 'dart:async';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:flutter/foundation.dart';

import 'android_hls.dart';
import 'attempt.dart';
import 'backend.dart';
import 'line_choice.dart';
import 'media_gateway.dart';
import 'request.dart';

part 'continuation.dart';
part 'next_index.dart';
part 'progress_watch.dart';
part 'seek_state.dart';

typedef BackendFactory = PlaybackBackend Function();

final class _PlaybackItem {
  _PlaybackItem(this.choice, this.backend, this.attempt);
  final LineChoice choice;
  Episode get episode => choice.episode;
  Set<String> visited = const {};
  final PlaybackBackend backend;
  final ViewingAttempt attempt;
  MediaGateway? gateway;
  LocalVod? offline;
  MediaTarget? target;
  String? networkError;
  bool refreshed = false;
  bool activating = false;
  bool pausing = false;
  bool _closed = false;

  Future<void> release() async {
    if (_closed) return;
    _closed = true;
    await Future.wait<void>([
      if (gateway != null) gateway!.close(),
      if (offline != null) offline!.close(),
      backend.release(),
    ]);
  }
}

/// One cancellable budget covers resolution, gateway startup and decoding.
/// A late completion only releases resources. It cannot promote a stale player.
final class _LineGuard {
  final _interrupt = Completer<String>();
  Timer? _deadline, _prepare, diagnosticTimer;
  _NextIndex? index, alternate;
  bool resolving = false;
  bool slow = false;
  bool get aborted => _interrupt.isCompleted;
  bool get hasDeadline => _deadline != null;
  String _reason = 'CANCELLED';

  void arm(int elapsed) {
    final left = slowFirstFrameMs + 1 - elapsed;
    if (left <= 0) {
      expire();
      return;
    }
    _deadline = Timer(Duration(milliseconds: left), expire);
  }

  void expire() {
    slow = true;
    abort('TIMEOUT');
  }

  void schedule(int elapsed, void Function() work) {
    if (_deadline == null || _prepare != null) return;
    // Keep routine starts free of backup traffic. Only spend the last
    // five seconds of this budget preparing one exact same-episode option.
    const prepareAtMs = slowFirstFrameMs - 5000;
    _prepare = Timer(
      Duration(milliseconds: (prepareAtMs - elapsed).clamp(0, prepareAtMs)),
      () {
        if (!aborted) work();
      },
    );
  }

  void stopTimers() {
    index?.discard();
    index = null;
    _deadline?.cancel();
    diagnosticTimer?.cancel();
    _prepare?.cancel();
    _deadline = null;
    _prepare = null;
  }

  void abort([String code = 'CANCELLED']) {
    stopTimers();
    if (!aborted) {
      _reason = code;
      _interrupt.complete(code);
    }
  }

  void check() {
    if (aborted) throw SourceException(_reason);
  }

  Future<T> run<T>(Future<T> Function() work) {
    check();
    return Future.any([
      work(),
      _interrupt.future.then<T>((code) => throw SourceException(code)),
    ]);
  }
}

/// Owns at most the visible session and one loading target. A change of
/// selection invalidates all callbacks belonging to a previous request.
final class PlaybackSession extends ChangeNotifier {
  PlaybackSession(
    this.request, {
    BackendFactory? factory,
    MediaFetch? mediaFetch,
  }) : _factory = factory,
       _mediaFetch = mediaFetch,
       _initial = (
         line: request.detail.lines.firstWhere((l) => l.id == request.lineId),
         episode: request.detail.episode(request.lineId, request.episodeId),
       );

  final PlayerRequest request;
  final BackendFactory? _factory;
  final MediaFetch? _mediaFetch;
  PlaybackBackend _backend(MediaTarget? target, {bool localHls = false}) {
    if (_factory != null) return _factory();
    if (request.preview) return PreviewBackend(request.previewCover);
    if (Platform.isAndroid &&
        (localHls || target?.type == 'hls' && target!.subtitles.isEmpty)) {
      return AndroidHlsBackend();
    }
    return MediaKitBackend();
  }

  final LineChoice _initial;
  _PlaybackItem? _active, _pending;
  LineChoice? _loading, _failed;
  Duration _failedResume = Duration.zero;
  _LineGuard? _guard;
  String? _switchReason;
  String? _notice;
  String? get notice => _notice;
  Timer? _noticeTimer;
  void _announce(String message) {
    _notice = message;
    _noticeTimer?.cancel();
    _noticeTimer = Timer(const Duration(seconds: 4), () {
      _notice = null;
      _update();
    });
  }

  String? get switchReason => _switchReason;
  int? get frameMs => _active?.attempt.firstFrameMs;
  LineChoice get selection =>
      _active?.choice ?? _loading ?? _failed ?? _initial;
  LineChoice? get pending => _loading;

  /// The target of user actions can differ from the last frame on screen
  /// while switching episodes or failing over to a different line.
  /// If the switch fails, the surviving picture owns these actions again.
  LineChoice get requestedChoice => _loading ?? selection;
  int? get requestedNumber {
    // Finding an alternate source still targets the failed episode.
    final c = _loading ?? (_error == null ? null : _failed) ?? selection;
    final n = episodeNumber(c.episode);
    if (n == null ||
        c.line.episodes.where((e) => episodeNumber(e) == n).take(2).length != 1)
      return null;
    return n;
  }

  PlayLine get line => selection.line;
  int lineNumber(PlayLine l) =>
      request.detail.lines.indexWhere((v) => v.id == l.id) + 1;
  late bool _manualLine = request.manualLine;
  bool _testing = false;
  bool get testing => _testing;
  bool _priority = false,
      _closed = false,
      _background = false,
      _draggingTimeline = false;
  _SeekState? _seek;
  bool get _scrubbing => _draggingTimeline || _seek != null;
  bool get seeking => _seek?.show == true;
  bool get waitingForSeek => _seek != null;
  Duration? _retryTarget;

  // Separate from a normal pause because a new episode or recovered
  // stream can already be opening when the output is unplugged.
  bool _routePaused = false;
  bool _resumeOnFailure = false,
      _userPaused = false,
      _completedReported = false;
  String? _error;
  SourceException? _challenge;
  SourceException? get challenge =>
      _error != null && _challenge?.code == _error ? _challenge : null;
  int _generation = 0;
  late final _continuation = _Continuation(this);
  late final _watch = _ProgressWatch(this);
  bool _moreRoutes = false;
  Stopwatch? _routeWait, _selectionClock;
  // Per-line budgets restart on failover. The user-visible wait does not.
  int get totalWaitMs =>
      loading ? (_selectionClock?.elapsedMilliseconds ?? 0) : waitMs;

  int get waitMs =>
      (loading ? _routeWait : _seek?.clock ?? _watch.elapsed)
          ?.elapsedMilliseconds ??
      0;
  bool get canCancelSwitch =>
      loading &&
      _active != null &&
      !_testing &&
      _active!.backend.failure == null &&
      !_background;
  bool get canSkipLine {
    if (!_automatic || _closed || _testing || _background) return false;
    if (loading) return _moreRoutes && _guard?.hasDeadline == true;
    if (!_watch._enabled && !seeking ||
        _active == null ||
        !_canSwitch(_active!.networkError ?? 'TIMEOUT'))
      return false;
    return _routes(_active!.choice, skip: _active!.visited).isNotEmpty;
  }

  void cancelSwitch() {
    if (canCancelSwitch) _cancelSelection();
  }

  void skipLine() {
    if (!canSkipLine) return;
    if (loading) {
      _guard?.abort('USER_SKIPPED');
      return;
    }
    final old = _active!;
    final rest = _routes(old.choice, skip: old.visited);
    if (rest.isNotEmpty) _replaceStalled(old, rest, automatic: false);
  }

  void _replaceStalled(
    _PlaybackItem active,
    List<LineChoice> rest, {
    required bool automatic,
  }) {
    if (loading || _closed || active != _active || _background || _testing)
      return;
    final point = position;
    if (automatic) {
      request.onLineUnavailable?.call(active.choice);
      active.attempt.finish(error: 'TIMEOUT');
    }
    unawaited(
      _select(
        active.choice,
        point,
        recovery: rest,
        recoveryReason: automatic ? '缓冲超过 15 秒' : '已跳过当前线路',
      ),
    );
  }

  late PlaybackPreferences _settings = request.preferences;
  double get _rate => _settings.rate;
  double get volume => _settings.output;
  bool get muted => _settings.muted;
  bool get autoNext => _settings.autoNext;
  bool get canEnhance =>
      !request.probe && !request.preview && visible?.picture != null;
  bool get enhanced => canEnhance && _settings.enhancePicture;

  void setEnhanced(bool value) {
    if (_closed || loading || _testing || !canEnhance || value == enhanced)
      return;
    _changedSettings(_settings.copyWith(enhancePicture: value));
    _applyPicture(_active!);
    _update();
  }

  void _applyPicture(_PlaybackItem item) {
    if (!canEnhance) return;
    item.backend.picture!.enable(enhanced, () {
      if (_closed || _active != item || !enhanced) return;
      _changedSettings(_settings.copyWith(enhancePicture: false));
      _announce('画质增强已关闭，已恢复原画');
      _update();
    });
  }

  int? get advanceSeconds => _continuation.seconds;
  bool _choosing = false;
  void browsing(bool value) {
    if (_closed || _choosing == value) return;
    _choosing = value;
    if (completed) _update();
  }

  Episode? get autoNextEpisode => _continuation.successor?.episode;
  bool get _unmetered =>
      request.canPrepare?.call() ??
      const {'wifi', 'ethernet'}.contains(request.network.split('+').first);
  int _volumeRevision = 0;

  void _changedSettings(PlaybackPreferences value) {
    _settings = value;
    if (!request.probe && !request.preview) request.onPreferences?.call(value);
  }

  Future<void> setVolume(double level) async {
    if (_closed || _testing || request.probe || !level.isFinite) return;
    final amount = level.clamp(0.0, 1.0).toDouble();
    final before = _settings;
    if ((amount - before.output).abs() < .000001) return;
    final revision = ++_volumeRevision;
    final updated = before.withVolume(amount);
    _settings = updated;
    _update();
    final item = _active;
    try {
      if (item != null) await item.backend.setVolume(amount);
      if (_closed || revision != _volumeRevision) return;
      _changedSettings(_settings);
    } catch (_) {
      if (_closed || revision != _volumeRevision) return;
      _settings = _settings.copyWith(gain: before.gain, muted: before.muted);
      _announce('音量暂时无法调整');
      _update();
    }
  }

  Future<void> toggleMute() => setVolume(muted ? _settings.gain : 0);
  void setAutoNext(bool value) {
    if (_closed || request.probe || autoNext == value) return;
    _changedSettings(_settings.copyWith(autoNext: value));
    _continuation._dismissed = false;
    _update();
  }

  void cancelAdvance() {
    if (_closed || advanceSeconds == null) return;
    _continuation.reset(dismiss: true);
    _update();
  }

  int? _subtitle;
  Timer? _checkpoint;

  List<Episode> get episodes => line.episodes;
  Episode get current => selection.episode;
  int get index => episodes.indexWhere((e) => e.id == current.id);
  bool get hasNext => index >= 0 && index + 1 < episodes.length;
  bool get playing => !_routePaused && (_active?.backend.playing ?? false);
  bool get completed =>
      _seek == null &&
      _retryTarget == null &&
      (_active?.backend.completed ?? false);
  bool get loading => _loading != null;
  bool get buffering => _active?.backend.buffering ?? false;
  Duration get position =>
      _seek?.target ??
      _retryTarget ??
      _active?.backend.position ??
      Duration.zero;
  Duration get duration => _active?.backend.duration ?? Duration.zero;
  double get rate => _rate;
  String? get error => _error;
  bool get ready => _active != null;
  bool get remote => _active?.target != null;
  bool get showsRate =>
      !_closed &&
      !request.preview &&
      !request.probe &&
      !_testing &&
      error == null &&
      (loading
          ? _pending?.target != null ||
                (_pending == null && request.source != null)
          : remote);
  DownloadItem? get currentDownload =>
      (loading ? _pending : _active)?.gateway?.currentDownload;
  int get bytesPerSecond =>
      (loading ? _pending : _active)?.gateway?.bytesPerSecond ?? 0;
  Duration get bufferedPosition {
    final b = _active?.backend;
    if (b == null || _scrubbing || duration <= Duration.zero)
      return Duration.zero;
    final end = b.buffered;
    if (end <= position) return Duration.zero;
    return end > duration ? duration : end;
  }

  List<SubtitleTrack> get subtitles => _active?.target?.subtitles ?? const [];
  int? get subtitle => _subtitle;
  PlaybackBackend? get visible => _active?.backend;
  PlaybackBackend? get preparing => _pending?.backend;

  void _priorityChanged() {
    if (_closed || request.probe) return;
    final busy =
        !_background &&
        !_testing &&
        (loading ||
            _scrubbing ||
            advanceSeconds != null ||
            buffering && !_userPaused);
    if (_priority == busy) return;
    _priority = busy;
    request.onPlaybackPriority?.call(busy);
  }

  RuntimeTrace? _trace(LineChoice c) =>
      request.diagnostics?.forLine(lineNumber(c.line));
  DecoderKind _engine(PlaybackBackend b) => b is AndroidHlsBackend
      ? DecoderKind.media3
      : b is MediaKitBackend
      ? DecoderKind.mediaKit
      : DecoderKind.other;
  int? _nativeCode(PlaybackBackend? b) =>
      b is AndroidHlsBackend ? b.nativeError : null;
  Stopwatch? _bufferTime;
  Timer? _stallNotice;
  void _observeBuffer() {
    if (request.diagnostics == null) return;
    final active = _active;
    if (active != null &&
        buffering &&
        !_background &&
        !_userPaused &&
        !loading &&
        !_scrubbing &&
        !_testing &&
        !completed &&
        _error == null) {
      if (_bufferTime != null) return;
      final clock = _bufferTime = Stopwatch()..start();
      _stallNotice = Timer(const Duration(seconds: 2), () {
        if (!_closed && _active == active && _bufferTime == clock) {
          _trace(active.choice)?.record(
            RuntimeStage.stall,
            level: LogLevel.warning,
            ms: clock.elapsedMilliseconds,
          );
        }
      });
      return;
    }
    final prior = _bufferTime;
    if (prior == null) return;
    _stallNotice?.cancel();
    _bufferTime = null;
    if (!buffering &&
        active != null &&
        _error == null &&
        !_userPaused &&
        !_background &&
        !loading &&
        !_scrubbing &&
        prior.elapsedMilliseconds >= 500) {
      _trace(active.choice)
          ?.record(RuntimeStage.recovered, ms: prior.elapsedMilliseconds);
    }
  }

  void _update() {
    if (_closed) return;
    _observeBuffer();
    _watch.sync();
    _continuation.sync();
    _priorityChanged();
    notifyListeners();
  }

  void _save() {
    final active = _active;
    if (active == null || request.probe || _scrubbing || _retryTarget != null)
      return;
    final backend = active.backend;
    if (backend.completed && _completedReported) return;
    _completedReported = backend.completed;
    request.onProgress?.call(
      PlaybackProgress(
        videoId: request.detail.id,
        lineId: active.choice.line.id,
        episodeId: active.episode.id,
        position: backend.position,
        duration: backend.duration,
        completed: backend.completed,
      ),
    );
  }

  void _recordState() {
    final item = _active;
    if (item == null) return;
    item.attempt.change(
      active:
          !_background &&
          !_scrubbing &&
          !_testing &&
          !_userPaused &&
          !loading &&
          (item.backend.playing || item.backend.buffering) &&
          !item.backend.completed,
      buffering: item.backend.buffering,
    );
  }

  bool _canSwitch(String code) => !const {
    'CANCELLED',
    'LOGIN_REQUIRED',
    'VERIFICATION_REQUIRED',
    'RATE_LIMITED',
  }.contains(code);

  bool get _automatic =>
      request.automaticLines &&
      !request.probe &&
      !request.preview &&
      request.source != null &&
      request.detail.lines.length > 1;

  List<LineChoice> _routes(LineChoice selected, {Set<String> skip = const {}}) {
    if (!_automatic) return skip.contains(selected.line.id) ? [] : [selected];
    final warm = _active != null;
    return playbackChoices(
      request.detail,
      selected,
      exclude: skip,
      timings: request.lineTimings?.call(selected) ?? const {},
      rating: (id) => request.lineRating?.call(id, warm),
    );
  }

  void _tick() {
    if (_closed || loading || _testing) return;
    final active = _active;
    if (active == null) return;
    if (_routePaused &&
        active.backend.playing &&
        !active.pausing &&
        _error == null) {
      // An asynchronous seek or an output reconfiguration can report a
      // delayed play event after the first pause command.
      unawaited(_pauseForRoute(active));
    }
    _recordState();
    if (completed) _save();
    if (active.backend.failure != null &&
        _error == null &&
        !completed &&
        !_background) {
      _recover(active, active.networkError ?? active.backend.failure!);
      return;
    }
    _update();
  }

  void _recover(_PlaybackItem active, String code) {
    _trace(active.choice)?.record(
      RuntimeStage.backendError,
      level: LogLevel.error,
      code: code,
      decoder: _engine(active.backend),
      nativeCode: _nativeCode(active.backend),
    );
    final resume = position;
    _save();
    if (active.target != null && _canSwitch(code)) {
      final rest = _routes(active.choice, skip: active.visited);
      if (rest.isNotEmpty) {
        request.onLineUnavailable?.call(active.choice);
        active.attempt.finish(error: code);
        unawaited(_select(active.choice, resume, recovery: rest));
        return;
      }
      if (code == 'ACCESS_DENIED' && !active.refreshed && !request.probe) {
        unawaited(_select(active.choice, resume, refresh: true));
        return;
      }
    }
    if (_seek != null) {
      _retryTarget = _seek!.target;
      _endSeek();
    }
    _error = code;
    _failed = active.choice;
    _failedResume = resume;
    active.attempt.finish(error: code);
    _update();
  }

  LineChoice _preferred(LineChoice original) {
    if (!_automatic || _manualLine || request.lineTimings == null)
      return original;
    return fastestLine(
          request.detail,
          original,
          request.lineTimings!(original),
        ) ??
        original;
  }

  Future<void> start() =>
      _select(_preferred(_initial), request.startAt, initial: true);

  /// Keep the current player and progress, but never mix its sound or watch
  /// time with a diagnostic. Returning null means continue the old picture.
  Future<void> withLineTest(Future<PlayLine?> Function() show) async {
    if (_closed || _background || loading || _testing || request.probe) return;
    final original = _active;
    final resume =
        (playing || buffering) && !completed && !_userPaused && _error == null;
    final ticket = _generation;
    _testing = true;
    _endSeek();
    _recordState();
    _update();
    PlayLine? chosen;
    try {
      if (resume && original != null) await original.backend.playback(false);
      if (!_valid(ticket) || _background) return;
      chosen = await show();
    } finally {
      _testing = false;
      if (_valid(ticket) && !_background) {
        final match = chosen == null
            ? null
            : matchingEpisode(selection, chosen);
        final switching =
            match != null &&
            chosen != null &&
            (chosen.id != line.id || _error != null || original == null);
        if (chosen != null) _manualLine = false;
        if (resume && !_userPaused && original != null && !switching) {
          await _command((b) => b.playback(true));
        }
        if (_valid(ticket) && !_background) {
          _recordState();
          _update();
          if (switching) {
            _resumeOnFailure = resume && !_userPaused;
            await _select(
              (line: chosen, episode: match),
              original == null ? _failedResume : position,
              fromTest: true,
            );
          }
        }
      }
    }
  }

  Future<void> select(Episode episode) => selectFromLine(line, episode);
  Future<void> selectLine(PlayLine target) async {
    final ep = matchingEpisode(pending ?? selection, target);
    if (ep != null) await selectFromLine(target, ep, manual: true);
  }

  Future<void> selectFromLine(
    PlayLine target,
    Episode episode, {
    bool manual = false,
  }) async {
    if (_closed || _background || _testing) return;
    final one = request.detail.lines
        .where((l) => l.id == target.id)
        .firstOrNull;
    if (one == null) return;
    final ep = one.episodes.where((e) => e.id == episode.id).firstOrNull;
    if (ep == null) return;
    if (manual) _manualLine = true;
    final choice = (line: one, episode: ep);
    if (_loading == choice) return;
    if (_active?.choice == choice &&
        _error == null &&
        _active?.backend.failure == null) {
      if (loading) _cancelSelection();
      return;
    }
    final same = matchingEpisode(selection, one)?.id == ep.id;
    final resume = !same
        ? Duration.zero
        : _active != null
        ? position
        : (_failed != null || _loading != null
              ? _failedResume
              : request.startAt);
    await _select(manual ? choice : _preferred(choice), resume);
  }

  Future<void> previous() async {
    if (index > 0 && !loading) await select(episodes[index - 1]);
  }

  Future<void> next() async {
    if (hasNext && !loading) await select(episodes[index + 1]);
  }

  Future<void> retry() async {
    final choice = _failed;
    if (choice == null || _closed || loading) return;
    await _select(
      choice,
      _retryTarget ?? (_active?.choice == choice ? position : _failedResume),
    );
  }

  void _abort() {
    final guard = _guard;
    _guard = null;
    guard?.abort();
    if (guard?.resolving == true) request.cancelResolve?.call();
    request.cancelPreparation?.call();
  }

  void _cancelSelection() {
    _generation++;
    _abort();
    _loading = null;
    _failed = null;
    _error = null;
    _challenge = null;
    _switchReason = null;
    _discardPending();
    _active?.gateway?.resumeReads();
    if (_resumeOnFailure && !_background && _active != null) {
      unawaited(_active!.backend.playback(true));
    }
    _resumeOnFailure = false;
    _update();
  }

  void _discardPending() {
    final pending = _pending;
    _pending = null;
    if (pending != null) unawaited(pending.release());
  }

  bool _valid(int ticket) => !_closed && ticket == _generation;

  Future<MediaTarget> _resolve(LineChoice choice, _LineGuard guard) async {
    final source = request.source;
    if (source == null) throw const SourceException('NOT_FOUND');
    guard.resolving = true;
    try {
      final media =
          await (request.resolveLine?.call(choice.line, choice.episode) ??
                  (choice.line.id == request.lineId
                      ? request.resolve?.call(choice.episode)
                      : null) ??
                  source.play(
                    videoId: request.detail.id,
                    lineId: choice.line.id,
                    episodeId: choice.episode.id,
                  ))
              .timeout(
                const Duration(seconds: 45),
                onTimeout: () {
                  if (!guard.aborted) request.cancelResolve?.call();
                  throw const SourceException('TIMEOUT');
                },
              );
      guard.check();
      media.validateFor(source.manifest);
      return media;
    } finally {
      guard.resolving = false;
    }
  }

  Future<void> _select(
    LineChoice selected,
    Duration resume, {
    bool initial = false,
    bool fromTest = false,
    bool automatic = false,
    bool refresh = false,
    List<LineChoice>? recovery,
    String? recoveryReason,
  }) async {
    if (_closed || _background) return;
    final ticket = ++_generation;
    final timer =
        (initial ? request.startedAt : null) ?? (Stopwatch()..start());
    _selectionClock = timer;
    final old = _active;
    var standby = _continuation.takeIndex(selected);
    _continuation.reset(consume: selected, dismiss: completed);
    final same =
        old != null &&
        matchingEpisode(old.choice, selected.line)?.id == selected.episode.id;
    final paused = _routePaused || (same && _userPaused);
    final restore =
        same &&
        old.backend.failure == null &&
        !refresh &&
        recovery == null &&
        old.choice.line.id != selected.line.id;
    final choices =
        recovery ?? (refresh || restore ? [selected] : _routes(selected));
    final visited = <String>{if (refresh || recovery != null) ...?old?.visited};
    PublicHttp.mark(
      old == null ? 'select' : 'switch-select',
      timer.elapsedMilliseconds,
    );
    if (!loading && !fromTest)
      _resumeOnFailure = (playing || buffering) && !_userPaused && !completed;
    if (_guard != null) _abort();
    _noticeTimer?.cancel();
    _notice = null;
    _switchReason = recovery == null ? null : recoveryReason ?? '播放失败';
    _error = null;
    _challenge = null;
    _failed = null;
    _failedResume = resume;
    _discardPending();
    _save();
    _endSeek();
    _retryTarget = null;
    _loading = choices.first;
    _recordState();
    old?.gateway?.giveWay();
    for (final (i, choice) in choices.indexed) {
      if (!_valid(ticket)) return;
      final more = i + 1 < choices.length;
      final attempt = refresh && old != null
          ? old.attempt
          : ViewingAttempt(
              request,
              old != null,
              timer: i == 0 ? timer : null,
              userInitiated:
                  !automatic &&
                  (recovery == null || old?.attempt.userInitiated != false),
              lineId: choice.line.id,
            );
      _loading = choice;
      _moreRoutes = more;
      _routeWait = attempt.clock;
      visited.add(choice.line.id);
      PublicHttp.mark('line-start', lineNumber(choice.line));
      PublicHttp.mark('unmetered', _unmetered ? 1 : 0);
      final guard = _guard = _LineGuard();
      final trace = _trace(choice);
      if (trace != null) {
        final previous = i > 0
            ? choices[i - 1]
            : recovery != null
            ? old?.choice
            : null;
        trace.record(
          previous == null ? RuntimeStage.lineStart : RuntimeStage.lineSwitch,
          value: previous == null ? null : lineNumber(previous.line),
          level: previous == null ? LogLevel.debug : LogLevel.warning,
        );
        guard.diagnosticTimer = Timer(const Duration(seconds: 3), () {
          if (!_closed && _guard == guard && !guard.aborted) {
            trace.record(
              RuntimeStage.waitingFrame,
              level: LogLevel.warning,
              ms: attempt.clock.elapsedMilliseconds,
            );
          }
        });
      }
      guard.index = standby;
      standby = null;
      if (more || restore) {
        guard.arm(attempt.clock.elapsedMilliseconds);
      }
      _update();
      try {
        final item = await guard.run(
          () => _open(
            choice,
            attempt,
            guard,
            resume,
            paused: paused,
            refresh: refresh,
            backup: more ? choices[i + 1] : null,
            old: i == 0 ? old : null,
          ),
        );
        if (!_valid(ticket)) return;
        guard.check();
        _guard = null;
        request.cancelPreparation?.call();
        item.visited = Set.unmodifiable(visited);
        if (!refresh && !request.preview)
          PublicHttp.mark('selection-ready', timer.elapsedMilliseconds);
        _promote(item, old, paused || _routePaused, refresh);
        return;
      } catch (e, stack) {
        if (!_valid(ticket)) return;
        final code = switch (e) {
          SourceException ex => ex.code,
          TimeoutException _ => 'TIMEOUT',
          _ => 'UNAVAILABLE',
        };
        if (!request.probe && code != 'CANCELLED' && code != 'USER_SKIPPED') {
          final b = _pending?.backend;
          trace?.record(
            RuntimeStage.playbackError,
            level: more ? LogLevel.warning : LogLevel.error,
            ms: attempt.clock.elapsedMilliseconds,
            code: code,
            error: e,
            stack: stack,
            decoder: b == null ? null : _engine(b),
            nativeCode: _nativeCode(b),
          );
          request.onSignal?.call(PlayerSignal.failed, null, code);
        }
        guard.abort();
        _guard = null;
        if (guard.resolving) request.cancelResolve?.call();
        _discardPending();
        PublicHttp.mark(
          code == 'USER_SKIPPED'
              ? 'line-skipped'
              : guard.slow
              ? 'line-slow'
              : 'line-failed',
          attempt.clock.elapsedMilliseconds,
        );
        attempt.finish(error: code);
        final recoverable = _canSwitch(code) && !attempt.excluded;
        final skipped = code == 'USER_SKIPPED';
        if (recoverable && !skipped && !request.probe && !request.preview) {
          request.onLineUnavailable?.call(choice);
        }
        if (more && recoverable) {
          // Ownership passes only to the immediate, verified backup. All
          // other exit paths discard the reservation in finally.
          if (guard.alternate?.choice == choices[i + 1] && _unmetered) {
            standby = guard.alternate;
            guard.alternate = null;
          }
          _switchReason = skipped
              ? '已跳过当前线路'
              : guard.slow
              ? '首帧超过 15 秒'
              : '播放失败';
          continue;
        }
        request.cancelPreparation?.call();
        _loading = null;
        _switchReason = null;
        _challenge = e is SourceException && e.isChallenge ? e : null;
        if (restore && recoverable && old.backend.failure == null) {
          _error = null;
          _announce(
            '线路 ${lineNumber(selected.line)} ${guard.slow ? '超时' : '不可用'}，已恢复线路 ${lineNumber(old.choice.line)}',
          );
          PublicHttp.mark('line-restored', lineNumber(old.choice.line));
        } else {
          _error = code;
        }
        _failed = selected;
        old?.gateway?.resumeReads();
        PublicHttp.mark('failed', attempt.clock.elapsedMilliseconds);
        if (_resumeOnFailure &&
            old != null &&
            !_background &&
            !refresh &&
            (recovery == null || recoveryReason != null) &&
            old.backend.failure == null) {
          try {
            await old.backend.playback(true);
          } catch (_) {}
        }
        if (!_valid(ticket)) return;
        _resumeOnFailure = false;
        _recordState();
        _update();
        return;
      } finally {
        guard.alternate?.discard();
        guard.stopTimers();
      }
    }
  }

  Future<_PlaybackItem> _open(
    LineChoice choice,
    ViewingAttempt attempt,
    _LineGuard guard,
    Duration resume, {
    required _PlaybackItem? old,
    required LineChoice? backup,
    required bool paused,
    required bool refresh,
  }) async {
    if (old != null && (old.backend.playing || old.backend.buffering)) {
      try {
        await old.backend.playback(false);
      } catch (_) {}
      guard.check();
    }
    final ep = choice.episode;
    final local = request.preview
        ? null
        : await (request.localOnLine?.call(choice.line, ep) ??
              (choice.line.id == request.lineId
                  ? request.localFile?.call(ep)
                  : null));
    guard.check();
    if (local != null) {
      attempt.excluded = true;
      guard.stopTimers();
    }
    final download = local != null || request.probe || request.preview
        ? null
        : request.downloadFor?.call(choice.line, ep);
    final unmetered = _unmetered;
    Uri? refusedEntry = refresh ? old?.gateway?.deniedEntry : null;
    for (int pass = 0; pass < 2; pass++) {
      guard.check();
      MediaTarget? target;
      var startAt = resume.isNegative ? Duration.zero : resume;
      Uri? location;
      LocalVod? offline;
      if (request.preview) {
        location = Uri(scheme: 'preview', path: 'demo');
      } else if (local != null) {
        offline = await LocalVod.open(local, vault: request.hlsVault);
        if (guard.aborted) {
          await offline?.close();
          guard.check();
        }
        location = offline?.entry ?? await verifyLocalMovie(local);
      } else {
        PublicHttp.mark('resolve', attempt.clock.elapsedMilliseconds);
        if (download != null && !refresh && pass == 0) {
          target = await download.target();
          guard.check();
          if (target != null) {
            target.validateFor(request.source!.manifest);
            attempt.usedDownload = true;
          }
        }
        if (target == null) {
          final trace = _trace(choice);
          target = await (trace == null
              ? _resolve(choice, guard)
              : trace.run<Future<MediaTarget>>(() => _resolve(choice, guard)));
        }
        guard.check();
        PublicHttp.mark('address', attempt.clock.elapsedMilliseconds);
        if (refusedEntry != null && target.url == refusedEntry) {
          PublicHttp.mark('unchanged-refusal');
          throw const SourceException('ACCESS_DENIED');
        }
        if (target.isExpired(margin: const Duration(seconds: 5))) {
          if (!refresh && pass == 0) continue;
          throw const SourceException('ACCESS_DENIED');
        }
        if (backup != null && unmetered && request.prepareAlternative != null) {
          guard.schedule(attempt.clock.elapsedMilliseconds, () {
            if (!_unmetered ||
                _closed ||
                _background ||
                _guard != guard ||
                guard.aborted)
              return;
            request.prepareAlternative!(backup.line, backup.episode);
            if (request.preparedMedia != null &&
                resume == Duration.zero &&
                !paused) {
              final index = guard.alternate = _NextIndex(
                backup,
                alternative: true,
              );
              unawaited(index.prepare(this));
            }
          });
        }
      }
      guard.check();
      final item =
          _PlaybackItem(
              choice,
              _backend(target, localHls: offline != null),
              attempt,
            )
            ..offline = offline
            ..target = target
            ..refreshed = refresh || pass == 1;
      _pending = item;
      if (target != null) {
        void failed(String code) {
          item.networkError = code;
          if (guard.hasDeadline &&
              _pending == item &&
              const {
                'ACCESS_DENIED',
                'POLICY_DENIED',
                'NO_MEDIA',
                'NOT_FOUND',
                'INVALID_RESPONSE',
                'RATE_LIMITED',
                'UNSUPPORTED_MEDIA',
              }.contains(code)) {
            guard.abort(code);
          }
        }

        final warmed = unmetered && _unmetered && resume == Duration.zero
            ? guard.index?.claim(target, failed)
            : null;
        final gateway =
            warmed ??
            await MediaGateway.open(
              request.source!.manifest,
              fetch: _mediaFetch,
              skipAds: request.preferences.skipAds,
              builtIn: request.builtIn,
              segmentOrigins: request.segmentOrigins,
              replicaFor: request.replicaFor,
              onFailure: failed,
            );
        if (guard.aborted) {
          await gateway.close();
          guard.check();
        }
        item.gateway = gateway;
        location = gateway.expose(
          target,
          download: download,
          diagnostics: _trace(choice),
          onDownloadRead: () => attempt.usedDownload = true,
          startNow: true,
          parallelStart: resume == Duration.zero && unmetered,
        );
        if (target.type == 'hls' &&
            old == null &&
            choice == _initial &&
            startAt > Duration.zero &&
            startAt == request.startAt &&
            request.savedDuration > Duration.zero) {
          startAt = await gateway.resumeAt(startAt, request.savedDuration);
          guard.check();
        }
      }
      _update();
      guard.check();
      try {
        PublicHttp.mark('open', attempt.clock.elapsedMilliseconds);
        _trace(choice)?.record(
          RuntimeStage.decoder,
          level: LogLevel.debug,
          decoder: _engine(item.backend),
          ms: attempt.clock.elapsedMilliseconds,
          format: local != null
              ? MediaFormat.local
              : MediaFormat.values
                    .where((f) => f.name == target?.type)
                    .firstOrNull,
        );
        await item.backend
            .open(location!, startAt, _rate)
            .timeout(const Duration(seconds: 25));
        guard.check();
        if (!request.preview &&
            (!item.backend.hasVisualFrame || item.backend.failure != null)) {
          throw const SourceException('MEDIA_UNPLAYABLE');
        }
      } catch (e) {
        if (guard.aborted) rethrow;
        if (!guard.hasDeadline &&
            !request.probe &&
            !refresh &&
            pass == 0 &&
            item.networkError == 'ACCESS_DENIED' &&
            target != null) {
          refusedEntry = item.gateway?.deniedEntry;
          _discardPending();
          continue;
        }
        if (item.networkError != null)
          throw SourceException(item.networkError!);
        rethrow;
      }
      guard.check();
      if (guard.hasDeadline &&
          isSlowFirstFrame(attempt.clock.elapsedMilliseconds)) {
        guard.expire();
        throw const SourceException('TIMEOUT');
      }
      guard.stopTimers();
      if (!refresh && !request.preview) attempt.firstFrame();
      item.gateway?.endStartup();
      if (paused || _routePaused) await item.backend.playback(false);
      guard.check();
      if (!request.probe) {
        item.activating = true;
        final startingLevel = volume;
        await item.backend.activate(volume: startingLevel);
        guard.check();
        if (startingLevel != volume) await item.backend.setVolume(volume);
      }
      guard.check();
      if (item.backend.failure != null)
        throw SourceException(item.backend.failure!);
      return item;
    }
    throw const SourceException('ACCESS_DENIED');
  }

  void _promote(
    _PlaybackItem item,
    _PlaybackItem? old,
    bool paused,
    bool refresh,
  ) {
    if (old != null) {
      old.backend.removeListener(_tick);
      if (!refresh) old.attempt.finish();
    }
    if (!refresh && !request.preview) {
      PublicHttp.mark('decoded', item.attempt.firstFrameMs);
      PublicHttp.mark('line-ready', lineNumber(item.choice.line));
    }
    _pending = null;
    _active = item;
    _retryTarget = null;
    if (!request.probe)
      item.gateway?.beginViewing(() {
        return !_closed &&
            _active == item &&
            !loading &&
            !_background &&
            !_testing &&
            !_userPaused &&
            !item.backend.completed &&
            _unmetered &&
            (_scrubbing ||
                buffering ||
                item.backend.buffered - position < const Duration(seconds: 8));
      });
    _continuation.bind(item.choice);
    if (_routePaused) {
      _announce('耳机已断开，播放已暂停');
    } else if (_switchReason != null) {
      _announce('$_switchReason，已切换至线路 ${lineNumber(item.choice.line)}');
    }
    _loading = null;
    _subtitle = null;
    _userPaused = paused;
    _completedReported = false;
    _resumeOnFailure = false;
    item.backend.addListener(_tick);
    _recordState();
    _checkpoint?.cancel();
    if (!request.probe) {
      _checkpoint = Timer.periodic(const Duration(seconds: 10), (_) {
        if (playing && !_background && !loading && !_testing) _save();
      });
      request.onActiveMedia?.call(item.choice.line, item.episode, item.target);
      request.onEpisodeChanged?.call(item.episode);
      final firstMs = item.attempt.firstFrameMs;
      _trace(item.choice)?.record(
        item.target == null
            ? RuntimeStage.localPlayback
            : RuntimeStage.firstFrame,
        level: firstMs != null && firstMs > slowFirstFrameMs
            ? LogLevel.warning
            : LogLevel.info,
        ms: firstMs,
        decoder: _engine(item.backend),
      );
      request.onSignal?.call(
        PlayerSignal.firstFrame,
        item.attempt.firstFrameMs,
        null,
      );
      _save();
    }
    _update();
    if (enhanced) _applyPicture(item);
    if (old != null) unawaited(old.release());
  }

  Future<void> _command(
    Future<void> Function(PlaybackBackend) command, {
    String? optionError,
  }) async {
    final active = _active;
    if (active == null || _closed || loading || _testing) return;
    try {
      await command(active.backend);
    } catch (_) {
      if (_closed || _active != active) return;
      if (loading || _background) return;
      if (optionError != null && active.backend.failure == null) {
        _announce(optionError);
        _update();
      } else {
        _recover(active, 'MEDIA_UNPLAYABLE');
      }
      return;
    }
    if (!_closed && _active == active) _update();
  }

  Future<void> _pauseForRoute(_PlaybackItem item) async {
    if (item._closed || item.pausing) return;
    item.pausing = true;
    try {
      await item.backend.playback(false);
    } catch (_) {
      if (_closed || item._closed || !_routePaused) return;
      // A failing decoder must never be promoted with its sound enabled.
      if (_pending == item) _guard?.abort('MEDIA_UNPLAYABLE');
      try {
        await item.backend.setVolume(0);
      } catch (_) {
        await item.release();
      }
      if (!_closed && _active == item && _routePaused) {
        _error = 'MEDIA_UNPLAYABLE';
        _failed = item.choice;
        _failedResume = position;
        _update();
      }
    } finally {
      item.pausing = false;
    }
  }

  /// The platform sends only a loss signal. A duplicate or a reconnection
  /// never toggles a paused player back on. In-flight opens decode muted and
  /// check the latch before they are allowed to activate their audio.
  Future<void> headphonesDisconnected() async {
    if (_closed ||
        _background ||
        _routePaused ||
        request.preview ||
        request.probe ||
        !_settings.pauseOnHeadphoneLoss ||
        (!loading &&
            (_active == null ||
                _userPaused ||
                (completed && advanceSeconds == null) ||
                _error != null)))
      return;
    _routePaused = true;
    request.onSignal?.call(PlayerSignal.headphonePause, null, null);
    _userPaused = true;
    _resumeOnFailure = false;
    _continuation.reset(dismiss: true);
    _watch.stop();
    _active?.gateway?.suspendReads();
    final current = _active;
    final next = _pending;
    final pauses = [
      if (current != null && !current.backend.completed)
        _pauseForRoute(current),
      if (next != null && next.activating) _pauseForRoute(next),
    ];
    _save();
    _recordState();
    _announce('耳机已断开，播放已暂停');
    _update();
    await Future.wait(pauses);
  }

  Future<void> toggle() async {
    if (_closed || loading || _active == null || _background || _testing)
      return;
    final resume =
        _routePaused || (_seek != null ? _userPaused : !playing || completed);
    if (_routePaused) {
      _routePaused = false;
      _noticeTimer?.cancel();
      _notice = null;
      _continuation._dismissed = false;
    }
    _userPaused = !resume;
    if (!resume) {
      _active?.gateway?.suspendReads();
      _save();
    }
    _recordState();
    await _command((backend) async {
      if (backend.completed && _seek == null) {
        _continuation.reset();
        _continuation._dismissed = false;
        await backend.seek(Duration.zero);
        _completedReported = false;
      }
      if (!_closed && !_routePaused) await backend.playback(resume);
    });
  }

  void startDrag() {
    if (_closed ||
        loading ||
        _testing ||
        _background ||
        duration <= Duration.zero)
      return;
    _draggingTimeline = true;
    _continuation.reset();
    _recordState();
    _update();
  }

  void endDrag() {
    if (!_draggingTimeline) return;
    _draggingTimeline = false;
    if (!_closed) {
      _recordState();
      _update();
    }
  }

  void _endSeek() {
    _seek?.close();
    _seek = null;
    _draggingTimeline = false;
  }

  void _settled(_SeekState move) {
    if (!move.live) return;
    PublicHttp.mark('seek-presented', move.clock.elapsedMilliseconds);
    _trace(move.owner.choice)?.record(
      RuntimeStage.seek,
      ms: move.clock.elapsedMilliseconds,
      value: move.target.inMilliseconds,
      level: move.clock.elapsedMilliseconds > 3000
          ? LogLevel.warning
          : LogLevel.info,
    );
    request.onSignal?.call(
      PlayerSignal.seekFinished,
      move.clock.elapsedMilliseconds,
      null,
    );
    move.owner.gateway?.seekPresented();
    _endSeek();
    _recordState();
    _save();
    _update();
  }

  void _failSeek(_SeekState move, String code) {
    if (!move.live) return;
    _trace(move.owner.choice)?.record(
      RuntimeStage.seekFailed,
      level: LogLevel.error,
      code: code,
      ms: move.clock.elapsedMilliseconds,
      value: move.target.inMilliseconds,
    );
    _retryTarget = move.target;
    _failedResume = move.target;
    _failed = move.owner.choice;
    _error = code;
    _endSeek();
    unawaited(move.owner.backend.playback(false).catchError((Object _) {}));
    _update();
  }

  Future<void> seek(Duration target) async {
    final item = _active;
    if (item == null ||
        duration <= Duration.zero ||
        loading ||
        _closed ||
        _testing ||
        _background ||
        error != null) {
      endDrag();
      return;
    }
    final origin = position;
    final at = Duration(
      milliseconds: target.inMilliseconds
          .clamp(0, duration.inMilliseconds)
          .toInt(),
    );
    _continuation.reset();
    _continuation._dismissed = false;
    _endSeek();
    final move = _seek = _SeekState(this, item, at);
    _completedReported = false;
    _recordState();
    _update();
    move.arm();
    final b = item.backend;
    try {
      final view =
          b is MediaKitBackend &&
              !Platform.isAndroid &&
              item.target?.type == 'hls' &&
              item.target!.subtitles.isEmpty
          ? item.gateway?.viewAt(
              at,
              currentOrigin: b.origin,
              duration: duration,
            )
          : null;
      if (view != null && b is MediaKitBackend) {
        item.gateway?.seekTo(at, origin);
        await b.useView(view, at, !_userPaused, _rate);
      } else {
        await b.seek(at);
        if (move.live) item.gateway?.seekTo(at, origin);
      }
      if (!move.live) return;
      await move.observe();
    } catch (_) {
      if (move.live) _recover(item, 'MEDIA_UNPLAYABLE');
    }
  }

  Future<void> setRate(double value) async {
    if (value < 0.5 || value > 2 || !value.isFinite) return;
    await _command((b) async {
      await b.rate(value);
      if (!_closed && _active?.backend == b)
        _changedSettings(_settings.copyWith(rate: value));
    }, optionError: '当前视频无法调整倍速');
  }

  Future<void> setSubtitle(int? index) async {
    if (index != null && (index < 0 || index >= subtitles.length)) return;
    final track = index == null ? null : subtitles[index];
    final url = track == null ? null : _active?.gateway?.subtitle(track.url);
    await _command((b) async {
      await b.subtitle(url, track?.name);
      if (!_closed && _active?.backend == b) _subtitle = index;
    }, optionError: '字幕暂时不可用');
  }

  void background(bool value) {
    if (_closed || _background == value) return;
    _background = value;
    if (value) {
      _save();
      _endSeek();
      _userPaused = true;
      _active?.gateway?.suspendReads();
      _resumeOnFailure = false;
      final pendingEpisode = _loading;
      if (pendingEpisode != null) {
        _cancelSelection();
        if (_active == null || _active!.backend.failure != null) {
          _failed = pendingEpisode;
          _error = 'CANCELLED';
        }
      }
      final item = _active;
      if (item != null) unawaited(item.backend.playback(false));
    }
    _recordState();
    _update();
  }

  @override
  void dispose() {
    _stallNotice?.cancel();
    if (_closed) return;
    _closed = true;
    _watch.stop();
    _continuation.reset();
    _generation++;
    _abort();
    _noticeTimer?.cancel();
    _checkpoint?.cancel();
    _discardPending();
    final active = _active;
    if (active != null) {
      active.backend.removeListener(_tick);
      _save();
      active.attempt.finish();
      unawaited(active.release());
    }
    _endSeek();
    if (_priority) request.onPlaybackPriority?.call(false);
    super.dispose();
  }
}
