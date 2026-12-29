part of 'shell.dart';

/// Source selection is local. Only pressing Search can start a request.
class _HomeScope extends StatelessWidget {
  const _HomeScope({
    required this.sources,
    required this.active,
    required this.choose,
    required this.manage,
  });
  final List<UiSource> sources;
  final String? active;
  final ValueChanged<String?> choose;
  final VoidCallback manage;

  @override
  Widget build(BuildContext context) {
    final automatic = sources.where((s) => s.autoSearch).length;
    final current = sources.where((s) => s.id == active).firstOrNull;
    final summary =
        current?.name ?? (automatic > 0 ? '自动搜索 · $automatic 个片源' : '选择搜索片源');
    return PopupMenuButton<String>(
      key: const Key('hero-sources'),
      tooltip: '选择搜索片源',
      color: const Color(0xff162334),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: const BorderSide(color: _line),
      ),
      position: PopupMenuPosition.under,
      constraints: const BoxConstraints(
        minWidth: 226,
        maxWidth: 315,
        maxHeight: 400,
      ),
      onOpened: () => FocusScope.of(context).unfocus(),
      onSelected: (key) {
        if (key == '@manage') {
          manage();
          return;
        }
        choose(key == '@all' ? null : key);
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: '@all',
          enabled: automatic > 0,
          key: const Key('scope-all'),
          child: _scopeLine(
            '自动搜索',
            '$automatic 个片源',
            current == null,
            Icons.layers_outlined,
          ),
        ),
        const PopupMenuDivider(),
        for (final s in sources)
          PopupMenuItem(
            value: s.id,
            key: ValueKey('scope-${s.id}'),
            child: _scopeLine(
              s.name,
              s.autoSearch ? '' : '按需',
              s.id == current?.id,
              Icons.public_rounded,
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: '@manage',
          key: const Key('scope-settings'),
          child: _scopeLine('管理片源', '', false, Icons.tune_rounded),
        ),
      ],
      child: Semantics(
        button: true,
        label: '搜索范围，$summary',
        child: Container(
          constraints: const BoxConstraints(minHeight: 36),
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.layers_outlined, size: 17, color: _accent),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  summary,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: const TextStyle(
                    color: Color(0xffd5e6f5),
                    fontWeight: FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: Color(0xffc7d9e9),
                size: 18,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _scopeLine(
    String name,
    String trailing,
    bool selected,
    IconData icon,
  ) {
    return Row(
      children: [
        Icon(icon, color: selected ? _accent : _secondary, size: 18),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: 14,
              color: selected ? _accent : _ink,
            ),
          ),
        ),
        if (trailing.isNotEmpty) ...[
          const SizedBox(width: 7),
          Text(
            trailing,
            style: const TextStyle(color: _secondary, fontSize: 12),
          ),
        ],
        const SizedBox(width: 8),
        if (selected) const Icon(Icons.check_rounded, color: _accent, size: 19),
      ],
    );
  }
}

class _HomeContinuations extends StatelessWidget {
  const _HomeContinuations({
    required this.app,
    required this.items,
    required this.resume,
    required this.detail,
  });
  final CineIsleController app;
  final List<UiVideo> items;
  final ValueChanged<UiVideo> resume, detail;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final w = box.maxWidth;
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        final stacked = w < 700 || scale > 1.4;
        Widget tile(
          UiVideo item, {
          bool big = false,
          bool leading = false,
          double? cover,
        }) {
          return _ResumeTile(
            app: app,
            video: item,
            feature: big,
            leading: leading,
            coverWidth: cover,
            resume: () => resume(item),
            details: () => detail(item),
          );
        }

        if (stacked)
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, item) in items.indexed) ...[
                if (i != 0) const SizedBox(height: 10),
                tile(item, leading: i == 0, cover: w < 345 ? 68 : 76),
              ],
            ],
          );
        if (items.length == 1)
          return tile(
            items.first,
            big: true,
            leading: true,
            cover: w > 1000 ? 118 : 105,
          );
        if (items.length == 2 || w < 870)
          return Wrap(
            spacing: 16,
            runSpacing: 14,
            children: [
              for (final (i, item) in items.indexed)
                SizedBox(
                  width: (w - 16) / 2,
                  child: tile(
                    item,
                    big: w >= 900,
                    leading: i == 0,
                    cover: w >= 1000 ? 106 : 82,
                  ),
                ),
            ],
          );
        final cover = items.length == 3 ? 142.0 : 178.0;
        return SizedBox(
          height:
              (items.length == 3 ? 258.0 : 338.0) +
              (scale - 1).clamp(0.0, 1.5) * 180,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                flex: 55,
                child: tile(
                  items.first,
                  big: true,
                  leading: true,
                  cover: cover,
                ),
              ),
              const SizedBox(width: 18),
              Expanded(
                flex: 45,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final item in items.skip(1)) ...[
                      if (item != items[1]) const SizedBox(height: 10),
                      Expanded(
                        child: tile(item, cover: items.length == 3 ? 69 : 60),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _ResumeTile extends StatefulWidget {
  const _ResumeTile({
    required this.app,
    required this.video,
    required this.feature,
    required this.leading,
    required this.resume,
    required this.details,
    this.coverWidth,
  });
  final CineIsleController app;
  final UiVideo video;
  final VoidCallback resume, details;
  final bool feature, leading;
  final double? coverWidth;
  @override
  State<_ResumeTile> createState() => _ResumeTileState();
}

class _ResumeTileState extends State<_ResumeTile> {
  bool active = false;
  @override
  Widget build(BuildContext context) {
    final v = widget.video;
    final width = widget.coverWidth ?? 77;
    final big = widget.feature;
    final lead = widget.leading;
    final local = widget.app.hasOffline(v);
    final title = v.title;
    final next = v.suggestedNumber != null;
    final id = '${v.sourceId}-${v.videoId}';
    final speed = local || _sourceOf(widget.app, v.sourceId)?.enabled != true
        ? null
        : widget.app.speedLabel(v.sourceId);
    final service = local ? '已下载' : _sourceName(widget.app, v.sourceId);
    final meta = [
      if (v.episodeTitle?.isNotEmpty == true) v.episodeTitle!,
      service,
    ].join(' · ');
    final art = v.cover != null && big ? widget.app.cachedCover(v) : null;
    final percent = v.durationMs > 0
        ? (v.positionMs / v.durationMs).clamp(0.0, 1.0).toDouble()
        : 0.0;
    final roomy = big && width > 135;
    final radius = BorderRadius.circular(big ? 19 : 15);
    final action = next ? '播放下一集' : '继续播放';
    final artwork = ClipRRect(
      borderRadius: BorderRadius.circular(big ? 12 : 10),
      child: SizedBox(
        width: width,
        height: width * (big ? 1.34 : 1.22),
        child: _Artwork(app: widget.app, video: v),
      ),
    );
    final label = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          key: ValueKey('home-title-$id'),
          maxLines: big ? 2 : 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: big ? (roomy ? 24 : 21) : 16,
            height: 1.3,
            color: active ? _accent : _ink,
            fontWeight: FontWeight.w700,
          ),
        ),
        SizedBox(height: big ? 7 : 3),
        Row(
          children: [
            Expanded(
              child: Text(
                meta,
                style: TextStyle(
                  fontSize: big ? 14 : 12.5,
                  color: const Color(0xffb8cadd),
                ),
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
              ),
            ),
            if (speed != null && speed.isNotEmpty) ...[
              const SizedBox(width: 5),
              _Badge(speed),
            ],
          ],
        ),
      ],
    );
    final progress = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (next)
          const Text(
            '下一集',
            style: TextStyle(
              color: _accent,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          )
        else ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: Text(
                  _clock(v.positionMs),
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: big ? 14 : 12,
                    fontWeight: FontWeight.w600,
                    color: _ink,
                  ),
                ),
              ),
              if (v.durationMs > 0) ...[
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    _clock(v.durationMs),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: big ? 14 : 12,
                      color: _secondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (v.durationMs > 0) ...[
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: percent,
              color: _accent,
              backgroundColor: const Color(0x364a647e),
              minHeight: big ? 5 : 4,
              borderRadius: BorderRadius.circular(9),
              semanticsLabel: '已观看',
            ),
          ],
        ],
      ],
    );
    final button = FilledButton.icon(
      key: ValueKey('home-continue-$id'),
      onPressed: widget.resume,
      style: FilledButton.styleFrom(
        minimumSize: const Size(110, 42),
        padding: const EdgeInsets.symmetric(horizontal: 16),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      icon: Icon(
        next ? Icons.skip_next_rounded : Icons.play_arrow_rounded,
        size: 21,
      ),
      label: Text(action, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    return MouseRegion(
      onEnter: (_) => setState(() => active = true),
      onExit: (_) => setState(() => active = false),
      child: AnimatedContainer(
        duration: _motion(context),
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: lead ? const Color(0xff132334) : _surface,
          borderRadius: radius,
          border: Border.all(
            color: active
                ? _glow
                : lead
                ? const Color(0x447ae5ce)
                : _line,
          ),
        ),
        child: Stack(
          alignment: Alignment.centerLeft,
          children: [
            if (art != null)
              Positioned.fill(
                child: ExcludeSemantics(
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 19, sigmaY: 19),
                    child: Image(
                      image: art,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                ),
              ),
            if (art != null || lead)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: art == null
                          ? const [Color(0x30155559), Color(0x07182355)]
                          : const [
                              Color(0xee0f202e),
                              Color(0xe9162436),
                              Color(0xbd132432),
                            ],
                    ),
                  ),
                ),
              ),
            Material(
              type: MaterialType.transparency,
              child: LayoutBuilder(
                builder: (context, box) {
                  final wide = big && box.maxWidth > 690 && !roomy;
                  final small = box.maxWidth < 320;
                  final compactCover = box.maxWidth < 280;
                  final padding = big ? 17.0 : 10.0;
                  final useButton = lead && big && box.maxWidth > 410;
                  final view = Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Semantics(
                        label: '$action $title，$meta',
                        button: true,
                        child: InkWell(
                          key: ValueKey('poster-$id'),
                          borderRadius: BorderRadius.circular(11),
                          onTap: widget.resume,
                          child: artwork,
                        ),
                      ),
                      SizedBox(
                        width: big
                            ? 20
                            : small
                            ? 10
                            : 14,
                      ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkWell(
                              key: ValueKey('caption-$id'),
                              onTap: widget.details,
                              borderRadius: BorderRadius.circular(7),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minHeight: 44,
                                ),
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: label,
                                ),
                              ),
                            ),
                            SizedBox(
                              height: roomy
                                  ? 21
                                  : big
                                  ? 15
                                  : 7,
                            ),
                            InkWell(
                              onTap: widget.resume,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: wide ? 490 : double.infinity,
                                ),
                                child: progress,
                              ),
                            ),
                            if (useButton && !wide) ...[
                              SizedBox(height: roomy ? 19 : 10),
                              button,
                            ],
                          ],
                        ),
                      ),
                      if (wide && useButton) ...[
                        const SizedBox(width: 24),
                        button,
                        const SizedBox(width: 13),
                      ] else if (!compactCover && (!big || !useButton)) ...[
                        const SizedBox(width: 6),
                        IconButton(
                          onPressed: widget.resume,
                          tooltip: action,
                          style: IconButton.styleFrom(
                            backgroundColor: lead
                                ? _accent.withAlpha(28)
                                : Colors.transparent,
                            foregroundColor: lead ? _accent : _secondary,
                            minimumSize: const Size(36, 40),
                          ),
                          icon: Icon(
                            lead
                                ? Icons.play_arrow_rounded
                                : Icons.chevron_right_rounded,
                            size: lead ? 25 : 21,
                          ),
                        ),
                      ],
                    ],
                  );
                  return Padding(padding: EdgeInsets.all(padding), child: view);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Only non-duplicate, locally saved titles are shown. Tapping a favorite
/// always opens the detail page so a new episode isn't chosen implicitly.
class _FavoriteShelf extends StatelessWidget {
  const _FavoriteShelf({
    required this.items,
    required this.app,
    required this.detail,
  });
  final List<UiVideo> items;
  final CineIsleController app;
  final ValueChanged<UiVideo> detail;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final columns = box.maxWidth < 500
          ? 1
          : box.maxWidth < 810
          ? 2
          : box.maxWidth < 1180
          ? 3
          : 4;
      final n = columns.clamp(1, items.length);
      final width = (box.maxWidth - 12 * (n - 1)) / n;
      return Wrap(
        spacing: 12,
        runSpacing: 10,
        children: [
          for (final v in items)
            SizedBox(
              width: width,
              child: Material(
                color: _surface,
                borderRadius: BorderRadius.circular(14),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: ValueKey('home-favorite-${v.sourceId}-${v.videoId}'),
                  onTap: () => detail(v),
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: Row(
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: SizedBox(
                            width: 53,
                            height: 68,
                            child: _Artwork(app: app, video: v),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                v.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                _sourceName(app, v.sourceId),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: _secondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: _secondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    },
  );
}
