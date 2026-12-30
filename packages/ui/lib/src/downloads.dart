part of 'shell.dart';

/// Reused from the detail screen and the player's download shortcut.
/// Returns true only after the host accepts the selected batch.
Future<bool> showDownloadPicker(
  BuildContext context, {
  required CineIsleController controller,
  required UiVideo video,
  required VideoDetail detail,
  required PlayLine line,
  required String episodeId,
}) async {
  final source = _sourceOf(controller, video.sourceId);
  if (source?.enabled != true ||
      source?.allowsDownload != true ||
      line.episodes.isEmpty)
    return false;
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: const BoxConstraints(maxWidth: 670),
    backgroundColor: _surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (_) => _Picker(
      app: controller,
      video: video,
      detail: detail,
      line: line,
      episodeId: episodeId,
    ),
  );
  return result == true;
}

class _Picker extends StatefulWidget {
  const _Picker({
    required this.app,
    required this.video,
    required this.detail,
    required this.line,
    required this.episodeId,
  });
  final CineIsleController app;
  final UiVideo video;
  final VideoDetail detail;
  final PlayLine line;
  final String episodeId;
  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _picked = <String>{};
  bool _busy = false;

  Set<String> get _unavailable => widget.app.downloads
      .where(
        (d) =>
            widget.video.sameVideo(d.video) &&
            d.video.lineId == widget.line.id &&
            d.video.episodeId != null,
      )
      .map((d) => d.video.episodeId!)
      .toSet();

  @override
  void initState() {
    super.initState();
    if (!_unavailable.contains(widget.episodeId)) _picked.add(widget.episodeId);
  }

  Future<void> _add() async {
    if (_busy) return;
    final queued = _unavailable;
    final list = widget.line.episodes
        .where((e) => _picked.contains(e.id) && !queued.contains(e.id))
        .toList();
    final s = _sourceOf(widget.app, widget.video.sourceId);
    if (s?.enabled != true || s?.allowsDownload != true || list.isEmpty) return;
    setState(() => _busy = true);
    final ok = await _guard(
      context,
      () => widget.app.enqueue(widget.video, widget.detail, widget.line, list),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (ok) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.sizeOf(context).height;
    return ListenableBuilder(
      listenable: widget.app,
      builder: (context, _) {
        final episodes = widget.line.episodes;
        final unavailable = _unavailable;
        final available = episodes
            .where((e) => !unavailable.contains(e.id))
            .map((e) => e.id)
            .toSet();
        final count = _picked.intersection(available).length;
        final all = count == available.length;
        final source = _sourceOf(widget.app, widget.video.sourceId);
        final canQueue =
            source?.enabled == true && source?.allowsDownload == true;
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: (h * .80).clamp(240.0, 620.0).toDouble(),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '选择下载集数',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: _busy
                            ? null
                            : () => Navigator.of(context).pop(false),
                        icon: const Icon(Icons.close),
                        tooltip: '关闭',
                      ),
                    ],
                  ),
                  if (h >= 420)
                    Text(
                      '${widget.detail.title} · ${_sourceName(widget.app, widget.video.sourceId)} · 线路 ${widget.detail.lines.indexOf(widget.line) + 1}',
                      style: const TextStyle(color: _secondary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          !canQueue
                              ? '当前片源暂不可下载'
                              : available.isEmpty
                              ? '全部剧集已加入队列'
                              : '已选 $count 集',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      TextButton(
                        key: const Key('select-all'),
                        onPressed: _busy || !canQueue || available.isEmpty
                            ? null
                            : () => setState(() {
                                if (all) {
                                  _picked.clear();
                                } else {
                                  _picked.addAll(available);
                                }
                              }),
                        child: Text(all ? '取消全选' : '全选'),
                      ),
                    ],
                  ),
                  Flexible(
                    child: GridView.builder(
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      gridDelegate:
                          const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 94,
                            mainAxisExtent: 50,
                            crossAxisSpacing: 8,
                            mainAxisSpacing: 8,
                          ),
                      itemCount: episodes.length,
                      itemBuilder: (context, i) {
                        final episode = episodes[i], id = episode.id;
                        final free = available.contains(id);
                        final picked = free && _picked.contains(id);
                        return Semantics(
                          selected: picked,
                          child: FilledButton(
                            key: ValueKey('pick-$id'),
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                              ),
                              foregroundColor: picked ? _darkInk : _ink,
                              backgroundColor: picked ? _accent : _raised,
                            ),
                            onPressed: !free || !canQueue || _busy
                                ? null
                                : () => setState(() {
                                    if (!_picked.add(id)) _picked.remove(id);
                                  }),
                            child: Text(
                              episode.title,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              style: const TextStyle(fontSize: 13),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  if (h >= 420 &&
                      available.isNotEmpty &&
                      MediaQuery.textScalerOf(context).scale(12) < 17)
                    const Padding(
                      padding: EdgeInsets.only(top: 12, bottom: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.bolt_rounded, size: 15, color: _accent),
                          SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              '最多 4 路并发 · 播放时优先保障观看',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12, color: _secondary),
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    const SizedBox(height: 10),
                  FilledButton.icon(
                    key: const Key('enqueue'),
                    icon: const Icon(Icons.file_download_outlined),
                    onPressed: count == 0 || _busy || !canQueue ? null : _add,
                    style: FilledButton.styleFrom(
                      textStyle: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    label: Text(_busy ? '正在加入…' : '加入下载队列 · $count 集'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Downloads extends StatefulWidget {
  const _Downloads({
    required this.app,
    required this.finished,
    required this.onTab,
    required this.onSearch,
  });
  final CineIsleController app;
  final bool finished;
  final ValueChanged<bool> onTab;
  final VoidCallback onSearch;

  @override
  State<_Downloads> createState() => _DownloadsState();
}

class _DownloadsState extends State<_Downloads> {
  CineIsleController get app => widget.app;
  bool get finished => widget.finished;
  static const _pageSize = 36;
  int _limit = _pageSize;
  final _query = TextEditingController();
  bool _acting = false;

  @override
  void didUpdateWidget(_Downloads old) {
    super.didUpdateWidget(old);
    if (old.finished != finished) {
      _limit = _pageSize;
      _query.clear();
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _all(UiQueueAction action) async {
    if (_acting || app.changingQueue) return;
    setState(() => _acting = true);
    int count = 0;
    final ok = await _guard(context, () async {
      count = await app.changeQueue(action);
    });
    if (!mounted) return;
    setState(() => _acting = false);
    if (ok) {
      final verb = switch (action) {
        UiQueueAction.pauseAll => '已暂停',
        UiQueueAction.resumePaused => '已继续',
        UiQueueAction.retryFailed => '已重新排队',
      };
      _notice(context, '$verb $count 个任务');
    }
  }

  Widget _summary(List<UiDownload> jobs) {
    final active = jobs
        .where(
          (j) =>
              j.waitingForWifi ||
              const {
                UiDownloadState.downloading,
                UiDownloadState.resolving,
                UiDownloadState.queued,
              }.contains(j.state),
        )
        .length;
    bool enabled(UiDownload j) =>
        _sourceOf(app, j.video.sourceId)?.enabled == true &&
        app.canDownload(j.video);
    final paused = jobs
        .where((j) => j.state == UiDownloadState.paused && enabled(j))
        .length;
    final failed = jobs
        .where((j) => j.state == UiDownloadState.failed && enabled(j))
        .length;
    final running = jobs
        .where(
          (job) =>
              job.state == UiDownloadState.downloading ||
              job.state == UiDownloadState.resolving,
        )
        .length;
    final queued = jobs
        .where((job) => job.state == UiDownloadState.queued)
        .length;
    final size = jobs.fold<int>(0, (bytes, j) => bytes + j.bytes);
    final progress = jobs
        .where((j) => j.state == UiDownloadState.downloading)
        .fold<int>(0, (a, j) => a + j.bytesPerSecond);
    Widget button(UiQueueAction action, String title, IconData icon) =>
        TextButton.icon(
          key: ValueKey('queue-${action.name}'),
          onPressed: _acting || app.changingQueue ? null : () => _all(action),
          style: TextButton.styleFrom(
            minimumSize: const Size(58, 40),
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          icon: Icon(icon, size: 17),
          label: Text(title),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (!finished && running + queued > 0)
            Text(
              '同时下载 $running/3${queued > 0 ? " · 排队 $queued" : ""}',
              style: const TextStyle(fontSize: 13, color: _secondary),
            ),
          if (size > 0)
            Text(
              finished ? '占用 ${_bytes(size)}' : '已下载 ${_bytes(size)}',
              style: const TextStyle(fontSize: 13, color: _secondary),
            ),
          if (progress > 0)
            Text(
              '${_bytes(progress)}/s',
              style: const TextStyle(fontSize: 13, color: _accent),
            ),
          if (active > 0)
            button(UiQueueAction.pauseAll, '全部暂停', Icons.pause_rounded),
          if (paused > 0)
            button(
              UiQueueAction.resumePaused,
              '继续已暂停 ($paused)',
              Icons.play_arrow_rounded,
            ),
          if (failed > 0)
            button(
              UiQueueAction.retryFailed,
              '重试失败 ($failed)',
              Icons.refresh_rounded,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = app.downloads;
    final done = current
        .where((d) => d.state == UiDownloadState.completed)
        .toList();
    final ongoing = current
        .where((d) => d.state != UiDownloadState.completed)
        .toList();
    final tab = finished ? done : ongoing;
    final keyword = _query.text.trim().toLowerCase();
    final jobs = keyword.isEmpty
        ? tab
        : tab
              .where(
                (d) => [
                  d.video.title,
                  d.video.episodeTitle ?? '',
                  _sourceName(app, d.video.sourceId),
                ].any((v) => v.toLowerCase().contains(keyword)),
              )
              .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Heading('下载', first: true),
        LayoutBuilder(
          builder: (context, constraints) {
            final tabs = Wrap(
              spacing: 8,
              children: [
                _Choice(
                  '进行中 ${ongoing.length}',
                  !finished,
                  () => widget.onTab(false),
                  controlKey: const Key('queue-active'),
                ),
                _Choice(
                  '已完成 ${done.length}',
                  finished,
                  () => widget.onTab(true),
                  controlKey: const Key('queue-complete'),
                ),
              ],
            );
            if (app.downloadPath == null) return tabs;
            final path = _DirectoryLine(
              title: '保存位置',
              path: app.downloadPath!,
              pathKey: const Key('download-location'),
            );
            if (constraints.maxWidth < 765 ||
                MediaQuery.textScalerOf(context).scale(14) > 19) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [tabs, const SizedBox(height: 12), path],
              );
            }
            return Row(
              children: [
                tabs,
                const Spacer(),
                SizedBox(
                  width: (constraints.maxWidth * .48).clamp(345.0, 530.0),
                  child: path,
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        if (app.ignoredDownloads > 0)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              '已跳过 ${app.ignoredDownloads} 条无法读取的任务记录，其他任务仍可使用。',
              style: const TextStyle(color: Color(0xffffbd8b)),
            ),
          ),
        if (app.supportsQueueControls && tab.isNotEmpty) _summary(tab),
        if (tab.length > 6 || _query.text.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: TextField(
              key: const Key('download-filter'),
              controller: _query,
              onChanged: (_) => setState(() => _limit = _pageSize),
              decoration: InputDecoration(
                hintText: '按片名、集数或片源查找任务',
                prefixIcon: const Icon(Icons.search_rounded),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: '清空筛选',
                        onPressed: () => setState(() {
                          _query.clear();
                          _limit = _pageSize;
                        }),
                        icon: const Icon(Icons.close_rounded),
                      ),
                filled: true,
                fillColor: _surface,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
        if (jobs.isEmpty && keyword.isNotEmpty)
          _Empty(
            '没有匹配的任务',
            hint: '试试其他片名或集数',
            action: '清空筛选',
            onPressed: () => setState(() => _query.clear()),
          )
        else if (jobs.isEmpty)
          _Empty(
            finished ? '还没有已完成的下载' : '暂无下载任务',
            icon: finished
                ? Icons.download_done_rounded
                : Icons.file_download_outlined,
            hint: finished ? '下载完成后，可从这里离线播放。' : '在详情页或播放器点下载，选择要离线保存的剧集。',
            action: '去搜索',
            onPressed: widget.onSearch,
          ),
        for (final job in jobs.take(_limit))
          Padding(
            key: ValueKey(job.id),
            padding: const EdgeInsets.only(bottom: 12),
            child: _Job(app: app, job: job),
          ),
        if (jobs.length > _limit)
          Center(
            child: TextButton(
              key: const Key('more-downloads'),
              onPressed: () => setState(() => _limit += _pageSize),
              child: Text('继续显示 · 还有 ${jobs.length - _limit} 项'),
            ),
          ),
      ],
    );
  }
}

String _remaining(int s) {
  if (s < 60) return '约 $s 秒';
  if (s < 3600) return '约 ${(s / 60).ceil()} 分钟';
  return '约 ${s ~/ 3600} 小时 ${(s % 3600) ~/ 60} 分钟';
}

String _bytes(int value) {
  if (value < 1024) return '$value B';
  if (value < 1024 * 1024)
    return '${(value / 1024).toStringAsFixed(1)}\u00a0KB';
  if (value < 1024 * 1024 * 1024)
    return '${(value / (1024 * 1024)).toStringAsFixed(1)}\u00a0MB';
  return '${(value / (1024 * 1024 * 1024)).toStringAsFixed(1)}\u00a0GB';
}

class _Job extends StatefulWidget {
  const _Job({required this.app, required this.job});
  final CineIsleController app;
  final UiDownload job;
  @override
  State<_Job> createState() => _JobState();
}

class _JobState extends State<_Job> {
  bool _busy = false;
  Future<void> _action(UiDownloadAction action) async {
    if (_busy) return;
    final job = widget.job;
    if (action == UiDownloadAction.remove) {
      final remove = await _confirm(
        context,
        '移除下载',
        job.state == UiDownloadState.completed
            ? '移除此下载并删除本地文件？'
            : '移除此任务并清除已下载部分？',
      );
      if (!remove || !mounted) return;
    }
    setState(() => _busy = true);
    await _guard(
      context,
      () => widget.app.downloadAction(context, job, action),
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final job = widget.job;
    final v = job.video;
    final total = job.totalBytes ?? 0;
    final ratio = total > 0
        ? (job.bytes / total).clamp(0.0, 1.0).toDouble()
        : job.partCount > 0
        ? (job.partsDone / job.partCount).clamp(0.0, 1.0).toDouble()
        : null;
    final done = job.state == UiDownloadState.completed;
    final (text, label, action) = switch (job.state) {
      UiDownloadState.queued => ('排队中', '暂停', UiDownloadAction.pause),
      UiDownloadState.resolving => ('正在解析', '暂停', UiDownloadAction.pause),
      UiDownloadState.downloading => (
        job.joining ? '合并校验中' : '下载中',
        '暂停',
        UiDownloadAction.pause,
      ),
      UiDownloadState.paused => (
        job.waitingForWifi ? '等待 Wi-Fi' : '已暂停',
        '继续',
        UiDownloadAction.resume,
      ),
      UiDownloadState.completed
          when job.storedOnly && job.errorCode == 'OFFLINE_ENCRYPTED_ONLY' =>
        ('已保存', _busy ? '校验中' : '校验文件', UiDownloadAction.verify),
      UiDownloadState.completed when job.storedOnly => (
        '已保存',
        '更新授权',
        UiDownloadAction.resume,
      ),
      UiDownloadState.completed => ('已完成', '播放', UiDownloadAction.play),
      UiDownloadState.failed => ('下载失败', '重试', UiDownloadAction.resume),
    };
    final enabled = _sourceOf(widget.app, v.sourceId)?.enabled == true;
    final disabled =
        (!done || job.storedOnly && action != UiDownloadAction.verify) &&
        (!enabled || !widget.app.canDownload(v));
    String licenseLabel(DateTime date) {
      final local = date.toLocal();
      String digits(int n) => n.toString().padLeft(2, '0');
      if (!date.isAfter(DateTime.now())) return '授权已到期，需联网更新';
      return '有效至 ${local.year}-${digits(local.month)}-${digits(local.day)} ${digits(local.hour)}:${digits(local.minute)}';
    }

    final caption = [
      _sourceName(widget.app, v.sourceId),
      if (job.storedOnly)
        '密文已保存 · 离线播放未验证'
      else if (job.encrypted)
        done ? '加密离线 · 仅限本机' : '加密分片',
      if (done && job.offlineUntil != null) licenseLabel(job.offlineUntil!),
      if (job.quality?.isNotEmpty == true) job.quality,
      if (!done && job.partCount > 0) '分片 ${job.partsDone}/${job.partCount}',
      if (job.state == UiDownloadState.downloading && job.workers > 1)
        '${job.workers} 路并发',
      if (!done && job.bytesPerSecond > 0) '${_bytes(job.bytesPerSecond)}/s',
      if (!done && job.secondsLeft != null) _remaining(job.secondsLeft!),
      if (ratio != null && !done) '${(ratio * 100).floor()}%',
      if (job.bytes > 0 || total > 0)
        '${_bytes(job.bytes)}${total > 0 && !done ? ' / ${_bytes(total)}' : ''}',
    ].join(' · ');
    final statusColor = disabled || job.state == UiDownloadState.failed
        ? const Color(0xffffbd8b)
        : job.state == UiDownloadState.paused ||
              job.state == UiDownloadState.queued
        ? _secondary
        : _accent;
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          [v.title, if (v.episodeTitle != null) v.episodeTitle].join(' · '),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              disabled ? (enabled ? '当前片源不可下载' : '片源已停用') : text,
              style: TextStyle(
                fontSize: 13,
                color: statusColor,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              caption,
              style: const TextStyle(fontSize: 13, color: _secondary),
            ),
          ],
        ),
        if (job.storedOnly)
          Text(
            _message(job.errorCode!),
            style: const TextStyle(color: Color(0xffffc48b)),
          )
        else if (job.state == UiDownloadState.failed && job.errorCode != null)
          Text(
            job.errorCode == 'PROTECTED_MEDIA' && job.partsDone > 0
                ? '上次清单含受保护内容。已保留分片，点「重试」重新核对本集清单。'
                : _message(job.errorCode!),
            style: const TextStyle(color: Color(0xffffc48b)),
          ),
        if (!done) ...[
          const SizedBox(height: 9),
          LinearProgressIndicator(
            minHeight: 5,
            borderRadius: BorderRadius.circular(6),
            color: statusColor,
            backgroundColor: _raised,
            value:
                ratio ??
                (job.state == UiDownloadState.downloading && enabled
                    ? null
                    : 0.0),
            semanticsLabel: '下载进度',
          ),
        ],
      ],
    );
    final actions = Wrap(
      spacing: 6,
      alignment: WrapAlignment.end,
      children: [
        if (!disabled && !done && job.state != UiDownloadState.failed)
          FilledButton.icon(
            key: ValueKey('download-${job.id}-stream'),
            icon: const Icon(Icons.play_arrow_rounded, size: 20),
            label: Text(job.state == UiDownloadState.paused ? '继续并播放' : '边下边播'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 40),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: _busy || widget.app.changingQueue
                ? null
                : () => _action(UiDownloadAction.stream),
          ),
        if (job.storedOnly && action != UiDownloadAction.verify)
          IconButton(
            tooltip: '校验文件',
            key: ValueKey('download-${job.id}-verify'),
            icon: const Icon(Icons.fact_check_outlined),
            onPressed: _busy || widget.app.changingQueue
                ? null
                : () => _action(UiDownloadAction.verify),
          ),
        OutlinedButton.icon(
          icon: Icon(switch (action) {
            UiDownloadAction.verify => Icons.fact_check_outlined,
            UiDownloadAction.pause => Icons.pause_rounded,
            UiDownloadAction.play => Icons.play_arrow_rounded,
            _ => Icons.refresh_rounded,
          }, size: 19),
          key: ValueKey('download-${job.id}-${action.name}'),
          onPressed: _busy || disabled || widget.app.changingQueue && !done
              ? null
              : () => _action(action),
          label: Text(label),
        ),
        IconButton(
          tooltip: '移除下载',
          onPressed: _busy || widget.app.changingQueue
              ? null
              : () => _action(UiDownloadAction.remove),
          icon: const Icon(Icons.delete_outline),
        ),
      ],
    );
    return _Block(
      child: MediaQuery.sizeOf(context).width <= 620
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [info, const SizedBox(height: 12), actions],
            )
          : Row(
              children: [
                Expanded(child: info),
                const SizedBox(width: 18),
                actions,
              ],
            ),
    );
  }
}
