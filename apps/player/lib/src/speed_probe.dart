import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter/foundation.dart';
import 'package:cineisle_ui/cineisle_ui.dart' show UiVideo;

import 'transport.dart' show fetchHomepage;

Future<void> measureHomepage(ProbeTarget target, Future<void> cancelled) =>
    fetchHomepage(target.provider.manifest, cancelled, builtIn: target.website);

/// The caller supplies enabled plug-ins. No titles or media URLs are built in.
class ProbeTarget {
  const ProbeTarget(
    this.provider, {
    required this.website,
    this.selection,
    this.hit,
  }) : assert(selection == null || hit == null);

  /// ID and multiplicity of a title within one plugin's returned results.
  final ({String videoId, int count})? hit;

  /// When set, use this validated detail directly. Never search by title
  /// while testing a particular line of an already selected work.
  final ({VideoDetail detail, LineChoice choice})? selection;
  final SourceProvider provider;
  final bool website;

  /// Do not reuse the detail page's cached documents or selected play URL.
  /// Keep the host reader, its network settings and its cancellation tokens.
  SourceProvider fresh() {
    final p = provider;
    return p is WebSourceProvider
        ? WebSourceProvider(
            manifest: p.manifest,
            rules: p.rules,
            readPage: p.readPage,
          )
        : p;
  }
}

/// Freeze membership from the visible card, retaining plugin order within
/// each source. Manual-only sources are eligible only if already returned.
List<ProbeTarget> resultProbeTargets(
  List<UiVideo> items,
  SourceRegistry registry,
  Set<String> websites,
) {
  if (items.isEmpty) return const [];
  final title = _titleKey(items.first.title);
  final hits = <String, Set<String>>{};
  for (final item in items) {
    final id = item.sourceId;
    if (item.videoId.isEmpty ||
        _titleKey(item.title) != title ||
        !registry.isEnabled(id) ||
        !registry.provider(id).manifest.supportsPlayback)
      continue;
    (hits[id] ??= <String>{}).add(item.videoId);
  }
  return [
    for (final entry in hits.entries)
      ProbeTarget(
        registry.provider(entry.key),
        website: websites.contains(entry.key),
        hit: (videoId: entry.value.first, count: entry.value.length),
      ),
  ];
}

enum ProbeStage {
  waiting('待测'),
  home('访问首页'),
  search('搜索中'),
  detail('读取剧集'),
  resolve('解析地址'),
  frame('等待首帧'),
  verify('确认播放'),
  done('已出画'),
  failed('未完成'),
  cancelled('已取消');

  const ProbeStage(this.label);
  final String label;
}

class ProbeResult {
  ProbeResult(this.target);
  final ProbeTarget target;
  SourceManifest get manifest => target.provider.manifest;
  ProbeStage stage = ProbeStage.waiting;
  int? line, homeMs, searchMs, detailMs, resolveMs, frameMs;
  String? homeProblem, sampleTitle, problem, errorCode;
  int exactMatches = 0;
  String? selectedVideoId;
  Uri? _playbackPage;
  Uri? get playbackPage => _playbackPage;

  // The issuing provider must validate its own ticket again at tap time.
  // Disposing the temporary registry would revoke that ticket.
  ({SourceRegistry registry, SourceException ticket})? _verification;
  bool get needsVerification => _verification != null;
  Uri? get verificationPage {
    final pending = _verification;
    if (pending == null) return null;
    final provider =
        pending.registry.provider(manifest.id) as WebSourceProvider;
    return provider.challengeEntry(pending.ticket);
  }

  void _clearVerification() {
    _verification?.registry.dispose();
    _verification = null;
  }

  ({VideoDetail detail, LineChoice choice})? resolved;
  bool get success => stage == ProbeStage.done;
  bool get complete =>
      success || stage == ProbeStage.failed || stage == ProbeStage.cancelled;
  bool get slow => frameMs != null && isSlowFirstFrame(frameMs!);

  /// Playback already includes resolution. Never rank an unverified frame
  /// or a partial sample, even if the other stages succeeded.
  double? get scoreMs {
    if (!success || homeProblem != null) return null;
    final home = homeMs, search = searchMs, detail = detailMs, frame = frameMs;
    if (home == null || search == null || detail == null || frame == null) {
      return null;
    }
    return (home + 3 * search + 2 * detail + 4 * frame) / 10;
  }

  bool get slowSource {
    if (stage == ProbeStage.failed) return errorCode != 'CANCELLED';
    // Playback can succeed even if the homepage failed. Never give an
    // incomplete sample a numeric score or penalize a cancelled probe.
    final score = scoreMs;
    return success && (score == null || score > 15000);
  }

  String get status => problem ?? (success && slow ? '首帧缓慢' : stage.label);
}

/// Prefer an exact work and a single unambiguous episode on the first line
/// that contains it. Never silently time a different season or a special.
String _titleKey(String title) =>
    title.toLowerCase().replaceAll(RegExp(r'\s+'), '');
LineChoice? probeEpisode(VideoDetail detail, int number) {
  for (final l in detail.lines) {
    final matches = l.episodes
        .where((e) => episodeNumber(e) == number)
        .take(2)
        .toList();
    if (matches.length == 1) return (line: l, episode: matches.single);
  }
  return null;
}

String _errorCode(Object error) => switch (error) {
  SourceException e => e.code,
  TimeoutException _ => 'TIMEOUT',
  _ => 'UNAVAILABLE',
};

String _problem(String code) => switch (code) {
  'NO_MATCH' => '未找到同名作品',
  'NO_EPISODE' => '无匹配集数',
  'LOGIN_REQUIRED' => '需要登录',
  'VERIFICATION_REQUIRED' => '需要验证',
  'RATE_LIMITED' => '请求过于频繁',
  'NO_MEDIA' || 'PAGE_CHANGED' || 'UNSUPPORTED_MEDIA' => '未取得可播放视频',
  'ACCESS_DENIED' => '播放授权不可用',
  'POLICY_DENIED' => '媒体地址不可用',
  'TIMEOUT' => '请求超时',
  'STALLED' => '出画后未能继续播放',
  'MEDIA_UNPLAYABLE' => '无法解码',
  'INVALID_RESPONSE' => '片源返回异常',
  'NOT_FOUND' => '未找到作品',
  'CANCELLED' => '已取消',
  _ => '暂时无法连接',
};

/// A registry and its cancellation token belong to a single measurement.
/// A stopped batch may still unwind while its replacement is already running.
final class _ProbeTask {
  SourceRegistry? registry;
  PlaybackSession? session;
  Completer<bool>? advanced;
  Completer<void>? homeCancellation;

  void cancelHome() {
    homeCancellation?.complete();
    homeCancellation = null;
  }

  void release() {
    cancelHome();
    final done = advanced;
    advanced = null;
    if (done != null && !done.isCompleted) done.complete(false);
    session?.dispose();
    session = null;
    registry?.dispose();
    registry = null;
  }
}

/// Bound concurrent decoders and network requests, launching queued rows
/// as soon as a slot is free. Queueing time is never part of first-frame time.
class SourceSpeedProbe extends ChangeNotifier {
  SourceSpeedProbe(
    this.targets, {
    required this.network,
    required this.onBusy,
    this.checkSource,
    this.homepage,
    this.createSession,
    this.onMeasured,
    this.parallelism = 3,
    this.skipAds = true,
  }) : assert(parallelism >= 1 && parallelism <= 4),
       rows = [for (final p in targets) ProbeResult(p)];
  final List<ProbeTarget> targets;
  final int parallelism;
  final bool skipAds;
  final String Function(String) network;
  final ValueChanged<bool> onBusy;
  final ValueChanged<String>? checkSource;

  /// Supplying a homepage request selects the four-stage management test.
  final Future<void> Function(ProbeTarget target, Future<void> cancelled)?
  homepage;
  final ValueChanged<ProbeResult>? onMeasured;
  List<ProbeResult> _activeRows = const [];
  final PlaybackSession Function(PlayerRequest)? createSession;
  List<ProbeResult> rows;

  bool get _finished => hasRun && !running && !interrupted;

  /// Keep rows stable while the user watches or cancels. Management results
  /// also preserve plugin order for tied scores and for all unscored rows.
  List<ProbeResult> get displayRows {
    if (!_finished) return rows;
    if (homepage != null) {
      final ranked = rows.indexed.toList()
        ..sort((a, b) {
          final score = (a.$2.scoreMs ?? double.infinity).compareTo(
            b.$2.scoreMs ?? double.infinity,
          );
          return score != 0 ? score : a.$1.compareTo(b.$1);
        });
      return [for (final entry in ranked) entry.$2];
    }
    if (successful < 2) return rows;
    final played = rows.where((r) => r.success).toList()
      ..sort((a, b) => a.frameMs!.compareTo(b.frameMs!));
    return [...played, ...rows.where((r) => !r.success)];
  }

  List<ProbeResult> get slowSources =>
      homepage != null && _finished && completed == rows.length
      ? displayRows.where((r) => r.slowSource).toList()
      : const [];

  ProbeResult? get fastest {
    if (!_finished) return null;
    if (homepage != null) {
      return displayRows.where((r) => r.scoreMs != null).firstOrNull;
    }
    ProbeResult? winner;
    for (final row in rows) {
      if (row.success && (winner == null || row.frameMs! < winner.frameMs!))
        winner = row;
    }
    return winner;
  }

  final _active = <ProbeResult, _ProbeTask>{};
  int get activeCount => _active.length;
  int peakActive = 0;
  int peakSessions = 0;
  int get batchSize => _activeRows.length;
  int get batchCompleted => _activeRows.where((r) => r.complete).length;
  List<({ProbeResult row, PlaybackSession session})> get previews => [
    for (final entry in _active.entries)
      if (entry.value.session case final session?)
        (row: entry.key, session: session),
  ];
  int _run = 0;
  bool _closed = false;
  bool running = false;
  bool hasRun = false;
  bool interrupted = false;
  String testedTitle = '';
  int testedEpisode = 1;
  int get completed => rows.where((r) => r.complete).length;
  int get successful => rows.where((r) => r.success).length;

  bool _live(int generation) => !_closed && _run == generation && running;

  void invalidateNetwork() {
    if (_closed) return;
    if (running) {
      stop();
    } else if (homepage != null && _finished) {
      interrupted = true;
      notifyListeners();
    }
  }

  void stop() {
    if (!running) return;
    _run++;
    running = false;
    interrupted = true;
    for (final row in _activeRows) {
      if (!row.complete) row.stage = ProbeStage.cancelled;
    }
    final tasks = _active.values.toList();
    _active.clear();
    for (final task in tasks) {
      task.release();
    }
    onBusy(false);
    if (!_closed) notifyListeners();
  }

  Future<void> run(String title, int episode) async {
    if (_closed || running || targets.isEmpty) return;
    // Returned titles can exceed the query length limit. A scoped probe
    // only verifies this text, it never transmits it as a search query.
    testedTitle = targets.every((t) => t.hit != null)
        ? title.trim()
        : normalizeKeyword(title);
    if (testedTitle.isEmpty) throw const SourceException('INVALID_ARGUMENT');
    if (episode <= 0 || episode > 999999)
      throw const SourceException('INVALID_ARGUMENT');
    testedEpisode = episode;
    await _runRows();
  }

  Future<void> runLines({String? single}) async {
    if (_closed ||
        running ||
        targets.isEmpty ||
        targets.any((p) => p.selection == null))
      return;
    if (single != null &&
        !targets.any((p) => p.selection!.choice.line.id == single))
      return;
    await _runRows(single: single);
  }

  Future<void> retryVerified(ProbeResult row) async {
    if (_closed || !_finished || !rows.contains(row) || !row.needsVerification)
      return;
    await _runRows(only: row.target);
  }

  Future<void> _runRows({String? single, ProbeTarget? only}) async {
    final ticket = ++_run;
    running = hasRun = true;
    interrupted = false;
    final batch = <ProbeResult>[];
    for (final (index, target) in targets.indexed) {
      if (single != null && target.selection?.choice.line.id != single)
        continue;
      if (only != null && !identical(target, only)) continue;
      rows[index]._clearVerification();
      final row = ProbeResult(target);
      rows[index] = row;
      batch.add(row);
    }
    _activeRows = batch;
    peakActive = peakSessions = 0;
    var cursor = 0;
    Future<void> worker() async {
      while (_live(ticket) && cursor < batch.length) {
        final row = batch[cursor++];
        final task = _ProbeTask();
        _active[row] = task;
        if (activeCount > peakActive) peakActive = activeCount;
        try {
          await _measure(row, ticket, task);
        } catch (error) {
          if (!_live(ticket)) return;
          final code = _errorCode(error);
          row.errorCode = code;
          final registry = task.registry;
          if (homepage != null &&
              code == 'VERIFICATION_REQUIRED' &&
              error is SourceException &&
              registry != null) {
            final source = registry.provider(row.manifest.id);
            if (source is WebSourceProvider &&
                source.challengeEntry(error) != null) {
              row._verification = (registry: registry, ticket: error);
              task.registry = null;
            }
          }
          row.problem = code == 'NOT_FOUND' && row.line != null
              ? '播放资源不存在'
              : _problem(code);
          row.stage = ProbeStage.failed;
        } finally {
          _active.remove(row);
          task.release();
          if (_live(ticket) && row.complete) onMeasured?.call(row);
        }
        if (!_live(ticket)) return;
        // Sibling lines share the same site. Respect an access challenge
        // immediately, without pulling more work from its queue.
        if (row.target.selection != null &&
            const {
              'RATE_LIMITED',
              'LOGIN_REQUIRED',
              'VERIFICATION_REQUIRED',
              'CANCELLED',
            }.contains(row.errorCode)) {
          stop();
          return;
        }
        notifyListeners();
      }
    }

    onBusy(true);
    notifyListeners();
    try {
      final count = parallelism.clamp(1, 4);
      await Future.wait([
        for (int i = 0; i < count && i < batch.length; i++) worker(),
      ]);
    } finally {
      if (_live(ticket)) {
        running = false;
        onBusy(false);
        notifyListeners();
      }
    }
  }

  Future<void> _measure(ProbeResult row, int ticket, _ProbeTask task) async {
    void check() {
      if (!_live(ticket)) throw const SourceException('CANCELLED');
    }

    void stage(ProbeStage value) {
      check();
      row.stage = value;
      notifyListeners();
      check();
    }

    final id = row.manifest.id;
    checkSource?.call(id);
    check();
    if (!row.manifest.supportsPlayback) throw const SourceException('NO_MEDIA');
    final home = homepage;
    if (home != null) {
      stage(ProbeStage.home);
      final cancel = task.homeCancellation = Completer<void>();
      final timer = Stopwatch()..start();
      try {
        // A proxy check or plugin callback may still be awaiting a result
        // after the user stops. Do not let it hold up this worker.
        await Future.any<void>([home(row.target, cancel.future), cancel.future])
            .timeout(const Duration(seconds: 20));
        check();
        row.homeMs = timer.elapsedMilliseconds;
      } catch (error) {
        check();
        task.cancelHome();
        row.homeProblem = switch (_errorCode(error)) {
          'ACCESS_DENIED' => '访问受限',
          'POLICY_DENIED' => '地址不可用',
          'NOT_FOUND' => '首页不存在',
          final code => _problem(code),
        };
      } finally {
        task.homeCancellation = null;
      }
    }
    final source = row.target.fresh();
    final registry = task.registry = SourceRegistry(providers: [source]);
    final selected = row.target.selection;
    final VideoDetail detail;
    final LineChoice choice;
    if (selected != null) {
      detail = selected.detail;
      choice = selected.choice;
      if (detail.pluginId != null && detail.pluginId != id)
        throw const SourceException('INVALID_RESPONSE');
      final resolved = detail.episode(choice.line.id, choice.episode.id);
      if (!identical(resolved, choice.episode))
        throw const SourceException('INVALID_RESPONSE');
      if (source is WebSourceProvider) source.prime(detail);
    } else {
      final key = _titleKey(testedTitle);
      final timer = Stopwatch()..start();
      final hit = row.target.hit;
      if (hit != null) {
        row.exactMatches = hit.count;
        row.selectedVideoId = hit.videoId;
      } else {
        stage(ProbeStage.search);
        if (home != null) timer.reset();
        final reply = await registry.search(testedTitle, sourceIds: [id]).first;
        row.searchMs = timer.elapsedMilliseconds;
        check();
        if (reply.error != null) throw reply.error!;
        final items = reply.data!.items;
        final matches = items
            .where((item) => _titleKey(item.title) == key)
            .toList();
        if (matches.isEmpty && home == null) {
          throw const SourceException('NO_MATCH');
        }
        if (items.isEmpty) throw const SourceException('NOT_FOUND');
        final sample = matches.firstOrNull ?? items.first;
        row.exactMatches = matches.length;
        row.selectedVideoId = sample.id;
        if (home != null) row.sampleTitle = sample.title;
      }
      stage(ProbeStage.detail);
      timer.reset();
      detail = await registry.detail(id, row.selectedVideoId!);
      row.detailMs = timer.elapsedMilliseconds;
      check();
      if (detail.pluginId != null && detail.pluginId != id) {
        throw const SourceException('NO_MATCH');
      }
      if (home != null) {
        // This compares providers, not editions of a particular work. A
        // movie or special without any episode number is a valid sample.
        row.sampleTitle = detail.title;
        final line = detail.lines
            .where((l) => l.episodes.isNotEmpty)
            .firstOrNull;
        if (line == null) throw const SourceException('NO_EPISODE');
        choice = (line: line, episode: line.episodes.first);
        // Keep the validated episode page even when resolving or decoding
        // later fails. Never use the media URL as an original-site link.
        final page = choice.episode.pageUrl;
        final site = row.manifest;
        if (site.type == 'web' &&
            page != null &&
            site.allowsNavigation(page) &&
            page.origin == site.baseUrl.origin &&
            page.path.startsWith(site.play['prefix'] as String)) {
          row._playbackPage = page;
        }
      } else {
        if (_titleKey(detail.title) != key)
          throw const SourceException('NO_MATCH');
        final matched = probeEpisode(detail, testedEpisode);
        if (matched == null) throw const SourceException('NO_EPISODE');
        choice = matched;
      }
    }
    row.line = detail.lines.indexOf(choice.line) + 1;
    stage(ProbeStage.resolve);
    final watch = Stopwatch()..start();
    final request = PlayerRequest(
      detail: detail,
      lineId: choice.line.id,
      episodeId: choice.episode.id,
      source: source,
      sourceId: id,
      probe: true,
      preferences: PlaybackPreferences(skipAds: skipAds),
      automaticLines: false,
      network: network(id),
      startedAt: watch,
      builtIn: row.target.website,
      segmentOrigins: source is WebSourceProvider
          ? source.rules.segmentOrigins
          : const [],
      resolveLine: (line, ep) async {
        final target = await registry.play(
          id,
          videoId: detail.id,
          lineId: line.id,
          episodeId: ep.id,
        );
        check();
        row.resolveMs = watch.elapsedMilliseconds;
        stage(ProbeStage.frame);
        return target;
      },
      cancelResolve: registry.cancelPlayback,
    );
    final s = task.session =
        createSession?.call(request) ?? PlaybackSession(request);
    final sessions = _active.values.where((t) => t.session != null).length;
    if (sessions > peakSessions) peakSessions = sessions;
    notifyListeners();
    check();
    await s.start().timeout(const Duration(seconds: 30));
    check();
    if (!s.ready ||
        s.frameMs == null ||
        s.visible?.hasVisualFrame != true ||
        s.error != null) {
      throw s.challenge ?? SourceException(s.error ?? 'MEDIA_UNPLAYABLE');
    }
    row.frameMs = s.frameMs;
    stage(ProbeStage.verify);
    final initial = s.position;
    final changed = task.advanced = Completer<bool>();
    void tick() {
      if (changed.isCompleted) return;
      if (s.error != null || s.completed) {
        changed.complete(false);
        return;
      }
      if (s.playing &&
          !s.buffering &&
          s.position - initial >= const Duration(milliseconds: 350)) {
        changed.complete(true);
      }
    }

    s.addListener(tick);
    final bool advanced;
    try {
      advanced = await changed.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => false,
      );
    } finally {
      s.removeListener(tick);
    }
    check();
    if (!advanced || s.error != null)
      throw SourceException(s.error ?? 'STALLED');
    if (row.target.hit != null) row.resolved = (detail: detail, choice: choice);
    row.stage = ProbeStage.done;
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    stop();
    for (final row in rows) {
      row._clearVerification();
    }
    super.dispose();
  }
}
