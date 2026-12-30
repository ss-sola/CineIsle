part of 'shell.dart';

class _DownloadSettings extends StatelessWidget {
  const _DownloadSettings({required this.app});
  final CineIsleController app;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const _SettingHeading(Icons.download_outlined, '下载设置'),
      _Block(
        child: Column(
          children: [
            const Row(
              children: [
                Expanded(child: Text('同时下载', style: _settingLabel)),
                Text(
                  '最多 3 集',
                  style: TextStyle(
                    color: _accent,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const Divider(height: 24, color: _line),
            SwitchListTile.adaptive(
              key: const Key('settings-wifi-downloads'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Wi-Fi 下自动续传', style: _settingLabel),
              subtitle: const Text(
                '恢复网络或重新打开应用时，继续未完成的下载。手动暂停的任务保持暂停。',
                style: _settingHint,
              ),
              value: app.autoResumeWifi,
              onChanged: app.setAutoResumeWifi,
            ),
          ],
        ),
      ),
    ],
  );
}

class _ActivitySettings extends StatelessWidget {
  const _ActivitySettings({required this.app});
  final CineIsleController app;
  ActivityLog get log => app.activityLog;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SettingHeading(Icons.receipt_long_outlined, '运行日志'),
        _Block(
          child: Column(
            children: [
              SwitchListTile.adaptive(
                key: const Key('settings-logging'),
                contentPadding: EdgeInsets.zero,
                value: log.enabled,
                onChanged: log.setEnabled,
                title: const Text('日志记录', style: _settingLabel),
                subtitle: const Text(
                  '记录请求状态、耗时、重试及异常位置。最近 500 条仅保存在本机，不记录片名、网址、搜索词或密钥。',
                  style: _settingHint,
                ),
              ),
              const Divider(height: 20, color: _line),
              ListTile(
                key: const Key('settings-view-logs'),
                contentPadding: EdgeInsets.zero,
                title: const Text('查看日志', style: _settingLabel),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${log.length} 条', style: _settingHint),
                    const SizedBox(width: 4),
                    const Icon(Icons.chevron_right, color: _secondary),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    settings: const RouteSettings(name: '/settings/logs'),
                    builder: (_) => _ActivityPage(app: app),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ActivityPage extends StatefulWidget {
  const _ActivityPage({required this.app});
  final CineIsleController app;
  @override
  State<_ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<_ActivityPage> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  ActivityLog get log => widget.app.activityLog;
  LogSection? _section;
  LogLevel? _level;
  int? _trace;
  String _query = '';
  bool _saving = false;
  @override
  void dispose() {
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _change(VoidCallback action) {
    setState(action);
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _related(int? id) => _change(() {
    _trace = id;
    _section = null;
    _level = null;
    _search.clear();
    _query = '';
  });

  Future<void> _copy(List<ActivityEntry> rows) async {
    try {
      await Clipboard.setData(ClipboardData(text: log.export(rows)));
      if (mounted) _notice(context, '已复制 ${rows.length} 条日志');
    } catch (_) {
      if (mounted) _notice(context, '复制失败');
    }
  }

  Future<void> _export(List<ActivityEntry> rows) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final ok = await widget.app.exportLog(log.export(rows));
      if (ok && mounted) _notice(context, '已导出 ${rows.length} 条日志');
    } catch (_) {
      if (mounted) _notice(context, '无法写入日志文件，请检查保存位置');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clear() async {
    if (!await _confirm(
          context,
          '清空日志',
          '删除本机全部运行日志？不影响观看记录、设置和下载。',
          accept: '清空',
        ) ||
        !mounted)
      return;
    log.clear();
    _related(null);
  }

  bool _matches(ActivityEntry e) {
    if (_section != null && _section != e.kind.section ||
        _level != null && e.level != _level ||
        _trace != null && e.traceId != _trace)
      return false;
    if (_query.isEmpty) return true;
    return e.text.toLowerCase().contains(_query) ||
        (e.reason != null && _message(e.reason!).contains(_query));
  }

  Widget _filters() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('log-search'),
                controller: _search,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (s) =>
                    _change(() => _query = s.trim().toLowerCase()),
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  hintText: '错误码、HTTP、片源',
                  hintStyle: const TextStyle(fontSize: 13, color: _secondary),
                  isDense: true,
                  filled: true,
                  fillColor: _surface,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空筛选内容',
                          icon: const Icon(Icons.close, size: 18),
                          onPressed: () {
                            _search.clear();
                            _change(() => _query = '');
                          },
                        ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            PopupMenuButton<int>(
              key: const Key('log-level'),
              tooltip: '按级别筛选',
              initialValue: _level?.index ?? -1,
              onSelected: (v) =>
                  _change(() => _level = v < 0 ? null : LogLevel.values[v]),
              itemBuilder: (ctx) => [
                const PopupMenuItem(value: -1, child: Text('全部级别')),
                for (final l in LogLevel.values.reversed)
                  PopupMenuItem(
                    key: Key('log-level-${l.name}'),
                    value: l.index,
                    child: Text(
                      l.label,
                      style: TextStyle(color: _levelColor(l)),
                    ),
                  ),
              ],
              child: Container(
                constraints: const BoxConstraints(minHeight: 44, maxWidth: 105),
                padding: const EdgeInsets.symmetric(horizontal: 9),
                decoration: BoxDecoration(
                  color: _raised,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        _level?.label ?? '全部级别',
                        style: TextStyle(
                          fontSize: 13,
                          color: _level == null
                              ? Colors.white
                              : _levelColor(_level!),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const Icon(Icons.expand_more, size: 18),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(14, 6, 14, 4),
        child: Row(
          children: [
            if (_trace != null)
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: InputChip(
                  key: const Key('log-trace-clear'),
                  label: Text('关联 #$_trace'),
                  onDeleted: () => _related(null),
                ),
              ),
            for (final group in <LogSection?>[null, ...LogSection.values])
              Padding(
                padding: const EdgeInsets.only(right: 7),
                child: ChoiceChip(
                  key: ValueKey('log-filter-${group?.name ?? "all"}'),
                  label: Text(group?.label ?? '全部'),
                  labelStyle: const TextStyle(fontSize: 13),
                  selected: _section == group,
                  showCheckmark: false,
                  onSelected: (_) => _change(() => _section = group),
                ),
              ),
          ],
        ),
      ),
    ],
  );

  Color _levelColor(LogLevel l) => switch (l) {
    LogLevel.debug => const Color(0xffaabbd2),
    LogLevel.info => _accent,
    LogLevel.warning => const Color(0xffffc48b),
    LogLevel.error => const Color(0xffff8a90),
  };

  Widget _entry(ActivityEntry e) {
    final color = _levelColor(e.level);
    return InkWell(
      onTap: () => _inspect(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 3,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  e.level.label,
                  style: TextStyle(
                    fontSize: 12,
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  e.timestamp.substring(11),
                  style: const TextStyle(
                    fontSize: 12,
                    color: _secondary,
                    fontFeatures: [ui.FontFeature.tabularFigures()],
                  ),
                ),
                Text(
                  e.kind.section.label,
                  style: const TextStyle(fontSize: 12, color: _secondary),
                ),
                if (e.traceId != null)
                  Text(
                    '#${e.traceId}',
                    style: const TextStyle(fontSize: 12, color: _secondary),
                  ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              e.label,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
            ),
            if (e.metrics.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  e.metrics,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    color: _secondary,
                  ),
                ),
              ),
            if (e.reason != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${e.reason} · ${_message(e.reason!)}',
                  style: TextStyle(fontSize: 13, height: 1.4, color: color),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _inspect(ActivityEntry e) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: _surface,
      constraints: const BoxConstraints(maxWidth: 740),
      builder: (ctx) => SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.label,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              SelectableText(
                log.export([e]),
                style: const TextStyle(fontSize: 13, height: 1.6),
              ),
              if (e.reason != null)
                Text(_message(e.reason!), style: _settingHint),
              const SizedBox(height: 14),
              Wrap(
                spacing: 12,
                children: [
                  if (e.traceId != null)
                    FilledButton.tonal(
                      key: const Key('log-related'),
                      onPressed: () => Navigator.pop(ctx, 'related'),
                      child: Text('查看关联 #${e.traceId}'),
                    ),
                  TextButton.icon(
                    key: const Key('log-copy-one'),
                    onPressed: () => Navigator.pop(ctx, 'copy'),
                    icon: const Icon(Icons.copy_outlined, size: 17),
                    label: const Text('复制此条'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'related') _related(e.traceId);
    if (action == 'copy') await _copy([e]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    key: const Key('activity-page'),
    backgroundColor: const Color(0xff0a111c),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: log,
        builder: (context, _) {
          final rows = log.entries.where(_matches).toList();
          final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
          return Column(
            children: [
              Padding(
                padding: EdgeInsets.only(right: widget.app.captionWidth),
                child: Row(
                  children: [
                    IconButton(
                      key: const Key('activity-back'),
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.arrow_back),
                    ),
                    const Expanded(
                      child: Text(
                        '运行日志',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    if (widget.app.canExportLog)
                      IconButton(
                        key: const Key('activity-export'),
                        tooltip: '导出当前日志',
                        onPressed: rows.isEmpty || _saving
                            ? null
                            : () => _export(rows),
                        icon: const Icon(Icons.save_alt_rounded, size: 21),
                      ),
                    IconButton(
                      key: const Key('activity-copy'),
                      tooltip: '复制当前日志',
                      onPressed: rows.isEmpty ? null : () => _copy(rows),
                      icon: const Icon(Icons.copy_outlined, size: 20),
                    ),
                    IconButton(
                      key: const Key('activity-clear'),
                      tooltip: '清空日志',
                      onPressed: log.entries.isEmpty ? null : _clear,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: _line),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1000),
                    child: CustomScrollView(
                      controller: _scroll,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      slivers: [
                        SliverToBoxAdapter(child: _filters()),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(17, 2, 17, 9),
                            child: Text(
                              '${log.enabled ? "记录中" : "已停止记录"} · ${rows.length} 条 · ${log.environment}',
                              maxLines: keyboard ? 1 : 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: _secondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        if (rows.isEmpty)
                          SliverFillRemaining(
                            hasScrollBody: false,
                            child: Center(
                              child: Text(
                                log.length == 0 ? '暂无日志' : '没有符合条件的日志',
                                style: _settingHint,
                              ),
                            ),
                          )
                        else
                          SliverList.separated(
                            itemCount: rows.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 1, color: _line),
                            itemBuilder: (_, i) => _entry(rows[i]),
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: 20)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}
