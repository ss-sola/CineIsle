import 'dart:async';
import 'dart:ui' as ui;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'activity.dart';
import 'controller.dart';

part 'catalog.dart';
part 'home.dart';
part 'library.dart';
part 'matches.dart';
part 'source_picker.dart';
part 'detail.dart';
part 'downloads.dart';
part 'common.dart';
part 'settings.dart';
part 'activity_view.dart';
part 'search.dart';

const _fallback = <String>[
  'Microsoft YaHei UI',
  'PingFang SC',
  'Noto Sans SC',
  'sans-serif',
];
const _background = Color(0xff090f19);
const _surface = Color(0xff131e2e);
const _raised = Color(0xff1e2c40);
const _accent = Color(0xff7ae5ce);
const _darkInk = Color(0xff09282a);
const _ink = Color(0xfff4f7fb);
const _secondary = Color(0xffa9b9cf);
const _line = Color(0x22b8d3ed);
const _cool = Color(0xff91b6de);
const _tint = Color(0xff173838);
const _glow = Color(0x397ae5ce);

Duration _motion(BuildContext context, [int ms = 160]) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: ms);

ThemeData cineIsleTheme() {
  final palette =
      ColorScheme.fromSeed(
        seedColor: _accent,
        brightness: Brightness.dark,
      ).copyWith(
        primary: _accent,
        onPrimary: _darkInk,
        surface: _surface,
        onSurface: _ink,
        onSurfaceVariant: _secondary,
        outlineVariant: _line,
      );
  final shape = RoundedRectangleBorder(borderRadius: BorderRadius.circular(12));
  return ThemeData(
    useMaterial3: true,
    colorScheme: palette,
    scaffoldBackgroundColor: _background,
    fontFamilyFallback: _fallback,
    focusColor: _accent.withAlpha(36),
    splashColor: _accent.withAlpha(20),
    textSelectionTheme: const TextSelectionThemeData(cursorColor: _accent),
    appBarTheme: const AppBarTheme(
      backgroundColor: _background,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 46),
        shape: shape,
        foregroundColor: _darkInk,
        textStyle: const TextStyle(
          fontFamilyFallback: _fallback,
          fontSize: 15,
          fontWeight: FontWeight.w600,
        ),
        padding: const EdgeInsets.symmetric(horizontal: 18),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        side: const BorderSide(color: _line),
        minimumSize: const Size(64, 46),
        foregroundColor: _ink,
        shape: shape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape, foregroundColor: _accent),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: _raised,
      contentTextStyle: TextStyle(
        fontFamilyFallback: _fallback,
        color: _ink,
        fontSize: 14,
      ),
      behavior: SnackBarBehavior.floating,
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(_secondary),
        overlayColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.hovered)
              ? _accent.withAlpha(28)
              : s.contains(WidgetState.focused)
              ? _glow
              : null,
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? _accent : _raised,
      ),
      thumbColor: WidgetStateProperty.resolveWith(
        (states) =>
            states.contains(WidgetState.selected) ? _darkInk : _secondary,
      ),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: _accent),
  );
}

enum _Page {
  home('首页', Icons.home_outlined),
  library('资料库', Icons.video_library_outlined),
  downloads('下载', Icons.file_download_outlined),
  sources('片源', Icons.layers_outlined);

  const _Page(this.label, this.icon);
  final String label;
  final IconData icon;
}

class CineIsleShell extends StatefulWidget {
  const CineIsleShell({super.key, required this.controller});
  final CineIsleController controller;

  @override
  State<CineIsleShell> createState() => _CineIsleShellState();
}

class _CineIsleShellState extends State<CineIsleShell> {
  _Page _page = _Page.home;
  bool _favorites = false, _finished = false;
  final _editor = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  String _query = '';
  String? _sourceFilter;
  final _groups = <String, UiSearchGroup>{};
  final _waiting = <String>{};
  final _interrupted = <String>{};
  int _groupLimit = 18;
  final _comparisons = <String, SourceComparison>{};
  Object? _comparisonContext;
  bool _comparing = false;
  StreamSubscription<UiSearchGroup>? _subscription;
  int _generation = 0;
  bool _opening = false;
  String? _afterVerification;
  CineIsleController get _app => widget.controller;

  @override
  void dispose() {
    _cancelSearch();
    _editor.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(CineIsleShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != _app) {
      _cancelSearch();
      _editor.clear();
      _query = '';
      _groups.clear();
      _comparisons.clear();
      _interrupted.clear();
      _groupLimit = 18;
      _sourceFilter = null;
    }
  }

  void _cancelSearch() {
    _generation++;
    _afterVerification = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    _waiting.clear();
  }

  void _top() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _navigate(_Page page) {
    _searchFocus.unfocus();
    _cancelSearch();
    _editor.clear();
    _top();
    setState(() {
      _query = '';
      _groups.clear();
      _comparisons.clear();
      _interrupted.clear();
      _groupLimit = 18;
      _sourceFilter = null;
      _page = page;
    });
  }

  void _quickSearch() {
    if (_searchFocus.hasFocus) return;
    if (!_app.sources.any((s) => s.enabled)) {
      _navigate(_Page.sources);
      return;
    }
    if (_page != _Page.home) _navigate(_Page.home);
    _top();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocus.requestFocus();
      _editor.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _editor.text.length,
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _retryGroup(UiSearchGroup group) async {
    final id = group.sourceId, challenge = group.challenge;
    final generation = _generation;
    if (challenge != null && _app.canVerify(id, challenge)) {
      var proceed = false;
      await _guard(context, () async {
        proceed = await _app.verify(context, id, challenge);
      });
      if (!proceed ||
          !mounted ||
          generation != _generation ||
          _sourceOf(_app, id)?.enabled != true ||
          _editor.text.trim() != _query)
        return;
    }
    if (_waiting.isEmpty) {
      _submit(_query, retryId: id);
    } else {
      // Do not cancel another source that is still returning its results.
      setState(() => _afterVerification = id);
    }
  }

  void _stopPending() {
    if (_waiting.isEmpty) return;
    setState(() {
      _interrupted.addAll(_waiting);
      _cancelSearch();
    });
  }

  void _submit(String raw, {String? retryId, Set<String>? only}) {
    final value = raw.trim();
    if (value.isEmpty) {
      _searchFocus.requestFocus();
      return;
    }
    if (value.runes.length > 100) {
      _notice(context, '片名最多输入 100 个字符');
      return;
    }
    final enabled = _app.sources.where((s) => s.enabled).toList();
    if (enabled.isEmpty) {
      _navigate(_Page.sources);
      return;
    }
    // Retry a single failed source without discarding results from the others.
    final currentFilter = enabled.any((s) => s.id == _sourceFilter)
        ? _sourceFilter
        : null;
    final target = retryId ?? currentFilter;
    final keep = value == _query && (retryId != null || only != null);
    if (keep) _interrupted.addAll(_waiting);
    _cancelSearch();
    final gen = _generation;
    _searchFocus.unfocus();
    _editor.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    if (retryId == null) _top();
    setState(() {
      _query = value;
      _sourceFilter = currentFilter;
      if (!keep) {
        _groups.clear();
        _comparisons.clear();
        _interrupted.clear();
        _groupLimit = 18;
      } else if (retryId != null) {
        _groups.remove(retryId);
      }
      _waiting.addAll(
        enabled
            .where(
              (s) =>
                  (target == null ? s.autoSearch : s.id == target) &&
                  (only == null || only.contains(s.id)),
            )
            .map((s) => s.id),
      );
    });
    _interrupted.removeAll(_waiting);
    bool active() => mounted && gen == _generation;
    void finish([String code = 'UNAVAILABLE']) {
      if (!active()) return;
      setState(() {
        for (final id in _waiting) {
          _groups[id] = UiSearchGroup(sourceId: id, errorCode: code);
        }
        _waiting.clear();
      });
      final retryId = _afterVerification;
      _afterVerification = null;
      if (retryId != null &&
          _sourceOf(_app, retryId)?.enabled == true &&
          _editor.text.trim() == _query)
        _submit(_query, retryId: retryId);
    }

    try {
      final results = only == null
          ? _app.search(value, sourceId: target)
          : _app.searchSubset(value, Set.unmodifiable(_waiting));
      _subscription = results.listen(
        (result) {
          if (!active() || !_waiting.contains(result.sourceId)) return;
          // A user who explicitly selects a gated source shouldn't have
          // to solve its challenge to keep watching via another plugin.
          final blocked =
              result.errorCode == 'VERIFICATION_REQUIRED' ||
              (const {
                    'ACCESS_DENIED',
                    'RATE_LIMITED',
                    'LOGIN_REQUIRED',
                  }.contains(result.errorCode) &&
                  _sourceOf(_app, result.sourceId)?.autoSearch == false);
          if (blocked &&
              target != null &&
              currentFilter == target &&
              enabled.any((s) => s.id != target && s.autoSearch)) {
            scheduleMicrotask(() {
              if (!active() || _query != value || _editor.text.trim() != value)
                return;
              setState(() {
                _sourceFilter = null;
                _waiting.remove(target);
                _groups.remove(target);
              });
              _notice(
                context,
                '${_sourceName(_app, result.sourceId)} ${result.errorCode == 'VERIFICATION_REQUIRED' ? '需要验证' : '暂时受限'}，已切换到其他片源',
              );
              final missing = enabled
                  .where(
                    (s) =>
                        s.autoSearch &&
                        s.id != target &&
                        !_groups.containsKey(s.id),
                  )
                  .map((s) => s.id)
                  .toSet();
              if (missing.isNotEmpty) _submit(value, only: missing);
            });
            return;
          }
          final found = <String>{};
          setState(() {
            _waiting.remove(result.sourceId);
            _groups[result.sourceId] = UiSearchGroup(
              sourceId: result.sourceId,
              items: result.items
                  .where(
                    (i) =>
                        i.sourceId == result.sourceId && found.add(i.videoId),
                  )
                  .toList(),
              errorCode: result.errorCode,
              challenge: result.challenge,
            );
          });
        },
        onError: (Object e) => finish(_errorCode(e)),
        onDone: () => finish(),
        cancelOnError: true,
      );
    } catch (e) {
      finish(_errorCode(e));
    }
  }

  void _filter(String? id) {
    setState(() {
      _sourceFilter = id;
      _groupLimit = 18;
    });
    final relevant = _app.sources.where(
      (s) => s.enabled && (id == null ? s.autoSearch : id == s.id),
    );
    final missing = relevant
        .where((s) => !_groups.containsKey(s.id))
        .map((s) => s.id)
        .toSet();
    if (missing.difference(_waiting).isNotEmpty) _submit(_query, only: missing);
  }

  Future<void> _resume(UiVideo v) async {
    if (_opening) return;
    if (_sourceOf(_app, v.sourceId)?.enabled != true && !_app.hasOffline(v)) {
      _notice(context, '请先启用此片源');
      return;
    }
    _opening = true;
    try {
      bool other = false;
      int? wanted;
      await _guard(
        context,
        () => _app.playWithRecovery(
          context,
          v,
          requestAnother: (n) {
            other = true;
            wanted = n;
          },
        ),
      );
      if (mounted && other)
        await _detail(v, showAlternatives: true, requestedNumber: wanted);
    } finally {
      _opening = false;
    }
  }

  Future<void> _openSettings() async {
    if (_opening) return;
    _opening = true;
    _searchFocus.unfocus();
    try {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => _SettingsPage(app: _app),
          settings: const RouteSettings(name: '/settings'),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  Future<void> _detail(
    UiVideo v, {
    bool showAlternatives = false,
    int? requestedNumber,
  }) async {
    _searchFocus.unfocus();
    final queued = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => _DetailPage(
          controller: _app,
          video: v,
          showAlternatives: showAlternatives,
          requestedNumber: requestedNumber,
          related: () => _groups.values.expand((g) => g.items).toList(),
        ),
      ),
    );
    if (queued == true && mounted) {
      _finished = false;
      _navigate(_Page.downloads);
    }
  }

  Widget _home(bool compact, double height) {
    final recent = _app.history
        .map((v) => v.continueTarget)
        .whereType<UiVideo>()
        .where(
          (v) =>
              _sourceOf(_app, v.sourceId)?.enabled == true ||
              _app.hasOffline(v),
        )
        .take(4)
        .toList();
    final favorites = _app.favorites
        .where(
          (v) =>
              _sourceOf(_app, v.sourceId)?.enabled == true &&
              recent.every((r) => !r.sameVideo(v)),
        )
        .take(4)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _SearchHero(
          compact: compact,
          app: _app,
          availableHeight: height,
          hasRecent: recent.isNotEmpty || favorites.isNotEmpty,
          filter: _sourceFilter,
          onFilter: (id) => setState(() => _sourceFilter = id),
          search: _searchField(compact, hero: true),
          enable: () => _navigate(_Page.sources),
        ),
        if (recent.isNotEmpty) ...[
          _Heading(
            '继续观看',
            tight: height < 660,
            end: TextButton(
              key: const Key('all-history'),
              onPressed: () {
                _favorites = false;
                _navigate(_Page.library);
              },
              style: TextButton.styleFrom(
                foregroundColor: _secondary,
                padding: EdgeInsets.zero,
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('全部记录'),
                  SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
          ),
          _HomeContinuations(
            app: _app,
            items: recent,
            resume: _resume,
            detail: _detail,
          ),
        ],
        if (favorites.isNotEmpty) ...[
          _Heading(
            '我的收藏',
            end: TextButton(
              key: const Key('all-favorites'),
              onPressed: () {
                _favorites = true;
                _navigate(_Page.library);
              },
              style: TextButton.styleFrom(
                foregroundColor: _secondary,
                padding: EdgeInsets.zero,
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('全部收藏'),
                  SizedBox(width: 4),
                  Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
          ),
          _FavoriteShelf(items: favorites, app: _app, detail: _detail),
        ],
      ],
    );
  }

  Widget _searchField(bool compact, {bool hero = false}) => _SearchField(
    hero: hero,
    app: _app,
    compact: compact,
    editor: _editor,
    focus: _searchFocus,
    submit: (q) => _submit(q),
  );

  Widget _grid(
    List<UiVideo> videos,
    bool compact,
    bool progress, {
    bool removable = false,
  }) => _PosterGrid(
    app: _app,
    videos: videos,
    compact: compact,
    progress: progress,
    onDetail: _detail,
    onResume: _resume,
    removable: removable,
  );

  Future<void> _compare(List<UiVideo> candidates) async {
    if (_comparing || _opening || candidates.isEmpty) return;
    final generation = _generation;
    final app = _app;
    final titleKey = _titleIdentity(candidates.first.title);
    final scope = app.comparisonContext;
    final last = scope == _comparisonContext ? _comparisons[titleKey] : null;
    _comparing = true;
    _searchFocus.unfocus();
    try {
      await _guard(context, () async {
        final report = await app.compareSources(
          context,
          List.unmodifiable(candidates),
          episode: last?.episode ?? 1,
        );
        if (!mounted ||
            report == null ||
            app != _app ||
            generation != _generation ||
            scope != app.comparisonContext)
          return;
        setState(() {
          if (scope != _comparisonContext) _comparisons.clear();
          _comparisonContext = scope;
          _comparisons[titleKey] = report.withoutStart();
        });
        final action = report.start;
        if (action == null) return;
        final v = action.video;
        // Never promote a failed, removed, or newly substituted version.
        if (report.interrupted ||
            report.forItem(v)?.frameMs == null ||
            !candidates.any(v.sameVideo) ||
            _sourceOf(app, v.sourceId)?.enabled != true)
          return;
        bool other = false;
        int? number;
        await app.playWithRecovery(
          context,
          v,
          detail: action.detail,
          requestAnother: (n) {
            other = true;
            number = n;
          },
        );
        if (mounted && other)
          await _detail(v, showAlternatives: true, requestedNumber: number);
      });
    } finally {
      _comparing = false;
    }
  }

  Widget _results(bool compact) {
    final sources = _app.sources.where((s) => s.enabled).toList();
    final id = sources.any((s) => s.id == _sourceFilter) ? _sourceFilter : null;
    final selected = sources
        .where((s) => id == null ? s.autoSearch : s.id == id)
        .toList();
    final stopped = selected
        .where((s) => _interrupted.contains(s.id))
        .map((s) => s.id)
        .toSet();
    final exactKey = _titleIdentity(_query);
    // Exact titles and plugins with an approved media host come first.
    // Keep source IDs distinct, even for different editions of the same title.
    final videos = [
      for (final exact in [true, false])
        for (final source in selected)
          for (final item in _groups[source.id]?.items ?? const <UiVideo>[])
            if ((_titleIdentity(item.title) == exactKey) == exact) item,
    ];
    final byTitle = _matchTitles(videos);
    final groupByTitle =
        id == null &&
        byTitle.length < videos.length &&
        (videos.length >= 3 ||
            byTitle.values.any((group) => _hasComparison(_app, group)));
    final failures = _groups.values
        .where(
          (g) => g.errorCode != null && selected.any((s) => s.id == g.sourceId),
        )
        .toList();
    String failureText(UiSearchGroup result) => result.items.isNotEmpty
        ? '连接暂时中断，已显示上次搜索结果'
        : result.errorCode == 'UNAVAILABLE'
        ? '暂时无法连接，请检查网络后重试'
        : _message(result.errorCode!);
    final pending = selected.where((s) => _waiting.contains(s.id)).toList();
    final isCollection =
        id != null &&
        selected.length == 1 &&
        selected.single.catalogSize != null &&
        _query == selected.single.name;
    final choices = [
      _Choice(
        sources.any((s) => !s.autoSearch) ? '自动选择' : '全部片源',
        id == null,
        () => _filter(null),
      ),
      for (final s in sources)
        _Choice(
          s.autoSearch ? s.name : '${s.name} · 按需',
          s.id == id,
          () => _filter(s.id),
          controlKey: ValueKey('filter-${s.id}'),
        ),
    ];
    final inline =
        MediaQuery.sizeOf(context).width >= 1120 &&
        !isCollection &&
        choices.length <= 6 &&
        MediaQuery.textScalerOf(context).scale(14) <= 16;
    final filters = compact && choices.length > 4
        ? Align(
            alignment: Alignment.centerLeft,
            child: PopupMenuButton<String>(
              tooltip: '筛选片源',
              initialValue: id ?? '',
              onSelected: (value) => _filter(value.isEmpty ? null : value),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: '',
                  child: Text(
                    sources.any((s) => !s.autoSearch) ? '自动选择' : '全部片源',
                  ),
                ),
                for (final s in sources)
                  PopupMenuItem(value: s.id, child: Text(s.name)),
              ],
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 15,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: _surface,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.filter_list, size: 19, color: _accent),
                    const SizedBox(width: 9),
                    Flexible(
                      child: Text(
                        id == null
                            ? (sources.any((s) => !s.autoSearch)
                                  ? '自动选择 · ${sources.where((s) => s.autoSearch).length}'
                                  : '全部片源 · ${sources.length}')
                            : selected.single.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Icon(Icons.expand_more, size: 17),
                  ],
                ),
              ),
            ),
          )
        : Wrap(
            spacing: 6,
            runSpacing: 4,
            alignment: inline ? WrapAlignment.end : WrapAlignment.center,
            children: choices,
          );
    return Column(
      children: [
        const SizedBox(height: 8),
        if (inline)
          Row(
            children: [
              Expanded(flex: 44, child: _searchField(compact)),
              const SizedBox(width: 18),
              Expanded(
                flex: 56,
                child: Align(alignment: Alignment.centerRight, child: filters),
              ),
            ],
          )
        else ...[
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: _searchField(compact),
            ),
          ),
          if (!isCollection) ...[const SizedBox(height: 12), filters],
        ],
        _Heading(
          isCollection
              ? '片单 · ${videos.length} 部'
              : videos.isEmpty && (pending.isNotEmpty || failures.isNotEmpty)
              ? '搜索结果'
              : groupByTitle
              ? '搜索结果 · ${byTitle.length} 组'
              : '搜索结果 · ${videos.length}',
          end: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (pending.isNotEmpty)
                IconButton(
                  key: const Key('stop-pending-search'),
                  tooltip: '停止等待',
                  icon: const Icon(Icons.stop_circle_outlined, size: 21),
                  onPressed: _stopPending,
                ),
              TextButton.icon(
                onPressed: () =>
                    _navigate(isCollection ? _Page.sources : _Page.home),
                icon: Icon(
                  isCollection ? Icons.arrow_back_rounded : Icons.close_rounded,
                  size: 17,
                ),
                label: Text(isCollection ? '返回片源' : '清空'),
                style: TextButton.styleFrom(foregroundColor: _secondary),
              ),
            ],
          ),
        ),
        if (stopped.isNotEmpty && pending.isEmpty)
          Row(
            children: [
              Expanded(
                child: Text(
                  '已停止等待 ${stopped.length} 个片源',
                  style: const TextStyle(color: _secondary, fontSize: 13),
                ),
              ),
              TextButton(
                key: const Key('resume-pending-search'),
                onPressed: () => _submit(_query, only: stopped),
                child: const Text('继续查找'),
              ),
            ],
          ),
        if (pending.isNotEmpty)
          _SearchProgress(
            pending: pending,
            compact: compact,
            hasResults: videos.isNotEmpty,
          ),
        if (groupByTitle)
          _MatchList(
            groups: byTitle.values.take(_groupLimit),
            app: _app,
            choose: _detail,
            compare: _compare,
            comparisons: _app.comparisonContext == _comparisonContext
                ? _comparisons
                : const {},
          )
        else if (videos.isNotEmpty)
          _grid(videos, compact, false),
        if (groupByTitle && byTitle.length > _groupLimit)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: OutlinedButton(
              key: const Key('more-groups'),
              onPressed: () => setState(() => _groupLimit += 18),
              child: Text('显示更多 · 还有 ${byTitle.length - _groupLimit} 组'),
            ),
          ),
        if (selected.isEmpty && sources.isNotEmpty)
          const _Empty('请从上方选择按需搜索的片源'),
        if (sources.isEmpty)
          _Empty(
            '暂无启用的片源',
            action: '管理片源',
            onPressed: () => _navigate(_Page.sources),
          ),
        if (selected.isNotEmpty &&
            pending.isEmpty &&
            videos.isEmpty &&
            stopped.isEmpty &&
            failures.isEmpty)
          _Empty(
            '没有找到相关影片',
            icon: Icons.search_off_rounded,
            action: '换个片名',
            onPressed: _quickSearch,
          ),
        for (final g in failures)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: _Block(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '${_sourceName(_app, g.sourceId)} · ${failureText(g)}',
                    ),
                  ),
                  TextButton(
                    onPressed:
                        _afterVerification == null &&
                            (_waiting.isEmpty ||
                                _app.canVerify(g.sourceId, g.challenge))
                        ? () => _retryGroup(g)
                        : null,
                    child: Text(
                      _afterVerification == g.sourceId
                          ? '等待重试'
                          : _retryLabel(_app, g.sourceId, g.challenge),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _content(bool compact, double viewportHeight) {
    switch (_page) {
      case _Page.home:
        return _query.isEmpty
            ? _home(compact, viewportHeight)
            : _results(compact);
      case _Page.library:
        return _Library(
          app: _app,
          favorites: _favorites,
          compact: compact,
          onTab: (value) {
            _top();
            setState(() => _favorites = value);
          },
          onSearch: _quickSearch,
          onResume: _resume,
          onDetail: _detail,
        );
      case _Page.downloads:
        return _Downloads(
          app: _app,
          finished: _finished,
          onTab: (value) {
            _top();
            setState(() => _finished = value);
          },
          onSearch: _quickSearch,
        );
      case _Page.sources:
        return _Sources(
          app: _app,
          openCatalog: (source) {
            _navigate(_Page.home);
            _sourceFilter = source.id;
            _submit(source.name);
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _app,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) {
          final compact = box.maxWidth <= 800;
          final width = box.maxWidth.clamp(0.0, 1660.0).toDouble();
          final inset = width * (compact ? 0.043 : 0.05);
          return PopScope(
            canPop: _query.isEmpty && _page == _Page.home,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && mounted) _navigate(_Page.home);
            },
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.slash): _quickSearch,
                if (_query.isNotEmpty || _page != _Page.home)
                  const SingleActivator(LogicalKeyboardKey.escape): () =>
                      _navigate(_Page.home),
              },
              child: Focus(
                autofocus: true,
                child: Scaffold(
                  bottomNavigationBar: compact
                      ? _BottomNav(page: _page, select: _navigate)
                      : null,
                  body: SafeArea(
                    bottom: !compact,
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 1660),
                        child: Padding(
                          padding: EdgeInsets.symmetric(horizontal: inset),
                          child: Column(
                            children: [
                              Stack(
                                children: [
                                  if (_app.captionWidth > 0)
                                    Positioned.fill(
                                      child: _app.dragRegion(
                                        const SizedBox.expand(
                                          key: Key('window-drag-region'),
                                        ),
                                      ),
                                    ),
                                  _Header(
                                    openSettings: _openSettings,
                                    page: _page,
                                    select: _navigate,
                                    compact: compact,
                                    demo: _app.isDemo,
                                    customFrame: _app.captionWidth > 0,
                                    reserved:
                                        (_app.captionWidth +
                                                10 -
                                                inset -
                                                (box.maxWidth - width) / 2)
                                            .clamp(0.0, _app.captionWidth)
                                            .toDouble(),
                                  ),
                                ],
                              ),
                              Expanded(
                                child: LayoutBuilder(
                                  builder: (context, viewport) {
                                    final bottom = compact ? 18.0 : 30.0;
                                    return ListView(
                                      controller: _scroll,
                                      keyboardDismissBehavior:
                                          ScrollViewKeyboardDismissBehavior
                                              .onDrag,
                                      padding: EdgeInsets.only(bottom: bottom),
                                      children: [
                                        _content(
                                          compact,
                                          viewport.maxHeight - bottom,
                                        ),
                                      ],
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
