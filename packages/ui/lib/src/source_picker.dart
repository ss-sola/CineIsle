part of 'shell.dart';

/// Present exact title matches as independent records. The user chooses an
/// edition explicitly; never transfer foreign episode IDs, timestamps or URLs.
class _SourcePicker extends StatefulWidget {
  const _SourcePicker({
    required this.app,
    required this.current,
    required this.initial,
    required this.number,
  });
  final CineIsleController app;
  final UiVideo current;
  final List<UiVideo> initial;
  final int? number;
  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  final _known = <(String, String), UiVideo>{};
  final _errors = <String>{};
  StreamSubscription<UiSearchGroup>? _query;
  bool _busy = false;
  int _generation = 0;
  List<UiSource> get _providers => widget.app.sources
      .where((s) => s.id != widget.current.sourceId && s.enabled)
      .toList();
  Set<String> get _automatic => {
    for (final s in _providers)
      if (s.autoSearch) s.id,
  };
  @override
  void initState() {
    super.initState();
    _merge(widget.initial);
    if (_known.isEmpty) _refresh();
  }

  void _merge(Iterable<UiVideo> choices) {
    final enabled = _providers.map((s) => s.id).toSet();
    final exact = _titleIdentity(widget.current.title);
    for (final video in choices) {
      if (!enabled.contains(video.sourceId) ||
          _titleIdentity(video.title) != exact)
        continue;
      _known[(video.sourceId, video.videoId)] = video;
    }
  }

  @override
  void dispose() {
    _generation++;
    unawaited(_query?.cancel());
    super.dispose();
  }

  void _refresh() {
    final eligible = _automatic;
    if (_busy || eligible.isEmpty) return;
    final ticket = ++_generation;
    _errors.clear();
    _busy = true;
    bool active() => mounted && _generation == ticket;
    void finish() {
      if (!active()) return;
      setState(() => _busy = false);
    }

    try {
      _query = widget.app
          .searchSubset(widget.current.title, eligible)
          .listen(
            (result) {
              if (!active() || !eligible.contains(result.sourceId)) return;
              setState(() {
                if (result.errorCode != null) {
                  _errors.add(result.sourceId);
                } else {
                  _known.removeWhere((k, v) => k.$1 == result.sourceId);
                  _merge(
                    result.items.where((v) => v.sourceId == result.sourceId),
                  );
                }
              });
            },
            onDone: finish,
            onError: (Object e) {
              if (active()) _errors.add('search');
              finish();
            },
            cancelOnError: true,
          );
    } catch (_) {
      _errors.add('search');
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final allowed = _providers.map((e) => e.id).toSet();
    final choices = _known.values
        .where((v) => allowed.contains(v.sourceId))
        .toList();
    final counts = <String, int>{};
    for (final v in choices) {
      counts[v.sourceId] = (counts[v.sourceId] ?? 0) + 1;
    }
    final index = <String, int>{};
    return Dialog(
      key: const Key('source-chooser'),
      insetPadding: EdgeInsets.fromLTRB(
        12,
        widget.app.captionWidth > 0 ? 52 : 16,
        12,
        16,
      ),
      backgroundColor: const Color(0xff101b2a),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: _line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 570),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '换片源',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('refresh-alternatives'),
                    tooltip: '重新查找同名作品',
                    onPressed: _busy || _automatic.isEmpty
                        ? null
                        : () {
                            setState(_refresh);
                          },
                    icon: const Icon(Icons.refresh_rounded),
                  ),
                  IconButton(
                    key: const Key('close-alternatives'),
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              Text(
                '${current.title} · ${_sourceName(widget.app, current.sourceId)}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                widget.number == null
                    ? '选择同名版本后，请核对剧集。'
                    : '尝试定位第 ${widget.number} 集。不同片源的进度分别保存。',
                style: const TextStyle(
                  fontSize: 13,
                  color: _secondary,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 12),
              if (_busy) ...[
                const LinearProgressIndicator(minHeight: 2),
                const SizedBox(height: 10),
              ],
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (choices.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: Text(
                            _busy
                                ? '正在查找其他片源…'
                                : _automatic.isEmpty
                                ? '其他片源需要单独搜索，请在首页选择片源。'
                                : _errors.isEmpty
                                ? '没有找到可播放的同名作品'
                                : '暂时未找到可用版本，请稍后重试',
                            style: const TextStyle(color: _secondary),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      for (final v in choices)
                        _option(
                          v,
                          counts[v.sourceId]! > 1
                              ? index.update(
                                  v.sourceId,
                                  (n) => n + 1,
                                  ifAbsent: () => 1,
                                )
                              : null,
                        ),
                      if (_errors.isNotEmpty && !_busy)
                        Text(
                          '有 ${_errors.length} 个片源暂时未返回结果',
                          style: const TextStyle(
                            color: _secondary,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _option(UiVideo v, int? variant) {
    final metadata = [
      if (v.year != null) '${v.year}',
      if (v.remark?.isNotEmpty == true) v.remark!,
      if (variant != null) '版本 $variant',
    ];
    final s = _sourceOf(widget.app, v.sourceId);
    final speed = widget.app.speedLabel(v.sourceId);
    return Padding(
      padding: const EdgeInsets.only(bottom: 9),
      child: Material(
        color: _surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: _line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('alternate-${v.sourceId}-${v.videoId}'),
          onTap: s?.enabled == true ? () => Navigator.of(context).pop(v) : null,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                if (s != null) ...[_Monogram(s), const SizedBox(width: 12)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _sourceName(widget.app, v.sourceId),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        metadata.isEmpty
                            ? s?.domain ?? v.title
                            : metadata.join(' · '),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: _secondary, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                if (speed != null && speed.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  _Badge(speed),
                ],
                const Icon(Icons.chevron_right_rounded, color: _secondary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
