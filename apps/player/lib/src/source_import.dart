import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';

import 'plugin_batch.dart';
import 'transport.dart';

const _accent = Color(0xff7ae5ce);
const _secondary = Color(0xffa9b9cf);
const _line = Color(0x26bed3ed);

/// Only the explicit final action installs a reviewed list of candidates.
Future<List<InstalledPlugin>?> promptSource(
  BuildContext context,
  Set<String> installed,
) {
  return showDialog<List<InstalledPlugin>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => ImportSources(installed: installed),
  );
}

class ImportSources extends StatefulWidget {
  const ImportSources({super.key, required this.installed, this.pickFiles});
  final Set<String> installed;
  final Future<List<XFile>> Function()? pickFiles;
  @override
  State<ImportSources> createState() => _ImportSourcesState();
}

class _ImportSourcesState extends State<ImportSources> {
  final input = TextEditingController();
  final chosen = <String>{};
  PluginBatch? batch;
  String? failure;
  bool busy = false;
  int get remaining => (PluginBatch.maxCount - widget.installed.length).clamp(
    0,
    PluginBatch.maxCount,
  );
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> load(bool local) async {
    if (busy) return;
    setState(() {
      busy = true;
      failure = null;
    });
    try {
      final PluginBatch result;
      if (local) {
        const types = XTypeGroup(
          label: '片源插件',
          extensions: ['json', 'zip'],
          uniformTypeIdentifiers: ['public.json', 'com.pkware.zip-archive'],
          mimeTypes: [
            'application/json',
            'application/zip',
            'application/x-zip-compressed',
          ],
        );
        final files =
            await (widget.pickFiles?.call() ??
                openFiles(acceptedTypeGroups: [types]));
        if (files.isEmpty || !mounted) return;
        result = await PluginBatch.read(files, widget.installed);
      } else {
        final raw = input.text.trim();
        final InstalledPlugin plugin;
        if (raw.startsWith('{')) {
          plugin = InstalledPlugin.parse(raw);
        } else {
          final uri = Uri.tryParse(raw);
          if (uri == null || uri.scheme != 'https' || uri.host.isEmpty)
            throw const FormatException();
          plugin = InstalledPlugin.fromJson(
            (await loadRemoteManifest(uri)).toJson(),
          );
        }
        result = PluginBatch.single(plugin, widget.installed);
      }
      if (!mounted) return;
      if (result.candidates.isEmpty) {
        failure =
            result.existing > 0 && result.invalid == 0 && result.duplicates == 0
            ? '所选片源均已安装，未覆盖已有插件。'
            : '没有可安装的插件。${_summary(result)}';
        return;
      }
      batch = result;
      chosen
        ..clear()
        ..addAll(result.candidates.take(remaining).map((p) => p.manifest.id));
    } on SourceException catch (e) {
      failure = e.code == 'POLICY_DENIED'
          ? '请检查网站地址与播放规则。'
          : '插件必须支持搜索、选集和播放，请检查清单格式。';
    } on FormatException catch (e) {
      failure = e.message == 'ZIP'
          ? '压缩包损坏、受密码保护或超出大小限制，请重新选择原始插件包。'
          : '请选择有效的 JSON 或 ZIP，或输入 HTTPS 清单地址。';
    } catch (_) {
      failure = '读取失败，请检查文件或网络后重试。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String _summary(PluginBatch value) => [
    if (value.existing > 0) '已安装 ${value.existing}',
    if (value.duplicates > 0) '标识重复 ${value.duplicates}',
    if (value.invalid > 0) '清单无效 ${value.invalid}',
    if (value.ignored > 0) '其他文件 ${value.ignored}',
  ].join(' · ');

  void _commit() {
    final choices = batch?.candidates
        .where((p) => chosen.contains(p.manifest.id))
        .toList();
    if (choices == null || choices.isEmpty || choices.length > remaining)
      return;
    Navigator.of(context).pop(choices);
  }

  Widget _pick() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        '从文件导入',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 7),
      const Text(
        '可多选插件 JSON，或直接选择 CineIsle-plugins.zip。无需解压，确认片源后才会安装。',
        style: TextStyle(color: _secondary, height: 1.6),
      ),
      const SizedBox(height: 14),
      FilledButton.icon(
        key: const Key('plugin-files'),
        onPressed: busy ? null : () => load(true),
        icon: const Icon(Icons.folder_open_rounded, size: 20),
        label: const Text('选择 JSON 或 ZIP'),
      ),
      const SizedBox(height: 8),
      const Text(
        '每份 JSON 最多 256 KB，共 64 份以内。文件及展开内容各不超过 4 MB。',
        style: TextStyle(color: _secondary, fontSize: 12, height: 1.5),
      ),
      const Divider(height: 30, color: _line),
      const Text(
        '粘贴清单或链接',
        style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 10),
      TextField(
        key: const Key('plugin-text'),
        controller: input,
        enabled: !busy,
        maxLines: 4,
        minLines: 2,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          hintText: '插件 JSON 或 HTTP 插件的 HTTPS 清单链接',
          hintStyle: const TextStyle(fontSize: 13, color: _secondary),
          filled: true,
          fillColor: const Color(0xff101927),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      const SizedBox(height: 10),
      OutlinedButton(
        key: const Key('plugin-preview'),
        onPressed: busy ? null : () => load(false),
        child: const Text('读取插件'),
      ),
      if (failure != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            failure!,
            key: const Key('plugin-import-error'),
            style: const TextStyle(color: Color(0xffffc38c), height: 1.5),
          ),
        ),
      if (busy)
        const Padding(
          padding: EdgeInsets.only(top: 14),
          child: LinearProgressIndicator(),
        ),
    ],
  );

  Widget _reviewItem(InstalledPlugin p, bool single) {
    final m = p.manifest;
    final picked = chosen.contains(m.id);
    return Container(
      key: ValueKey('candidate-${m.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: picked ? const Color(0xff122c34) : const Color(0xff172337),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: picked ? const Color(0xff31665f) : _line),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            maintainState: false,
            initiallyExpanded: single,
            tilePadding: const EdgeInsets.only(left: 4, right: 12),
            childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
            expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
            iconColor: _accent,
            collapsedIconColor: _secondary,
            leading: Checkbox(
              key: ValueKey('choose-plugin-${m.id}'),
              value: picked,
              onChanged: !picked && chosen.length >= remaining
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        chosen.add(m.id);
                      } else {
                        chosen.remove(m.id);
                      }
                    }),
            ),
            title: Text(
              m.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              '${m.baseUrl.host} · ${m.version}',
              maxLines: 2,
              style: const TextStyle(color: _secondary, fontSize: 12),
            ),
            children: [
              Text(
                m.id,
                style: const TextStyle(color: _secondary, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Text(
                '片源地址　${m.baseUrl}',
                style: const TextStyle(fontSize: 13, height: 1.5),
              ),
              const Text(
                '已声明搜索、选集和播放接口。',
                style: TextStyle(fontSize: 13, color: _secondary),
              ),
              if (m.allowsDownload)
                const Text(
                  '仅允许保存插件声明且已获授权的内容。',
                  style: TextStyle(fontSize: 12, color: _secondary),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _review(PluginBatch data) {
    final max = data.candidates.length.clamp(0, remaining);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '已检查搜索、选集和播放规则。安装时不试播，实际可用性以使用时的结果为准。',
          style: TextStyle(color: _secondary, height: 1.5, fontSize: 13),
        ),
        if (data.skipped > 0)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '已跳过 · ${_summary(data)}',
              style: const TextStyle(
                color: Color(0xffffc78e),
                height: 1.5,
                fontSize: 13,
              ),
            ),
          ),
        if (data.candidates.length > remaining)
          Text(
            '最多还能选择 $remaining 个片源',
            style: const TextStyle(color: Color(0xffffc78e)),
          ),
        Row(
          children: [
            Expanded(
              child: Text(
                '已选 ${chosen.length} / ${data.candidates.length}',
                key: const Key('plugin-count'),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              key: const Key('toggle-all-plugins'),
              onPressed: () => setState(() {
                if (chosen.length == max) {
                  chosen.clear();
                } else {
                  chosen
                    ..clear()
                    ..addAll(
                      data.candidates.take(max).map((p) => p.manifest.id),
                    );
                }
              }),
              child: Text(chosen.length == max ? '取消全选' : '全选'),
            ),
          ],
        ),
        for (final p in data.candidates)
          _reviewItem(p, data.candidates.length == 1),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = batch;
    final thin = MediaQuery.sizeOf(context).width < 430;
    final margin = thin ? 14.0 : 22.0;
    return Dialog(
      key: const Key('plugin-import'),
      insetPadding: EdgeInsets.fromLTRB(
        12,
        Theme.of(context).platform == TargetPlatform.windows ? 52 : 18,
        12,
        18,
      ),
      backgroundColor: const Color(0xff101b2a),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: _line),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 656),
        child: Padding(
          padding: EdgeInsets.fromLTRB(margin, 10, margin, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.layers_outlined, color: _accent, size: 23),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      data == null ? '添加片源' : '选择片源',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 20,
                      ),
                    ),
                  ),
                  IconButton(
                    key: const Key('close-import'),
                    tooltip: '关闭',
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: SingleChildScrollView(
                  key: ValueKey(data == null ? 'pick-files' : 'check-plugins'),
                  child: data == null ? _pick() : _review(data),
                ),
              ),
              if (data != null) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => setState(() {
                        batch = null;
                        chosen.clear();
                      }),
                      child: const Text('重选'),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton(
                        key: const Key('install-plugins'),
                        onPressed: chosen.isEmpty ? null : _commit,
                        child: const FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text('安装并启用'),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
