part of 'shell.dart';

const _settingLabel = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
const _settingHint = TextStyle(color: _secondary, fontSize: 13, height: 1.55);

class _SettingsPage extends StatelessWidget {
  const _SettingsPage({required this.app});
  final CineIsleController app;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: const Key('settings-page'),
          body: SafeArea(
            child: Column(
              children: [
                Stack(
                  children: [
                    if (app.captionWidth > 0)
                      Positioned.fill(
                        child: app.dragRegion(
                          const SizedBox.expand(
                            key: Key('settings-drag-region'),
                          ),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.only(
                        left: MediaQuery.sizeOf(context).width > 800 ? 30 : 4,
                        right: app.captionWidth,
                      ),
                      child: SizedBox(
                        height: 56,
                        child: Row(
                          children: [
                            IconButton(
                              key: const Key('settings-back'),
                              tooltip: '返回',
                              onPressed: () => Navigator.of(context).maybePop(),
                              icon: const Icon(Icons.arrow_back_rounded),
                            ),
                            const SizedBox(width: 6),
                            const Expanded(
                              child: Text(
                                '设置',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 21,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
                const Divider(height: 1, color: _line),
                Expanded(
                  child: ListenableBuilder(
                    listenable: app,
                    builder: (context, _) => LayoutBuilder(
                      builder: (context, bounds) {
                        final showPaths =
                            app.downloadPath != null || app.pluginPath != null;
                        final hasSide = app.supportsLocalProxy || showPaths;
                        final wide =
                            hasSide &&
                            bounds.maxWidth >= 930 &&
                            MediaQuery.textScalerOf(context).scale(15) <= 19;
                        final side = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (app.supportsLocalProxy)
                              _NetworkSettings(app: app),
                            if (app.supportsLocalProxy && showPaths)
                              const SizedBox(height: 22),
                            if (showPaths) ...[
                              const _SettingHeading(
                                Icons.folder_open_rounded,
                                '本机目录',
                              ),
                              _Block(
                                child: Column(
                                  children: [
                                    if (app.downloadPath != null)
                                      _DirectoryLine(
                                        title: '下载目录',
                                        path: app.downloadPath!,
                                        pathKey: const Key(
                                          'settings-download-location',
                                        ),
                                      ),
                                    if (app.downloadPath != null &&
                                        app.pluginPath != null)
                                      const Divider(height: 28, color: _line),
                                    if (app.pluginPath != null)
                                      _DirectoryLine(
                                        title: '插件目录',
                                        path: app.pluginPath!,
                                        pathKey: const Key(
                                          'settings-plugin-location',
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        );
                        final playback = Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _PlaybackSettings(app: app),
                            const SizedBox(height: 22),
                            _DownloadSettings(app: app),
                            const SizedBox(height: 22),
                            _ActivitySettings(app: app),
                            if (app.updateSettings case final updates?) ...[
                              const SizedBox(height: 22),
                              const _SettingHeading(
                                Icons.system_update_alt,
                                '应用更新',
                              ),
                              _Block(child: updates),
                            ],
                          ],
                        );
                        return ListView(
                          key: const PageStorageKey('settings-list'),
                          padding: EdgeInsets.fromLTRB(
                            wide ? 40 : 16,
                            wide ? 36 : 18,
                            wide ? 40 : 16,
                            40,
                          ),
                          children: [
                            Center(
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: wide ? 1030 : 620,
                                ),
                                child: wide
                                    ? Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(flex: 6, child: playback),
                                          const SizedBox(width: 28),
                                          Expanded(flex: 5, child: side),
                                        ],
                                      )
                                    : Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          playback,
                                          if (hasSide) ...[
                                            const SizedBox(height: 22),
                                            side,
                                          ],
                                        ],
                                      ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingHeading extends StatelessWidget {
  const _SettingHeading(this.icon, this.title, {this.action});
  final IconData icon;
  final String title;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 9),
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        children: [
          Icon(icon, size: 22, color: _accent),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ),
          if (action != null) action!,
        ],
      ),
    ),
  );
}

class _SettingsChoices extends StatelessWidget {
  const _SettingsChoices({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      const gap = 8.0;
      final minWidth = MediaQuery.textScalerOf(context).scale(14) * 3.4 + 28;
      final available = ((box.maxWidth + gap) / (minWidth + gap)).floor();
      final columns = [6, 3, 2, 1].firstWhere(
        (count) =>
            count <= children.length && (count == 1 || count <= available),
      );
      final width = (box.maxWidth - (columns - 1) * gap) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final child in children) SizedBox(width: width, child: child),
        ],
      );
    },
  );
}

class _PlaybackSettings extends StatelessWidget {
  const _PlaybackSettings({required this.app});
  final CineIsleController app;

  Future<void> _restore(BuildContext context) async {
    if (!await _confirm(
          context,
          '恢复默认播放设置',
          '将开启自动连播、耳机断开时暂停和自动跳过插播广告，恢复 1 倍速和 100% 音量，并取消静音。网络设置保持不变。',
          accept: '恢复默认',
        ) ||
        !context.mounted)
      return;
    app.updatePlaybackPreferences(const PlaybackPreferences());
    _notice(context, '已恢复默认播放设置');
  }

  @override
  Widget build(BuildContext context) {
    final prefs = app.playbackPreferences;
    final change = app.updatePlaybackPreferences;
    final percent = '${(prefs.output * 100).round()}%';
    final sizes = PlaybackPreferences.rates;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SettingHeading(
          Icons.play_circle_outline_rounded,
          '播放偏好',
          action: TextButton(
            key: const Key('settings-restore-playback'),
            onPressed: () => _restore(context),
            child: const Text('恢复默认'),
          ),
        ),
        _Block(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile.adaptive(
                key: const Key('settings-auto-next'),
                contentPadding: EdgeInsets.zero,
                value: prefs.autoNext,
                onChanged: (value) => change(prefs.copyWith(autoNext: value)),
                title: const Text('自动连播', style: _settingLabel),
                subtitle: const Text('本集结束后倒计时 5 秒，可取消。', style: _settingHint),
              ),
              const Divider(height: 18, color: _line),
              SwitchListTile.adaptive(
                key: const Key('settings-headphone-pause'),
                contentPadding: EdgeInsets.zero,
                value: prefs.pauseOnHeadphoneLoss,
                onChanged: (value) =>
                    change(prefs.copyWith(pauseOnHeadphoneLoss: value)),
                title: const Text('耳机断开时暂停', style: _settingLabel),
                subtitle: const Text(
                  '拔出有线耳机或断开蓝牙耳机后暂停，重新连接后手动继续。',
                  style: _settingHint,
                ),
              ),
              const Divider(height: 18, color: _line),
              SwitchListTile.adaptive(
                key: const Key('settings-skip-ads'),
                contentPadding: EdgeInsets.zero,
                value: prefs.skipAds,
                onChanged: (value) => change(prefs.copyWith(skipAds: value)),
                title: const Text('自动跳过插播广告', style: _settingLabel),
                subtitle: const Text(
                  '适用于能识别插播分片的点播视频。下次播放或新建下载时生效。',
                  style: _settingHint,
                ),
              ),
              const Divider(height: 32, color: _line),
              const Text('播放倍速', style: _settingLabel),
              const SizedBox(height: 12),
              _SettingsChoices(
                children: [
                  for (final value in sizes)
                    _Choice(
                      '${value == value.round() ? value.round() : value}×',
                      prefs.rate == value,
                      () => change(prefs.copyWith(rate: value)),
                      controlKey: Key('settings-rate-$value'),
                    ),
                ],
              ),
              const Divider(height: 32, color: _line),
              Row(
                children: [
                  const Expanded(child: Text('播放音量', style: _settingLabel)),
                  Text(
                    percent,
                    key: const Key('settings-volume-label'),
                    style: _settingLabel.copyWith(color: _accent),
                  ),
                ],
              ),
              Slider(
                key: const Key('settings-volume'),
                value: prefs.output,
                label: percent,
                onChanged: (value) =>
                    change(prefs.withVolume((value * 100).round() / 100)),
              ),
              SwitchListTile.adaptive(
                key: const Key('settings-mute'),
                contentPadding: EdgeInsets.zero,
                title: const Text('静音', style: _settingLabel),
                value: prefs.muted,
                onChanged: (value) => change(prefs.copyWith(muted: value)),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          app.isDemo ? '演示模式下的更改仅在本次运行有效。' : '更改自动保存在本机，与播放器同步。',
          style: _settingHint,
        ),
      ],
    );
  }
}

class _NetworkSettings extends StatefulWidget {
  const _NetworkSettings({required this.app});
  final CineIsleController app;
  @override
  State<_NetworkSettings> createState() => _NetworkSettingsState();
}

class _NetworkSettingsState extends State<_NetworkSettings> {
  bool _busy = false;
  Future<void> _change(Future<void> Function() save) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _guard(context, save);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _SettingHeading(Icons.wifi_rounded, '网络与测速'),
        _Block(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('同时测速数量', style: _settingLabel),
              const SizedBox(height: 6),
              const Text('片源和线路测速共用。网络较慢时建议选 2 项。', style: _settingHint),
              const SizedBox(height: 10),
              _SettingsChoices(
                children: [
                  for (final limit in CineIsleController.probeLimits)
                    _Choice(
                      '$limit 项',
                      app.probeParallelism == limit,
                      () => app.setProbeParallelism(limit),
                      controlKey: Key('settings-parallel-$limit'),
                    ),
                ],
              ),
              const Divider(height: 26, color: _line),
              SwitchListTile.adaptive(
                key: const Key('builtin-proxy'),
                value: app.proxyEnabled,
                contentPadding: EdgeInsets.zero,
                title: const Text('使用本机 HTTP 代理', style: _settingLabel),
                onChanged: _busy
                    ? null
                    : (value) => _change(() => app.setProxyEnabled(value)),
              ),
              Text(
                '${app.proxyDetected ? '已自动识别代理。' : ''}仅用于网站片源的公开页面、视频和封面。开启前请确认本机 127.0.0.1:7897 可用。',
                style: _settingHint,
              ),
              if (app.canRestoreProxyDetection)
                TextButton(
                  key: const Key('settings-proxy-auto'),
                  onPressed: _busy
                      ? null
                      : () => _change(app.restoreProxyDetection),
                  child: const Text('恢复自动识别'),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
