part of 'shell.dart';

String _clock(int ms) {
  final seconds = ms < 0 ? 0 : ms ~/ 1000;
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return hours > 0
      ? '$hours:${two(minutes)}:${two(seconds % 60)}'
      : '$minutes:${two(seconds % 60)}';
}

/// Missing or unapproved covers never impersonate a title.
class _Artwork extends StatelessWidget {
  const _Artwork({required this.app, required this.video});
  final CineIsleController app;
  final UiVideo video;
  @override
  Widget build(BuildContext context) {
    const fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xff243344), Color(0xff142231)],
        ),
      ),
      child: Center(child: Icon(Icons.movie_outlined, size: 32, color: _cool)),
    );
    final image = video.cover == null ? null : app.coverFor(video);
    if (image == null) return fallback;
    return Image(
      image: image,
      excludeFromSemantics: true,
      fit: BoxFit.cover,
      frameBuilder: (context, child, frame, synchronous) =>
          frame == null ? fallback : child,
      errorBuilder: (context, _, __) => fallback,
    );
  }
}

class _PosterGrid extends StatefulWidget {
  const _PosterGrid({
    required this.app,
    required this.videos,
    required this.compact,
    required this.progress,
    required this.onDetail,
    required this.onResume,
    required this.removable,
  });
  final CineIsleController app;
  final List<UiVideo> videos;
  final bool compact, progress, removable;
  final ValueChanged<UiVideo> onDetail, onResume;

  @override
  State<_PosterGrid> createState() => _PosterGridState();
}

class _PosterGridState extends State<_PosterGrid> {
  int _visible = 24;
  @override
  void didUpdateWidget(_PosterGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.videos.isEmpty ||
        oldWidget.videos.isEmpty ||
        !widget.videos.first.sameVideo(oldWidget.videos.first))
      _visible = 24;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth < 242
            ? 1
            : widget.compact
            ? 2
            : widget.progress
            ? (box.maxWidth / 250).floor().clamp(3, 4)
            : (box.maxWidth / 178).floor().clamp(3, 8);
        final space = widget.compact
            ? 14.0
            : (box.maxWidth * .0175).clamp(15.0, 26.0).toDouble();
        final width = ((box.maxWidth - (columns - 1) * space) / columns - .01)
            .clamp(0.0, box.maxWidth)
            .toDouble();
        return Column(
          children: [
            SizedBox(
              width: box.maxWidth,
              child: Wrap(
                spacing: space,
                runSpacing: widget.compact ? 15 : 21,
                children: [
                  for (final v in widget.videos.take(_visible))
                    SizedBox(
                      key: ValueKey((
                        v.sourceId,
                        v.videoId,
                        v.lineId,
                        v.episodeId,
                      )),
                      width: width,
                      child: _Poster(
                        video: v,
                        app: widget.app,
                        compact: widget.compact,
                        progress: widget.progress,
                        removable: widget.removable,
                        onDetail: () => widget.onDetail(v),
                        onResume: () => widget.onResume(v),
                      ),
                    ),
                ],
              ),
            ),
            if (widget.videos.length > _visible)
              Padding(
                padding: const EdgeInsets.only(top: 20),
                child: OutlinedButton(
                  onPressed: () => setState(() => _visible += 24),
                  child: const Text('显示更多'),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Poster extends StatefulWidget {
  const _Poster({
    required this.app,
    required this.video,
    required this.compact,
    required this.progress,
    required this.removable,
    required this.onDetail,
    required this.onResume,
  });
  final CineIsleController app;
  final UiVideo video;
  final bool compact, progress, removable;
  final VoidCallback onDetail, onResume;
  @override
  State<_Poster> createState() => _PosterState();
}

class _PosterState extends State<_Poster> {
  bool _hover = false, _focus = false;

  Future<void> _remove() async {
    final v = widget.video;
    final history = widget.progress;
    final label = history ? '移除记录' : '取消收藏';
    final confirmed = await _confirm(
      context,
      label,
      '确定要从${history ? '观看历史' : '收藏'}移除“${v.title}”？',
      accept: label,
    );
    if (!mounted || !confirmed) return;
    await _guard(
      context,
      () => history
          ? widget.app.removeHistory(v)
          : widget.app.setFavorite(v, false),
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.video, app = widget.app;
    final source = _sourceOf(app, v.sourceId);
    final enabled = source?.enabled == true;
    final local = widget.progress && app.hasOffline(v);
    final canResume = widget.progress && ((enabled && !v.completed) || local);
    final sourceName = source == null
        ? '片源已移除'
        : enabled
        ? source.name
        : '片源已停用';
    final badge = enabled ? app.speedLabel(v.sourceId) : null;
    final percent = (v.positionMs / (v.durationMs > 0 ? v.durationMs : 1))
        .clamp(0.0, 1.0)
        .toDouble();
    final meta = [
      if (widget.progress && v.episodeTitle != null) v.episodeTitle!,
      if (!widget.progress && v.episodeCount != null) '共 ${v.episodeCount} 集',
      if (local) '已下载' else sourceName,
      if (v.year != null) '${v.year}',
    ].join(' · ');
    final removable =
        widget.removable && (!widget.progress || app.canRemoveHistory);
    final hover = _hover || _focus;
    final resumeTime = v.suggestedNumber != null
        ? '下一集'
        : v.completed
        ? '已看完'
        : _clock(v.positionMs);

    Widget poster({required bool small, bool horizontal = false}) => Semantics(
      button: true,
      label: canResume ? '续播 ${v.title}，$meta，$resumeTime' : '查看 ${v.title} 详情',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(
          horizontal
              ? 10
              : small
              ? 12
              : 15,
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedScale(
              scale: hover ? 1.05 : 1,
              duration: _motion(context, 200),
              curve: Curves.easeOutCubic,
              child: _Artwork(app: app, video: v),
            ),
            if (!horizontal)
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0x9a060e17)],
                    stops: [.62, 1],
                  ),
                ),
              ),
            if (!horizontal &&
                (widget.progress || v.remark?.isNotEmpty == true))
              Positioned(
                bottom: 9,
                right: 8,
                left: 8,
                child: Align(
                  alignment: Alignment.bottomRight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: const Color(0xd008111e),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: 4,
                        horizontal: 7,
                      ),
                      child: Text(
                        widget.progress ? resumeTime : v.remark!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            if (!horizontal && widget.progress && v.durationMs > 0)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: ExcludeSemantics(
                  child: LinearProgressIndicator(
                    value: percent,
                    color: _accent,
                    backgroundColor: Colors.white24,
                    minHeight: 3,
                  ),
                ),
              ),
            if (badge != null && badge.isNotEmpty)
              Positioned(left: 6, top: 6, child: _Badge(badge)),
            if (hover && canResume)
              const Center(
                child: CircleAvatar(
                  radius: 19,
                  backgroundColor: Color(0xe3091521),
                  child: Icon(
                    Icons.play_arrow_rounded,
                    color: _accent,
                    size: 23,
                  ),
                ),
              ),
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                key: ValueKey('poster-${v.sourceId}-${v.videoId}'),
                onHover: (value) => setState(() => _hover = value),
                onFocusChange: (value) => setState(() => _focus = value),
                onTap: canResume ? widget.onResume : widget.onDetail,
              ),
            ),
          ],
        ),
      ),
    );
    Widget removeButton() => IconButton(
      tooltip: widget.progress ? '移除记录' : '取消收藏',
      onPressed: _remove,
      iconSize: 18,
      style: IconButton.styleFrom(
        minimumSize: const Size(34, 40),
        padding: const EdgeInsets.all(7),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: Icon(
        widget.progress ? Icons.delete_outline_rounded : Icons.favorite_rounded,
        color: widget.progress ? _secondary : _accent,
      ),
    );
    Widget caption(bool horizontal) => InkWell(
      key: ValueKey('caption-${v.sourceId}-${v.videoId}'),
      onTap: widget.onDetail,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.only(top: horizontal ? 1 : 10, bottom: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              v.title,
              maxLines: horizontal ? 2 : 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: widget.compact ? 14 : 16.0,
                fontWeight: FontWeight.w600,
                height: 1.3,
                color: hover ? _accent : _ink,
              ),
            ),
            const SizedBox(height: 5),
            Text(
              meta,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: widget.compact ? 12 : 13,
                color: _secondary,
              ),
            ),
          ],
        ),
      ),
    );
    return LayoutBuilder(
      builder: (context, bounds) {
        final w = bounds.maxWidth;
        if (widget.progress && w >= 222) {
          final pw = (w * .315).clamp(72.0, 104.0).toDouble();
          return AnimatedContainer(
            duration: _motion(context),
            curve: Curves.easeOut,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: hover ? _raised : _surface,
              border: Border.all(color: hover ? _glow : _line),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SizedBox(
                  width: pw,
                  height: pw * 1.36,
                  child: poster(small: true, horizontal: true),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      caption(true),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: InkWell(
                              onTap: canResume
                                  ? widget.onResume
                                  : widget.onDetail,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    if (v.suggestedNumber != null &&
                                        canResume) ...[
                                      const Icon(
                                        Icons.play_circle_fill_rounded,
                                        size: 17,
                                        color: _accent,
                                      ),
                                      const SizedBox(width: 5),
                                    ],
                                    Flexible(
                                      child: Text(
                                        resumeTime,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color:
                                              v.suggestedNumber != null &&
                                                  canResume
                                              ? _accent
                                              : null,
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    if (w > 266 &&
                                        !v.completed &&
                                        v.durationMs > 0)
                                      Flexible(
                                        child: Text(
                                          ' / ${_clock(v.durationMs)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.clip,
                                          style: const TextStyle(
                                            color: _secondary,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          if (removable) removeButton(),
                        ],
                      ),
                      if (v.durationMs > 0)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3, right: 5),
                          child: LinearProgressIndicator(
                            value: percent,
                            minHeight: 4,
                            color: _accent,
                            borderRadius: BorderRadius.circular(5),
                            backgroundColor: const Color(0xff334357),
                            semanticsLabel: '观看进度',
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: widget.progress ? .88 : .735,
              child: poster(small: widget.compact),
            ),
            Row(
              children: [
                Expanded(child: caption(false)),
                if (removable) removeButton(),
              ],
            ),
          ],
        );
      },
    );
  }
}
