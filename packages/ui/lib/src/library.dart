part of 'shell.dart';

enum _ProgressFilter { all, watching, finished, local }

class _Library extends StatefulWidget {
  const _Library({
    required this.app,
    required this.favorites,
    required this.compact,
    required this.onTab,
    required this.onSearch,
    required this.onDetail,
    required this.onResume,
  });
  final CineIsleController app;
  final bool favorites, compact;
  final ValueChanged<bool> onTab;
  final ValueChanged<UiVideo> onDetail, onResume;
  final VoidCallback onSearch;
  @override
  State<_Library> createState() => _LibraryState();
}

class _LibraryState extends State<_Library> {
  final _text = TextEditingController();
  final _focus = FocusNode();
  bool _expanded = false;
  _ProgressFilter _filter = _ProgressFilter.all;
  bool get _filtered =>
      _text.text.trim().isNotEmpty || _filter != _ProgressFilter.all;

  @override
  void didUpdateWidget(_Library old) {
    super.didUpdateWidget(old);
    if (old.favorites != widget.favorites) {
      _filter = _ProgressFilter.all;
      _text.clear();
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  void _reset() {
    _focus.unfocus();
    setState(() {
      _filter = _ProgressFilter.all;
      _text.clear();
    });
  }

  Future<void> _clear() async {
    _focus.unfocus();
    final confirmed = await _confirm(
      context,
      '清空观看历史',
      '将清除全部剧集的观看进度和续播索引。收藏、下载文件和测速结果会保留。',
      accept: '清空历史',
    );
    if (!mounted || !confirmed) return;
    final ok = await _guard(context, widget.app.clearHistory);
    if (ok && mounted) {
      _reset();
      _notice(context, '观看历史已清空');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final all = widget.favorites ? app.favorites : app.history;
    final q = _text.text.trim().toLowerCase();
    final items = all.where((v) {
      if (q.isNotEmpty &&
          ![
            v.title,
            v.episodeTitle ?? '',
            _sourceName(app, v.sourceId),
          ].any((s) => s.toLowerCase().contains(q)))
        return false;
      return switch (_filter) {
        _ProgressFilter.watching => !v.completed,
        _ProgressFilter.finished => v.completed,
        _ProgressFilter.local => app.hasOffline(v),
        _ProgressFilter.all => true,
      };
    }).toList();
    final options = <(_ProgressFilter, String)>[
      (_ProgressFilter.all, '全部'),
      (_ProgressFilter.watching, '未看完'),
      (_ProgressFilter.finished, '本集已看完'),
      if (all.any(app.hasOffline) || _filter == _ProgressFilter.local)
        (_ProgressFilter.local, '可离线'),
    ];
    final showField =
        all.isNotEmpty && (_expanded || all.length >= 8 || _filtered);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Heading(
          '资料库',
          first: true,
          end: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (all.isNotEmpty && all.length < 8)
                IconButton(
                  key: const Key('filter-library'),
                  tooltip: '查找记录',
                  onPressed: () {
                    if (_expanded) {
                      _reset();
                      setState(() => _expanded = false);
                    } else {
                      setState(() => _expanded = true);
                      _focus.requestFocus();
                    }
                  },
                  icon: Icon(
                    _expanded ? Icons.search_off_rounded : Icons.search_rounded,
                    size: 22,
                  ),
                ),
              if (app.canClearHistory && !widget.favorites && all.isNotEmpty)
                IconButton(
                  key: const Key('clear-history'),
                  tooltip: '清空观看历史',
                  onPressed: _clear,
                  icon: const Icon(Icons.delete_outline_rounded, size: 21),
                ),
            ],
          ),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            _Choice('观看历史', !widget.favorites, () => widget.onTab(false)),
            _Choice('我的收藏', widget.favorites, () => widget.onTab(true)),
          ],
        ),
        if (showField) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: TextField(
              controller: _text,
              focusNode: _focus,
              key: const Key('library-filter'),
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _focus.unfocus(),
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                hintText: widget.favorites ? '在收藏中查找片名、片源' : '在历史中查找片名、集数或片源',
                hintStyle: const TextStyle(fontSize: 14, color: _secondary),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
                filled: true,
                fillColor: _surface,
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: q.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空输入',
                        onPressed: () => setState(() => _text.clear()),
                        icon: const Icon(Icons.close_rounded),
                      ),
              ),
            ),
          ),
          if (!widget.favorites) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final (filter, label) in options)
                  _Choice(
                    label,
                    filter == _filter,
                    () => setState(() => _filter = filter),
                    controlKey: ValueKey('library-${filter.name}'),
                  ),
              ],
            ),
          ],
        ],
        const SizedBox(height: 18),
        if (items.isNotEmpty)
          _PosterGrid(
            app: app,
            videos: items,
            compact: widget.compact,
            progress: !widget.favorites,
            onDetail: widget.onDetail,
            onResume: widget.onResume,
            removable: true,
          )
        else if (all.isNotEmpty)
          _Empty(
            '没有符合条件的记录',
            hint: '这里仅查找本机资料库。',
            action: '清空筛选',
            onPressed: _reset,
            icon: Icons.search_off_rounded,
          )
        else
          _Empty(
            widget.favorites ? '还没有收藏的影片' : '还没有观看记录',
            icon: widget.favorites
                ? Icons.favorite_border_rounded
                : Icons.history_rounded,
            hint: widget.favorites
                ? '在作品详情页点收藏，就能在这里找到它。'
                : '开始播放后，可以从这里继续上次的进度。',
            action: '去搜索',
            onPressed: widget.onSearch,
          ),
      ],
    );
  }
}
