part of 'shell.dart';

class _DetailPage extends StatefulWidget {
  const _DetailPage({
    required this.controller,
    required this.video,
    required this.related,
    this.showAlternatives = false,
    this.requestedNumber,
  });
  final List<UiVideo> Function() related;
  final int? requestedNumber;
  final bool showAlternatives;
  final CineIsleController controller;
  final UiVideo video;
  @override
  State<_DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<_DetailPage> {
  CineIsleController get _app => widget.controller;
  UiVideo? _alternative;
  UiVideo get _v => _alternative ?? widget.video;
  final _seen = <UiVideo>[];
  bool _changingSource = false;
  int? _requestedNumber;
  bool get _canChangeSource =>
      _app.sources.any((s) => s.enabled && s.id != _v.sourceId) ||
      widget.related().any(
        (item) =>
            !item.sameVideo(_v) &&
            _titleIdentity(item.title) == _titleIdentity(_v.title),
      );
  int? get _knownNumber {
    final choice = _choice;
    if (choice == null) return null;
    final n = episodeNumber(choice.episode);
    if (n == null ||
        choice.line.episodes
                .where((e) => episodeNumber(e) == n)
                .take(2)
                .length !=
            1)
      return null;
    return n;
  }

  Future<void> _chooseSource(int? number) async {
    if (!mounted || _busy || _changingSource) return;
    _changingSource = true;
    _prepare?.cancel();
    _app.prepareSelection(null);
    try {
      final selected = await showDialog<UiVideo>(
        context: context,
        builder: (_) => _SourcePicker(
          app: _app,
          current: _v,
          initial: [...widget.related(), ..._seen],
          number: number,
        ),
      );
      if (!mounted) return;
      if (selected == null ||
          _sourceOf(_app, selected.sourceId)?.enabled != true) {
        if (_detail == null && _error == null && widget.showAlternatives)
          await _load();
        else
          _selectionChanged();
        return;
      }
      if (_seen.every((e) => !e.sameVideo(_v))) _seen.add(_v);
      setState(() {
        _alternative = selected;
        _generation++;
        _requestedNumber = number;
        _detail = null;
        _lineIndex = 0;
        _episode = null;
        _error = null;
        _challenge = null;
        _group = 0;
        _manual = _missing = false;
      });
      await _load();
    } finally {
      _changingSource = false;
      if (mounted) setState(() {});
    }
  }

  void _locateAcrossSources(VideoDetail detail, int wanted) {
    _missing = false;
    _episode = null;
    _group = 0;
    if (_titleIdentity(detail.title) != _titleIdentity(_v.title)) return;
    final current = _currentLine;
    for (final line in [
      if (current != null) current,
      ...detail.lines.where((l) => l != current),
    ]) {
      final hits = line.episodes
          .where((e) => episodeNumber(e) == wanted)
          .take(2)
          .toList();
      if (hits.length != 1) continue;
      _lineIndex = detail.lines.indexOf(line);
      _episode = hits.single;
      _group = EpisodeRanges(line.episodes)
          .groupOf(line.episodes.indexOf(hits.single));
      return;
    }
  }

  UiSource? get _source => _sourceOf(_app, _v.sourceId);
  UiVideo? get _last {
    for (final item in _app.history) {
      if (item.sameVideo(_v)) return item;
    }
    return _v.episodeId == null ? null : _v;
  }

  VideoDetail? _detail;
  String? _error;
  SourceException? _challenge;
  int _lineIndex = 0, _generation = 0, _group = 0;
  Episode? _episode;
  bool _reversed = false, _busy = false, _favoriteBusy = false;
  bool _missing = false, _manual = false;
  LineChoice? get _choice {
    final l = _currentLine, episode = _episode;
    return l == null || episode == null ? null : (line: l, episode: episode);
  }

  bool get _canMeasure => _choice != null && _app.canTestLines(_v.sourceId);

  Map<String, LineTiming> _readings() {
    final selected = _choice;
    return selected == null
        ? const {}
        : _app.lineTimings(_v.sourceId, _detail!, selected);
  }

  void _preferFastest() {
    final selected = _choice;
    if (_manual || selected == null) return;
    final best = fastestLine(_detail!, selected, _readings());
    if (best == null || best.line.id == selected.line.id) return;
    _lineIndex = _detail!.lines.indexOf(best.line);
    _episode = best.episode;
    _group = EpisodeRanges(best.line.episodes)
        .groupOf(best.line.episodes.indexOf(best.episode));
  }

  Future<void> _testLines([String? single]) async {
    final selected = _choice;
    if (_busy || selected == null || !_canMeasure) return;
    _prepare?.cancel();
    _app.prepareSelection(null);
    setState(() => _busy = true);
    try {
      final chosen = await _app.testLines(
        context,
        _v.sourceId,
        _detail!,
        selected,
        single: single,
      );
      if (!mounted || _choice != selected) return;
      if (chosen != null) _manual = false;
      _preferFastest();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        _selectionChanged();
      }
    }
  }

  PlayLine? get _currentLine {
    final lines = _detail?.lines;
    return lines == null || lines.isEmpty ? null : lines[_lineIndex];
  }

  @override
  void initState() {
    super.initState();
    if (widget.showAlternatives) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_chooseSource(widget.requestedNumber));
      });
    } else if (_source?.enabled == true)
      _load();
  }

  Timer? _prepare;
  void _selectionChanged() {
    _prepare?.cancel();
    _app.prepareSelection(null);
    if (_episode == null || !_playable) return;
    _prepare = Timer(const Duration(milliseconds: 160), () {
      if (!mounted || _busy || ModalRoute.of(context)?.isCurrent != true)
        return;
      _app.prepareSelection(_selected);
    });
  }

  @override
  void dispose() {
    _prepare?.cancel();
    _app.prepareSelection(null);
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_generation;
    _error = null;
    _challenge = null;
    try {
      final detail = await _app.detail(_v);
      if (!mounted || gen != _generation) return;
      if (detail.id != _v.videoId ||
          (detail.pluginId != null && detail.pluginId != _v.sourceId))
        throw const SourceException('INVALID_RESPONSE');
      _detail = detail;
      final previous = _v.suggestedNumber != null ? _v : _last;
      final oldLine = detail.lines.indexWhere((l) => l.id == previous?.lineId);
      final available = detail.lines.indexWhere((l) => l.episodes.isNotEmpty);
      _lineIndex = oldLine >= 0 && detail.lines[oldLine].episodes.isNotEmpty
          ? oldLine
          : available >= 0
          ? available
          : 0;
      final episodes = _currentLine?.episodes ?? const <Episode>[];
      final oldEpisode = episodes.indexWhere(
        (e) => e.id == previous?.episodeId,
      );
      _missing =
          previous?.episodeId != null &&
          (oldLine != _lineIndex || oldEpisode < 0);
      _episode = _missing || episodes.isEmpty
          ? null
          : episodes[oldEpisode < 0 ? 0 : oldEpisode];
      _group = oldEpisode >= 0
          ? EpisodeRanges(episodes).groupOf(oldEpisode)
          : _reversed
          ? EpisodeRanges(episodes).count - 1
          : 0;
      if (_v.suggestedNumber != null)
        _locateAcrossSources(detail, _v.suggestedNumber!);
      if (_requestedNumber != null)
        _locateAcrossSources(detail, _requestedNumber!);
      _preferFastest();
      setState(() {});
      _selectionChanged();
    } catch (e) {
      if (mounted && gen == _generation)
        setState(() {
          _error = _errorCode(e);
          _challenge = e is SourceException && e.isChallenge ? e : null;
        });
    }
  }

  void _changeLine(int index) {
    _manual = true;
    if (_lineIndex == index) return;
    final episodes = _detail!.lines[index].episodes;
    if (episodes.isEmpty) return;
    final choice = _choice;
    final match = choice == null
        ? null
        : matchingEpisode(choice, _detail!.lines[index]);
    setState(() {
      _lineIndex = index;
      _requestedNumber = null;
      _episode = match ?? (episodes.length == 1 ? episodes.first : null);
      final ranges = EpisodeRanges(episodes);
      _group = _episode == null
          ? (_reversed ? ranges.count - 1 : 0)
          : ranges.groupOf(episodes.indexOf(_episode!));
      _missing = false;
    });
    _selectionChanged();
  }

  UiVideo get _selected {
    final previous = _last;
    final priorLine = _detail?.lines
        .where((l) => l.id == previous?.lineId)
        .firstOrNull;
    final matches =
        previous != null &&
        _choice != null &&
        priorLine != null &&
        (!_manual || priorLine.id == _choice!.line.id) &&
        matchingEpisode(_choice!, priorLine)?.id == previous.episodeId;
    return UiVideo(
      sourceId: _v.sourceId,
      videoId: _v.videoId,
      title: _detail?.title ?? _v.title,
      cover: _v.cover ?? _detail?.cover,
      episodeCount: _currentLine?.episodes.length,
      lineId: _currentLine?.id,
      episodeId: _episode?.id,
      episodeTitle: _episode?.title,
      manualLine: _manual,
      positionMs: matches && !previous.completed ? previous.positionMs : 0,
      durationMs: matches ? previous.durationMs : 0,
    );
  }

  bool get _playable => _source?.enabled == true;

  void _pickEpisode(Episode episode) {
    if (_busy || _changingSource || _detail == null || _source?.enabled != true)
      return;
    setState(() {
      _episode = episode;
      _requestedNumber = null;
      _missing = false;
      _preferFastest();
    });
    if (_playable) unawaited(_play());
  }

  Future<void> _play() async {
    if (_busy || _episode == null || !_playable) return;
    // An already prepared address for this exact selection is still usable.
    // Don't wait for another hover/selection debounce before opening playback.
    _prepare?.cancel();
    bool switchRequested = false;
    int? requested;
    setState(() => _busy = true);
    try {
      await _guard(
        context,
        () => _app.playWithRecovery(
          context,
          _selected,
          detail: _detail,
          requestAnother: _canChangeSource
              ? (number) {
                  switchRequested = true;
                  requested = number;
                }
              : null,
        ),
      );
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _preferFastest();
        });
    }
    if (mounted && switchRequested) await _chooseSource(requested);
  }

  Future<void> _save(bool current) async {
    if (_favoriteBusy) return;
    setState(() => _favoriteBusy = true);
    await _guard(context, () => _app.setFavorite(_selected, !current));
    if (mounted) setState(() => _favoriteBusy = false);
  }

  Future<void> _download() async {
    if (_busy || _episode == null || _currentLine == null || _detail == null)
      return;
    setState(() => _busy = true);
    final queued = await showDownloadPicker(
      context,
      controller: _app,
      video: _selected,
      detail: _detail!,
      line: _currentLine!,
      episodeId: _episode!.id,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (queued) Navigator.pop(context, true);
  }

  Widget _actions(bool compact) {
    final favorite = _app.favorites.any((v) => v.sameVideo(_v));
    final v = _selected;
    final enabled = _episode != null && !_busy;
    final download = _app.canDownload(v);
    final actionStyle = compact
        ? const ButtonStyle(
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 5),
            ),
          )
        : null;
    final actions = <Widget>[
      if (!_playable)
        OutlinedButton.icon(
          key: const Key('pick-other-provider'),
          onPressed: () => Navigator.pop(context),
          icon: const Icon(Icons.layers_outlined, size: 18),
          label: const Text('返回选择其他片源'),
        )
      else
        FilledButton.icon(
          key: const Key('play-detail'),
          style: actionStyle,
          onPressed: enabled ? _play : null,
          icon: const Icon(Icons.play_arrow_rounded, size: 20),
          label: Text(v.positionMs > 0 ? '续播' : '播放'),
        ),
      if (download)
        OutlinedButton.icon(
          key: const Key('pick-download'),
          style: actionStyle,
          onPressed: enabled ? _download : null,
          icon: const Icon(Icons.file_download_outlined, size: 19),
          label: const Text('下载'),
        ),
      OutlinedButton.icon(
        key: const Key('favorite'),
        style: actionStyle,
        onPressed: _favoriteBusy ? null : () => _save(favorite),
        icon: Icon(
          favorite ? Icons.favorite : Icons.favorite_border,
          color: favorite ? _accent : _ink,
          size: 18,
        ),
        label: Text(favorite ? '已收藏' : '收藏'),
      ),
    ];
    if (!compact) return Wrap(spacing: 8, runSpacing: 6, children: actions);
    return Row(
      children: [
        for (int i = 0; i < actions.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(flex: i == 0 ? 3 : 2, child: actions[i]),
        ],
      ],
    );
  }

  Widget _intro(bool compact) {
    final v = _selected;
    final count = _currentLine?.episodes.length;
    final cover = v.cover == null ? null : _app.coverFor(v);
    final summary = _detail?.description?.trim() ?? '';
    final meta = [
      _sourceName(_app, _v.sourceId),
      if (_app.isCachedDetail(_detail)) '上次获取的选集',
      if (count != null && count > 0)
        _detail?.complete == true ? '共 $count 集' : '已收录 $count 集',
    ];
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          v.title,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            height: 1.3,
            fontSize: compact ? 21 : 30,
          ),
        ),
        const SizedBox(height: 9),
        Text(
          meta.join('  ·  '),
          style: const TextStyle(
            fontSize: 14,
            color: Color(0xffc9d7e8),
            height: 1.45,
          ),
        ),
        if (_episode != null) ...[
          const SizedBox(height: 6),
          Text(
            '已选${_episode!.title}${v.positionMs > 0 ? '   ·   ${_clock(v.positionMs)}' : ''}',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: _accent,
            ),
          ),
        ],
      ],
    );
    final about = [
      if (summary.isNotEmpty) ...[
        const SizedBox(height: 12),
        _Synopsis(summary),
      ],
      if (_detail == null) ...[
        const SizedBox(height: 18),
        Row(
          children: [
            const SizedBox.square(
              dimension: 17,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '正在加载详情和剧集',
                style: const TextStyle(color: _secondary),
              ),
            ),
          ],
        ),
      ] else if (!compact) ...[
        const SizedBox(height: 18),
        _actions(false),
      ],
    ];
    final width = MediaQuery.sizeOf(context).width;
    final posterWidth = compact
        ? (width * .235).clamp(78.0, 126.0)
        : (width * .122).clamp(136.0, 184.0);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff142438), Color(0xff182e3f), Color(0xff153034)],
        ),
        borderRadius: BorderRadius.circular(compact ? 18 : 22),
      ),
      foregroundDecoration: BoxDecoration(
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(compact ? 18 : 22),
      ),
      child: Stack(
        children: [
          if (cover != null)
            Positioned.fill(
              child: RepaintBoundary(
                child: ClipRect(
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: 7,
                          sigmaY: 7,
                          tileMode: ui.TileMode.clamp,
                        ),
                        child: Image(
                          image: cover,
                          excludeFromSemantics: true,
                          fit: BoxFit.cover,
                          filterQuality: FilterQuality.low,
                          alignment: const Alignment(0, -.55),
                          errorBuilder: (context, _, __) =>
                              const SizedBox.shrink(),
                        ),
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              Color(0xf0111d2d),
                              Color(0xe1101c2b),
                              Color(0xab0a1729),
                            ],
                            stops: [0, .55, 1],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Padding(
            padding: EdgeInsets.all(compact ? 15 : 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: posterWidth,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(13),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x54000000),
                            offset: Offset(0, 6),
                            blurRadius: 18,
                          ),
                        ],
                      ),
                      child: AspectRatio(
                        aspectRatio: .71,
                        child: _Artwork(app: _app, video: v),
                      ),
                    ),
                    SizedBox(width: compact ? 15 : 28),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [text, if (!compact) ...about],
                      ),
                    ),
                    if (!compact) SizedBox(width: width * .04),
                  ],
                ),
                if (compact) ...about,
              ],
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _slivers(bool compact) {
    if (_source?.enabled != true) {
      return [
        SliverToBoxAdapter(
          child: _Empty(
            '此片源已停用或移除',
            action: '返回',
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ];
    }
    if (_error != null) {
      return [
        SliverToBoxAdapter(
          child: _Empty(
            _message(_error!),
            action: _retryLabel(_app, _v.sourceId, _challenge),
            onPressed: () async {
              final challenge = _challenge;
              if (challenge != null && _app.canVerify(_v.sourceId, challenge)) {
                var proceed = false;
                await _guard(context, () async {
                  proceed = await _app.verify(context, _v.sourceId, challenge);
                });
                if (!proceed ||
                    !mounted ||
                    _source?.enabled != true ||
                    !identical(_challenge, challenge))
                  return;
              }
              setState(() => _error = null);
              await _load();
            },
          ),
        ),
      ];
    }
    if (_detail == null) {
      return [SliverToBoxAdapter(child: _intro(compact))];
    }
    final list = _currentLine?.episodes ?? const <Episode>[];
    final lines = _detail!.lines;
    final times = _readings();
    final ranges = EpisodeRanges(list);
    final measureInHeader =
        _canMeasure &&
        lines.length > 1 &&
        (!compact ||
            (!ranges.enabled &&
                MediaQuery.textScalerOf(context).scale(14) <= 17));
    final from = ranges.start(_group);
    final to = ranges.end(_group);
    return [
      SliverToBoxAdapter(child: _intro(compact)),
      SliverToBoxAdapter(
        child: _Heading(
          '选集',
          end: list.length < 2 && !measureInHeader
              ? null
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (measureInHeader) _testButton(times),
                    if (ranges.enabled)
                      PopupMenuButton<int>(
                        key: const Key('episode-range'),
                        tooltip: '选择集数范围',
                        initialValue: _group,
                        onSelected: (index) => setState(() => _group = index),
                        itemBuilder: (context) => [
                          for (int i = 0; i < ranges.count; ++i)
                            _rangeItem(
                              ranges,
                              _reversed ? ranges.count - 1 - i : i,
                            ),
                        ],
                        child: Container(
                          height: 44,
                          constraints: BoxConstraints(
                            maxWidth: compact ? 119 : 176,
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: _surface,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: _line),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    ranges.label(_group),
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ),
                              const Icon(
                                Icons.expand_more,
                                size: 19,
                                color: _secondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (list.length >= 2)
                      TextButton.icon(
                        key: const Key('order'),
                        onPressed: () => setState(() {
                          _reversed = !_reversed;
                          _group = _reversed ? ranges.count - 1 : 0;
                        }),
                        icon: const Icon(Icons.sort, size: 19),
                        label: Text(_reversed ? '倒序' : '正序'),
                      ),
                  ],
                ),
        ),
      ),
      if (lines.length > 1 || _canMeasure)
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (lines.length > 1)
                  for (int i = 0; i < lines.length; i++)
                    _lineButton(i, lines[i], times[lines[i].id]),
                if (_canMeasure && !measureInHeader) _testButton(times),
              ],
            ),
          ),
        ),
      if (list.isEmpty)
        const SliverToBoxAdapter(child: _Empty('此作品暂时没有可播放的剧集'))
      else ...[
        if (_episode == null)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _missing
                    ? '上次播放的剧集已变更，请重新选集。'
                    : _requestedNumber != null
                    ? '未能确认第 $_requestedNumber 集，请手动选择。'
                    : '请选择要播放的剧集。',
                style: const TextStyle(color: _secondary),
              ),
            ),
          ),
        SliverLayoutBuilder(
          builder: (context, size) {
            final width = size.crossAxisExtent;
            final scale = (MediaQuery.textScalerOf(context).scale(14) / 14)
                .clamp(1.0, 1.6);
            final target = (compact ? 88 : 115) * scale;
            final total = to - from;
            var columns = ((width + 8) / target).round().clamp(1, 14);
            // A tiny last row is avoidable when there is room to adjust the grid.
            if (columns > 3 && total > columns && total % columns == 1) {
              final wider = columns + 1;
              if ((width + 8) / wider >= (compact ? 78 : 98) * scale) {
                columns = wider;
              } else if (total % (columns - 1) != 1) {
                columns--;
              }
            }
            return SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisExtent: 52 * scale,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              delegate: SliverChildBuilderDelegate((context, k) {
                final e = list[_reversed ? to - 1 - k : from + k];
                final active = e.id == _episode?.id;
                return Semantics(
                  selected: active,
                  child: FilledButton(
                    key: ValueKey('episode-${e.id}'),
                    style: FilledButton.styleFrom(
                      textStyle: Theme.of(context).textTheme.labelLarge,
                      backgroundColor: active ? _accent : _surface,
                      side: BorderSide(color: active ? _accent : _line),
                      foregroundColor: active ? _darkInk : _ink,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                    ),
                    onPressed: _busy || _changingSource
                        ? null
                        : () => _pickEpisode(e),
                    child: Text(
                      e.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                );
              }, childCount: to - from),
            );
          },
        ),
      ],
    ];
  }

  PopupMenuItem<int> _rangeItem(EpisodeRanges ranges, int group) =>
      PopupMenuItem<int>(
        key: ValueKey('range-$group'),
        value: group,
        child: Text(
          ranges.label(group),
          style: TextStyle(color: group == _group ? _accent : _ink),
        ),
      );

  Widget _testButton(Map<String, LineTiming> times) {
    final lines = _detail!.lines;
    return TextButton.icon(
      key: const Key('detail-line-tests'),
      style: TextButton.styleFrom(minimumSize: const Size(68, 42)),
      onPressed: _busy ? null : () => _testLines(),
      icon: const Icon(Icons.speed_rounded, size: 19),
      label: Text(
        lines.length == 1 && times[lines.single.id] != null
            ? '线路测速 · ${times[lines.single.id]!.duration}'
            : '线路测速',
      ),
    );
  }

  Widget _lineButton(int i, PlayLine line, LineTiming? time) {
    final enabled = line.episodes.isNotEmpty && !_busy;
    final score = _app.speedLabel(_v.sourceId, lineId: line.id);
    final name = _source?.catalogSize != null ? line.name : '线路 ${i + 1}';
    final label = '$name${score == null || score.isEmpty ? '' : ' · $score'}';
    final current = i == _lineIndex;
    final main = Semantics(
      selected: current,
      child: FilledButton(
        key: ValueKey('line-${line.id}'),
        style: FilledButton.styleFrom(
          foregroundColor: current ? _accent : _secondary,
          backgroundColor: Colors.transparent,
          minimumSize: const Size(65, 42),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: Theme.of(context).textTheme.labelLarge
              ?.copyWith(fontWeight: FontWeight.w600),
        ),
        onPressed: enabled ? () => _changeLine(i) : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (time != null)
              Text(
                '${time.sameEpisode ? '' : '上次 '}${time.duration}',
                key: ValueKey('detail-time-${line.id}'),
                style: TextStyle(
                  fontSize: 12,
                  color: !time.available || isSlowFirstFrame(time.frameMs!)
                      ? const Color(0xffffc28c)
                      : current
                      ? _accent
                      : _secondary,
                ),
              ),
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: current ? _tint : _surface,
        border: Border.all(color: current ? _glow : _line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: main),
          if (_canMeasure) ...[
            Container(width: 1, height: 20, color: current ? _glow : _line),
            IconButton(
              key: ValueKey('detail-probe-${line.id}'),
              tooltip: '测速 · $name',
              constraints: const BoxConstraints(minWidth: 40, minHeight: 42),
              padding: EdgeInsets.zero,
              icon: const Icon(Icons.speed_rounded, size: 17),
              color: current ? _accent : _secondary,
              onPressed: enabled && matchingEpisode(_choice!, line) != null
                  ? () => _testLines(line.id)
                  : null,
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context).width;
    final compact = screen <= 800;
    final margin = screen > 1660
        ? (screen - 1494) / 2
        : screen * (compact ? 0.043 : 0.05);
    return Scaffold(
      appBar: AppBar(
        title: _app.dragRegion(
          const SizedBox(
            height: kToolbarHeight,
            width: double.infinity,
            child: Align(alignment: Alignment.centerLeft, child: Text('作品详情')),
          ),
        ),
        actions: [
          if (_canChangeSource)
            TextButton.icon(
              key: const Key('switch-provider'),
              onPressed: _busy || _changingSource
                  ? null
                  : () => _chooseSource(_knownNumber),
              icon: const Icon(Icons.swap_horiz_rounded, size: 20),
              label: const Text('换片源'),
            ),
          if (_app.captionWidth > 0) SizedBox(width: _app.captionWidth),
        ],
        leading: IconButton(
          key: const Key('detail-back'),
          onPressed: () => Navigator.maybePop(context),
          tooltip: '返回',
          icon: const Icon(Icons.arrow_back),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListenableBuilder(
          listenable: _app,
          builder: (context, _) => Column(
            children: [
              Expanded(
                child: CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: EdgeInsets.fromLTRB(margin, 14, margin, 32),
                      sliver: SliverMainAxisGroup(slivers: _slivers(compact)),
                    ),
                  ],
                ),
              ),
              if (compact &&
                  _detail != null &&
                  _error == null &&
                  _source?.enabled == true)
                Container(
                  key: const Key('detail-actions'),
                  padding: EdgeInsets.symmetric(
                    horizontal: margin,
                    vertical: 10,
                  ),
                  decoration: const BoxDecoration(
                    color: _background,
                    border: Border(top: BorderSide(color: _line)),
                  ),
                  child: _actions(true),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Synopsis extends StatelessWidget {
  const _Synopsis(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final style = DefaultTextStyle.of(context).style.copyWith(
      fontSize: 14,
      height: 1.55,
      color: const Color(0xffccdaea),
      fontWeight: FontWeight.w400,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final measure = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 2,
        )..layout(maxWidth: box.maxWidth);
        final truncated = measure.didExceedMaxLines;
        measure.dispose();
        final copy = Text(
          text,
          style: style,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        );
        if (!truncated) return copy;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(child: copy),
            TextButton(
              key: const Key('read-description'),
              onPressed: () => showDialog<void>(
                context: context,
                builder: (context) => AlertDialog(
                  title: const Text('剧情简介'),
                  content: SingleChildScrollView(
                    child: SelectableText(
                      text,
                      style: style.copyWith(fontSize: 15, height: 1.7),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ),
              child: const Text('展开'),
            ),
          ],
        );
      },
    );
  }
}
