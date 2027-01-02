import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:window_manager/window_manager.dart';

import 'apk_patch.dart';
import 'release_feed.dart';

const _android = MethodChannel('cineisle/app_management');

class UpdatePlatform {
  String get helper =>
      '${File(Platform.resolvedExecutable).parent.path}/CineIsleMaintenance.exe';
  bool get supported => Platform.isWindows || Platform.isAndroid;
  bool get portable => Platform.isWindows;
  bool get managed => !portable || File(helper).existsSync();
  bool get acceptsUpdates =>
      !portable ||
      (managed &&
          File('${File(helper).parent.path}/maintenance.sig').existsSync());
  Future<Version> installed() async => Version.parse(
    (await PackageInfo.fromPlatform()).version.split('+').first,
  );
  Future<String?> asset() async {
    if (portable) return windowsAsset;
    final device = await _android.invokeMapMethod<String, dynamic>('device');
    return androidAsset(device!['sdk'] as int, device['abi'] as String);
  }

  Future<Directory> staging() async {
    final base = await getTemporaryDirectory();
    final root = await Directory('${base.path}/cineisle-updates')
        .create(recursive: true);
    return root.createTemp('release-');
  }

  Future<void> _stopPreflight(File patch) async {
    try {
      await File('${patch.path}.cancel').create(exclusive: true);
    } on FileSystemException {
      // If the cache is unavailable, wait for a clean helper exit.
    }
  }

  Future<File> preparePatch(
    File patch,
    AppRelease release,
    bool Function() cancelled,
  ) async {
    if (portable) {
      // Preflight without moving files. The worker verifies everything again
      // after the user confirms and the old player has exited.
      if (cancelled()) throw const UpdateFailure('下载已取消。');
      Future<void>? stopping;
      final poll = Timer.periodic(const Duration(milliseconds: 100), (timer) {
        if (!cancelled()) return;
        timer.cancel();
        stopping = _stopPreflight(patch);
      });
      try {
        final check = await Process.run(helper, [
          '--check',
          patch.path,
          '${release.version}',
        ]);
        if (check.exitCode == 2 || stopping != null || cancelled()) {
          throw const UpdateFailure('下载已取消。');
        }
        if (check.exitCode != 0) throw const UpdateFailure('增量包校验失败。');
        return patch;
      } finally {
        poll.cancel();
        await stopping;
      }
    }
    final installed = await _android.invokeMethod<String>('installedApk');
    if (installed == null) throw const UpdateFailure('当前安装方式不支持增量更新。');
    final apk = await applyApkPatch(
      installed: File(installed),
      patch: patch,
      target: release.asset!,
      cancelled: cancelled,
    );
    try {
      await patch.delete();
    } on FileSystemException {
      // The installer only receives the rebuilt APK. Cache cleanup can retry.
    }
    return apk;
  }

  Future<void> launch(
    File? update,
    Version? version,
    Future<void> Function() close,
  ) async {
    if (!portable) {
      if (update == null) {
        await _android.invokeMethod<void>('uninstall');
      } else {
        final status = await _android.invokeMethod<String>('install', {
          'path': update.path,
          'version': '$version',
        });
        if (status == 'authorize')
          throw const UpdateFailure('请允许映屿安装应用，返回后再次点击安装。');
      }
      return;
    }
    if (!managed) throw const UpdateFailure('此副本没有维护程序，请先手动安装完整的 Windows 正式版。');
    final args = [
      if (update != null) ...[update.path, '$version'],
    ];
    final check = await Process.run(helper, ['--check', ...args]);
    if (check.exitCode != 0)
      throw const UpdateFailure('程序清单或更新签名校验失败，未修改当前版本。请使用完整的正式发行包。');
    await Process.start(helper, [
      '--maintain',
      '$pid',
      ...args,
    ], mode: ProcessStartMode.detached);
    await close();
    await windowManager.destroy();
  }
}

class AppUpdates extends ChangeNotifier {
  AppUpdates({
    required this.save,
    required this.close,
    required this.available,
    Map? saved,
    UpdatePlatform? platform,
    ReleaseFeed? feed,
  }) : platform = platform ?? UpdatePlatform(),
       feed = feed ?? ReleaseFeed(),
       startup = saved?['startup'] != false,
       previews = saved?['previews'] == true,
       automatic = saved?['automatic'] == true,
       skipped = saved?['skip'] is String ? saved!['skip'] as String : '';
  static const key = 'app-updates-v1';
  final void Function(Map<String, Object>) save;
  final Future<void> Function() close;
  final bool Function() available;
  final UpdatePlatform platform;
  final ReleaseFeed feed;
  bool startup, previews, automatic;
  String skipped;
  bool checking = false, _closed = false, _presenting = false;
  Version? current;
  List<AppRelease> releases = [];
  AppRelease? get newer =>
      current != null &&
          releases.isNotEmpty &&
          releases.first.version > current!
      ? releases.first
      : null;

  void persist() {
    save({
      'startup': startup,
      'previews': previews,
      'automatic': automatic,
      'skip': skipped,
    });
    notifyListeners();
  }

  void _message(BuildContext context, String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> check(
    BuildContext context, {
    bool onLaunch = false,
    bool history = false,
  }) async {
    if (_closed ||
        checking ||
        _presenting ||
        !available() ||
        (onLaunch && !startup))
      return;
    checking = true;
    notifyListeners();
    try {
      current = await platform.installed();
      final name = await platform.asset();
      if (_closed || !available()) return;
      releases = await feed.fetch(name, previews, installed: current);
    } catch (e) {
      if (!_closed && context.mounted && !onLaunch)
        _message(
          context,
          e is UpdateFailure ? e.message : '无法检查更新，请检查 GitHub 网络连接。',
        );
      return;
    } finally {
      checking = false;
      if (!_closed) notifyListeners();
    }
    if (_closed ||
        !context.mounted ||
        !available() ||
        ModalRoute.isCurrentOf(context) != true)
      return;
    final release = newer;
    if (onLaunch &&
        (!startup ||
            release == null ||
            skipped == '${release.version}' ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed))
      return;
    if (!history && release == null) {
      _message(context, releases.isEmpty ? '暂无正式发布记录。' : '已是最新版本（$current）');
      return;
    }
    _presenting = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => history
            ? AlertDialog(
                title: const Text('更新记录'),
                content: SizedBox(
                  width: 500,
                  child: releases.isEmpty
                      ? const Text('暂无发布记录')
                      : SizedBox(
                          height: MediaQuery.sizeOf(context).height * .58,
                          child: ListView.separated(
                            itemCount: releases.length,
                            separatorBuilder: (_, _) =>
                                const Divider(height: 32),
                            itemBuilder: (_, i) {
                              final r = releases[i];
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'v${r.version} · ${r.date}',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  _ReleaseNotes(r.notes),
                                ],
                              );
                            },
                          ),
                        ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('关闭'),
                  ),
                ],
              )
            : _UpdateDialog(this, release!),
      );
    } finally {
      _presenting = false;
    }
  }

  Future<void> uninstall(BuildContext context) async {
    if (!available() || checking || _presenting) return;
    final windows = platform.portable;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('卸载映屿？'),
        content: Text(
          windows
              ? '将退出并仅移除此目录的程序文件，保留插件、下载和个人数据。\n\n${File(platform.helper).parent.path}'
              : '将打开系统卸载界面。应用内的插件、下载、播放记录和设置可能被一并删除，请先备份。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(windows ? '退出并卸载' : '前往系统卸载'),
          ),
        ],
      ),
    );
    if (confirm != true || _closed || !context.mounted || !available()) return;
    try {
      await platform.launch(null, null, close);
    } catch (e) {
      if (context.mounted && !_closed)
        _message(context, e is UpdateFailure ? e.message : '无法启动卸载程序。');
    }
  }

  @override
  void dispose() {
    _closed = true;
    feed.cancel();
    super.dispose();
  }
}

class UpdateSettings extends StatelessWidget {
  const UpdateSettings(this.service, {super.key});
  final AppUpdates service;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: service,
    builder: (context, _) {
      final s = service;
      Widget toggle(String name, bool enabled, ValueChanged<bool> change) =>
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(name),
            value: enabled,
            onChanged: s.checking
                ? null
                : (v) {
                    change(v);
                    s.persist();
                  },
          );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (s.current != null)
            Text(
              '当前 v${s.current}${s.releases.isEmpty ? '' : '   GitHub v${s.releases.first.version}'}',
            ),
          toggle('启动时检查更新', s.startup, (v) => s.startup = v),
          toggle('接收预发布版本', s.previews, (v) {
            s.previews = v;
            s.releases = [];
          }),
          if (s.platform.acceptsUpdates)
            toggle('自动下载更新包（不自动安装）', s.automatic, (v) => s.automatic = v)
          else
            const Text('当前为未签名或非完整便携版，可查看公告，安装更新需使用签名正式版。'),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton(
                onPressed: s.checking ? null : () => s.check(context),
                child: Text(s.checking ? '正在检查…' : '检查更新'),
              ),
              TextButton(
                onPressed: s.checking
                    ? null
                    : () => s.check(context, history: true),
                child: const Text('更新记录'),
              ),
              TextButton(
                onPressed: s.checking ? null : () => s.uninstall(context),
                child: const Text(
                  '卸载映屿',
                  style: TextStyle(color: Color(0xffffab98)),
                ),
              ),
            ],
          ),
        ],
      );
    },
  );
}

class _ReleaseNotes extends StatelessWidget {
  const _ReleaseNotes(this.notes);
  final String notes;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = theme.textTheme.bodyMedium!.copyWith(height: 1.55);
    final heading = text.copyWith(fontWeight: FontWeight.w600);
    return MarkdownBody(
      data: notes,
      fitContent: false,
      softLineBreak: true,
      // Release text cannot navigate, read files or request remote images.
      imageBuilder: (_, _, alt) => Text(alt ?? '', style: text),
      styleSheet: MarkdownStyleSheet.fromMaterialUiTheme(theme).copyWith(
        p: text,
        h1: heading.copyWith(fontSize: 18),
        h2: heading.copyWith(fontSize: 16),
        h3: heading.copyWith(fontSize: 15),
        h4: heading,
        h5: heading,
        h6: heading,
        a: text.copyWith(color: theme.colorScheme.primary),
        code: text.copyWith(
          fontFamily: 'monospace',
          fontSize: 13,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
        ),
        listIndent: 22,
        blockSpacing: 8,
      ),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog(this.service, this.release);
  final AppUpdates service;
  final AppRelease release;
  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  AppUpdates get s => widget.service;
  File? package;
  bool loading = false,
      installing = false,
      cancelled = false,
      handedOff = false;
  String? message;
  int received = 0;
  late bool incremental = widget.release.patch != null;
  bool preparing = false;
  ReleaseAsset? get downloadAsset =>
      incremental ? widget.release.patch : widget.release.asset;
  bool get stopped => !mounted || cancelled || s._closed || !s.available();
  final clock = Stopwatch();
  bool get downloadable =>
      widget.release.asset != null && s.platform.acceptsUpdates;
  @override
  void initState() {
    super.initState();
    if (s.automatic && downloadable) unawaited(_download());
  }

  @override
  void dispose() {
    if (loading) {
      cancelled = true;
      s.feed.cancel();
    }
    if (!installing && !handedOff && package != null)
      unawaited(_discard(package!.parent));
    super.dispose();
  }

  Future<void> _discard(Directory folder) async {
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      /* May still be in use by the installer. */
    }
  }

  Future<void> _download() async {
    if (loading || installing || !s.available()) return;
    setState(() {
      received = 0;
      loading = true;
      cancelled = false;
      message = null;
    });
    Directory? folder;
    try {
      while (!stopped) {
        folder = await s.platform.staging();
        if (stopped) return;
        clock
          ..reset()
          ..start();
        var last = 0;
        try {
          final asset = downloadAsset!;
          var file = await s.feed.download(asset, folder, (n) {
            if (stopped) throw const UpdateFailure('下载已取消。');
            if (clock.elapsedMilliseconds - last >= 150) {
              last = clock.elapsedMilliseconds;
              setState(() => received = n);
            }
          });
          if (stopped) return;
          if (incremental) {
            setState(() {
              preparing = true;
              message = '正在校验增量更新…';
            });
            file = await s.platform.preparePatch(
              file,
              widget.release,
              () => cancelled = stopped,
            );
          }
          if (stopped) return;
          package = file;
          message = null;
          return;
        } on Exception {
          if (stopped) return;
          if (!incremental) rethrow;
          await _discard(folder);
          folder = null;
          if (stopped) return;
          setState(() {
            incremental = false;
            preparing = false;
            received = 0;
            message = '增量包不可用，正在下载完整更新包。';
          });
        }
      }
    } catch (e) {
      message = e is UpdateFailure ? e.message : '更新包下载失败，请检查网络或磁盘空间。';
    } finally {
      clock.stop();
      if (folder != null && package == null) await _discard(folder);
      if (mounted)
        setState(() {
          loading = false;
          preparing = false;
          if (stopped) message = '下载已取消。';
        });
    }
  }

  Future<void> _install() async {
    if (installing || package == null || !s.available()) return;
    setState(() {
      installing = true;
      message = '正在检查安装包…';
    });
    try {
      await s.platform.launch(package, widget.release.version, s.close);
      handedOff = true;
      message = '已交给系统安装，请按系统提示操作。';
    } on PlatformException catch (e) {
      message = e.code == 'incompatible'
          ? '安装包版本或签名不兼容，无法覆盖安装。请先备份数据，不要直接卸载。'
          : '系统无法打开安装程序。';
    } catch (e) {
      message = e is UpdateFailure ? e.message : '无法启动安装，请检查文件权限。';
    } finally {
      if (mounted && !s._closed) setState(() => installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.release, asset = downloadAsset;
    return PopScope(
      canPop: !installing && !loading,
      child: AlertDialog(
        title: Text('发现新版本 v${r.version}'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('当前 v${s.current}  ·  ${r.date}'),
              if (asset != null && downloadable) ...[
                const SizedBox(height: 6),
                Text('${incremental ? '增量更新' : '完整更新'}  ·  ${asset.size}'),
              ],
              const Divider(height: 26),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * .35,
                ),
                child: SingleChildScrollView(child: _ReleaseNotes(r.notes)),
              ),
              const SizedBox(height: 12),
              if (!downloadable)
                Text(
                  asset == null
                      ? '没有适合此设备且含校验信息的安装包。'
                      : '当前副本缺少签名或维护程序，请先手动安装完整的 Windows 正式版。',
                ),
              if (preparing)
                const LinearProgressIndicator()
              else if (loading && asset != null) ...[
                LinearProgressIndicator(value: received / asset.bytes),
                Text(
                  '${(received * 100 / asset.bytes).toStringAsFixed(1)}% · ${(received / 1024 / clock.elapsedMilliseconds.clamp(1, 1 << 40) * 1000).toStringAsFixed(0)} KB/s',
                ),
              ],
              if (message != null) Text(message!),
            ],
          ),
        ),
        actions: loading
            ? [
                TextButton(
                  onPressed: () {
                    cancelled = true;
                    s.feed.cancel();
                  },
                  child: const Text('取消下载'),
                ),
              ]
            : [
                if (!installing) ...[
                  TextButton(
                    onPressed: () {
                      s.skipped = '${r.version}';
                      s.persist();
                      Navigator.pop(context);
                    },
                    child: const Text('跳过此版本'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('稍后提醒'),
                  ),
                  if (downloadable)
                    FilledButton(
                      onPressed: package == null ? _download : _install,
                      child: Text(
                        package == null
                            ? '立即更新'
                            : s.platform.portable
                            ? '重启并安装'
                            : '安装更新',
                      ),
                    ),
                ],
              ],
      ),
    );
  }
}
