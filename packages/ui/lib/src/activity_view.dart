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
                  '最近 200 条保存在本机，不记录片名、搜索词、网址或密钥。',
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
                    Text('${log.entries.length} 条', style: _settingHint),
                    const SizedBox(width: 4),
                    const Icon(Icons.chevron_right, color: _secondary),
                  ],
                ),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    settings: const RouteSettings(name: '/settings/logs'),
                    builder: (_) =>
                        _ActivityPage(log: log, captionWidth: app.captionWidth),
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
  const _ActivityPage({required this.log, required this.captionWidth});
  final double captionWidth;
  final ActivityLog log;
  @override
  State<_ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<_ActivityPage> {
  LogSection? _section;
  static String _describe(ActivityEntry e) {
    final code = e.reason;
    return code == null ? e.label : '${e.label} · ${_message(code)} ($code)';
  }

  Future<void> _copy(List<ActivityEntry> items) async {
    final text = items
        .map(
          (e) => '${e.timestamp}  [${e.kind.section.label}]  ${_describe(e)}',
        )
        .join('\n');
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) _notice(context, '已复制 ${items.length} 条日志');
    } catch (_) {
      if (mounted) _notice(context, '复制失败');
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
    widget.log.clear();
    setState(() => _section = null);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    key: const Key('activity-page'),
    backgroundColor: const Color(0xff0a111c),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: widget.log,
        builder: (context, _) {
          final rows = widget.log.entries
              .where((e) => _section == null || e.kind.section == _section)
              .toList();
          final topPad = widget.captionWidth;
          return Column(
            children: [
              Padding(
                padding: EdgeInsets.only(right: topPad),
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
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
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
                      onPressed: widget.log.entries.isEmpty ? null : _clear,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: _line),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 960),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                          child: Row(
                            children: [
                              for (final group in <LogSection?>[
                                null,
                                ...LogSection.values,
                              ])
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    key: ValueKey(
                                      'log-filter-${group?.name ?? "all"}',
                                    ),
                                    label: Text(group?.label ?? '全部'),
                                    selected: _section == group,
                                    showCheckmark: false,
                                    onSelected: (_) =>
                                        setState(() => _section = group),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
                          child: Text(
                            '${widget.log.enabled ? "正在记录" : "已停止记录"} · ${rows.length} 条 · 仅保存在本机',
                            style: _settingHint,
                          ),
                        ),
                        Expanded(
                          child: rows.isEmpty
                              ? const Center(
                                  child: Text('暂无日志', style: _settingHint),
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(
                                    18,
                                    0,
                                    18,
                                    24,
                                  ),
                                  itemCount: rows.length,
                                  separatorBuilder: (_, _) =>
                                      const Divider(height: 1, color: _line),
                                  itemBuilder: (context, i) {
                                    final e = rows[i];
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 13,
                                      ),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            '${e.kind.section.label} · ${e.timestamp}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: e.reason == null
                                                  ? _accent
                                                  : const Color(0xffffb479),
                                            ),
                                          ),
                                          const SizedBox(height: 5),
                                          Text(
                                            _describe(e),
                                            style: const TextStyle(
                                              fontSize: 14,
                                              height: 1.45,
                                              color: Colors.white,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                        ),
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
