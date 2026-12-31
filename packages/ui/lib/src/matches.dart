part of 'shell.dart';

String _titleIdentity(String title) => title.trim().toLowerCase().replaceAll(
  RegExp(r'(?<=[\u3400-\u9fff])\s+(?=[\u3400-\u9fff])'),
  '',
);

/// Visual grouping only. Never combine episode IDs, grants, progress, or
/// season metadata. Each row opens the exact record the plugin returned.
Map<String, List<UiVideo>> _matchTitles(List<UiVideo> items) {
  final groups = <String, List<UiVideo>>{};
  for (final v in items) {
    final key = _titleIdentity(v.title);
    (groups[key] ??= <UiVideo>[]).add(v);
  }
  return groups;
}

List<UiVideo> _testable(CineIsleController app, List<UiVideo> items) {
  if (!app.canCompareSources) return const [];
  final playable = {
    for (final source in app.sources)
      if (source.enabled) source.id,
  };
  return items
      .where((item) => playable.contains(item.sourceId))
      .toList(growable: false);
}

bool _hasComparison(CineIsleController app, List<UiVideo> items) =>
    _testable(app, items).map((v) => v.sourceId).toSet().length > 1;

class _MatchList extends StatelessWidget {
  const _MatchList({
    required this.groups,
    required this.app,
    required this.choose,
    required this.compare,
    required this.comparisons,
  });
  final ValueChanged<List<UiVideo>> compare;
  final Map<String, SourceComparison> comparisons;
  final Iterable<List<UiVideo>> groups;
  final CineIsleController app;
  final ValueChanged<UiVideo> choose;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = box.maxWidth > 1390
          ? 3
          : box.maxWidth >= 860
          ? 2
          : 1;
      const gap = 18.0;
      final width = (box.maxWidth - gap * (columns - 1) - .1) / columns;
      final rows = groups.toList(growable: false);
      // Keep every row stable as providers finish or add more versions.
      final height = width < 440 ? 264.0 : 332.0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < rows.length; i += columns) ...[
            if (i != 0) const SizedBox(height: gap),
            SizedBox(
              height: height,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (
                    int col = 0;
                    col < columns && i + col < rows.length;
                    col++
                  ) ...[
                    if (col != 0) const SizedBox(width: gap),
                    SizedBox(
                      key: ValueKey(
                        'match-card-${_titleIdentity(rows[i + col].first.title)}',
                      ),
                      width: width,
                      child: _MatchGroup(
                        app: app,
                        items: rows[i + col],
                        choose: choose,
                        width: width,
                        comparison:
                            comparisons[_titleIdentity(
                              rows[i + col].first.title,
                            )],
                        compare: compare,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      );
    },
  );
}

class _MatchGroup extends StatelessWidget {
  const _MatchGroup({
    required this.app,
    required this.items,
    required this.choose,
    required this.width,
    required this.compare,
    required this.comparison,
  });
  final ValueChanged<List<UiVideo>> compare;
  final SourceComparison? comparison;
  final CineIsleController app;
  final List<UiVideo> items;
  final ValueChanged<UiVideo> choose;
  final double width;
  @override
  Widget build(BuildContext context) {
    final small = width < 440;
    final video = items.first;
    final playable = _testable(app, items);
    final first = <String, UiVideo>{};
    for (final v in playable) {
      first.putIfAbsent(v.sourceId, () => v);
    }
    final canCompare = first.length > 1;
    final report = canCompare ? comparison : null;
    final tested = first.values
        .where((v) => report?.forItem(v) != null)
        .toList();
    final successful = tested
        .where((v) => report!.forItem(v)!.frameMs != null)
        .toList();
    UiVideo? best;
    if (report != null &&
        !report.interrupted &&
        tested.length == first.length &&
        successful.length > 1) {
      best = successful.reduce(
        (a, b) =>
            report.forItem(a)!.frameMs! <= report.forItem(b)!.frameMs! ? a : b,
      );
    }
    // If an earlier result for this exact title already fetched a poster,
    // do not start another poster request when a later provider is sorted first.
    final artwork =
        items
            .where(
              (v) =>
                  v.title == video.title &&
                  (v.year == null ||
                      video.year == null ||
                      v.year == video.year) &&
                  app.cachedCover(v) != null,
            )
            .firstOrNull ??
        video;
    final pad = small ? 12.0 : 18.0;
    final counts = <String, int>{}, indices = <String, int>{};
    for (final v in items) {
      counts[v.sourceId] = (counts[v.sourceId] ?? 0) + 1;
    }
    final versionsOnly = small && counts.length == 1 && items.length > 1;
    final artWidth = (width * .30).clamp(82.0, 172.0).toDouble();
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff19273a), Color(0xff101a29)],
        ),
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Padding(
        padding: EdgeInsets.all(pad),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: artWidth,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: .735,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(11),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          _Artwork(app: app, video: artwork),
                          Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              key: ValueKey(
                                'poster-${video.sourceId}-${video.videoId}',
                              ),
                              onTap: () => choose(video),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (canCompare) ...[
                    const SizedBox(height: 9),
                    OutlinedButton.icon(
                      key: ValueKey(
                        'compare-${video.sourceId}-${video.videoId}',
                      ),
                      onPressed: () => compare(playable),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _accent,
                        backgroundColor: const Color(0x112fe1bc),
                        side: const BorderSide(color: Color(0x507ae5ce)),
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: const Size(0, 38),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: const Icon(Icons.speed_rounded, size: 17),
                      label: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          small ? '测速' : '片源测速',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SizedBox(width: small ? 12 : 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 2),
                  Text(
                    video.title,
                    style: TextStyle(
                      fontSize: small ? 17 : 21,
                      fontWeight: FontWeight.w700,
                      color: _ink,
                      height: 1.22,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 7),
                  Text(
                    versionsOnly
                        ? '${_sourceName(app, video.sourceId)}  ·  ${items.length} 个版本'
                        : '${counts.length} 个片源${counts.length < items.length ? '  ·  ${items.length} 个版本' : ''}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: _secondary),
                  ),
                  if (report != null && tested.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Text(
                        '第 ${report.episode} 集 · 首帧${report.interrupted ? ' · 已停止' : ''}',
                        key: ValueKey(
                          'compare-episode-${video.sourceId}-${video.videoId}',
                        ),
                        style: const TextStyle(color: _cool, fontSize: 12),
                      ),
                    ),
                  SizedBox(height: small ? 6 : 10),
                  Expanded(
                    child: SingleChildScrollView(
                      key: ValueKey(
                        'match-sources-${_titleIdentity(video.title)}',
                      ),
                      primary: false,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final v in items)
                            _row(
                              v,
                              counts,
                              indices,
                              small,
                              first[v.sourceId]?.sameVideo(v) == true
                                  ? report?.forItem(v)
                                  : null,
                              best?.sameVideo(v) == true,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(
    UiVideo v,
    Map<String, int> counts,
    Map<String, int> indices,
    bool small,
    ResultReading? reading,
    bool best,
  ) {
    final source = _sourceOf(app, v.sourceId);
    final duplicate = counts[v.sourceId]! > 1;
    final index = indices.update(v.sourceId, (n) => n + 1, ifAbsent: () => 1);
    final name = source?.name ?? '片源已移除';
    final tone = source?.enabled == true ? _accent : _secondary;
    final showName = !small || !duplicate || counts.length != 1;
    final identity = Text(
      name,
      style: TextStyle(
        fontSize: small ? 13 : 14.5,
        fontWeight: FontWeight.w600,
        color: tone,
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final version = FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Text(
        '版本 $index',
        style: TextStyle(
          fontSize: small ? 13 : 14,
          color: tone,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    final label = v.remark ?? (v.year?.toString() ?? '');
    final speed = app.speedLabel(v.sourceId);
    final time = reading?.frameMs;
    final slow = time != null && isSlowFirstFrame(time);
    final info = time == null
        ? reading?.problem
        : '${(time / 1000).toStringAsFixed(3)} 秒${slow ? ' · 缓慢' : ''}${best ? ' · 最快' : ''}';
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('caption-${v.sourceId}-${v.videoId}'),
        borderRadius: BorderRadius.circular(7),
        hoverColor: _accent.withAlpha(16),
        onTap: () => choose(v),
        child: Container(
          constraints: BoxConstraints(minHeight: small ? 44 : 43),
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: _line)),
          ),
          padding: info == null
              ? null
              : const EdgeInsets.symmetric(vertical: 7),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (!small) ...[
                    Icon(
                      source?.enabled == true
                          ? Icons.play_circle_outline_rounded
                          : Icons.info_outline_rounded,
                      size: 17,
                      color: source?.enabled == true ? _accent : _secondary,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    flex: 5,
                    child: !duplicate
                        ? identity
                        : !showName
                        ? version
                        : small
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [identity, version],
                          )
                        : Row(
                            children: [
                              Flexible(child: identity),
                              const SizedBox(width: 7),
                              version,
                            ],
                          ),
                  ),
                  if (speed != null && speed.isNotEmpty) ...[
                    const SizedBox(width: 3),
                    _Badge(speed),
                  ],
                  if (label.isNotEmpty && (!small || speed == null))
                    Expanded(
                      flex: 4,
                      child: Text(
                        label,
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontSize: 12, color: _secondary),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                      ),
                    ),
                  const SizedBox(width: 4),
                  const Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: _secondary,
                  ),
                ],
              ),
              if (info != null)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    info,
                    key: ValueKey('comparison-${v.sourceId}-${v.videoId}'),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: time == null || slow
                          ? const Color(0xffffc28c)
                          : best
                          ? _accent
                          : _ink,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
