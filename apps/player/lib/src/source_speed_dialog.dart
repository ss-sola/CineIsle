import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';

import 'probe_previews.dart';
import 'speed_probe.dart';

const _mint = Color(0xff7ae5ce);
const _muted = Color(0xffa9b9cf);
const _amber = Color(0xffffc28c);
const _stroke = Color(0x23b8d3ed);
const _note = TextStyle(color: _muted, fontSize: 13, height: 1.5);

class SourceSpeedDialog extends StatefulWidget {
  const SourceSpeedDialog({
    required this.probe,
    required this.disabled,
    required this.disableSlow,
    required this.openOriginal,
    required this.verifyOriginal,
    required this.captionInset,
    super.key,
  });

  final SourceSpeedProbe probe;
  final List<SourceManifest> disabled;
  final Future<void> Function() disableSlow;
  final Future<void> Function(BuildContext context, ProbeResult row)
  openOriginal;
  final Future<bool> Function(BuildContext context, ProbeResult row)
  verifyOriginal;
  final double captionInset;

  @override
  State<SourceSpeedDialog> createState() => _SourceSpeedDialogState();
}

class _SourceSpeedDialogState extends State<SourceSpeedDialog>
    with WidgetsBindingObserver {
  SourceSpeedProbe get probe => widget.probe;
  final _keyword = TextEditingController(text: '斗');
  bool _saving = false, _opening = false;
  bool get _busy => _saving || _opening;
  String? _warning;

  Future<void> _visit(ProbeResult row, {bool verify = false}) async {
    if (_busy || probe.running) return;
    setState(() {
      _opening = true;
      _warning = null;
    });
    try {
      if (verify) {
        final retry = await widget.verifyOriginal(context, row);
        if (mounted && retry) unawaited(probe.retryVerified(row));
      } else {
        await widget.openOriginal(context, row);
      }
    } catch (_) {
      if (mounted) setState(() => _warning = '无法打开原站，请重试。');
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !probe.hasRun && ModalRoute.isCurrentOf(context) == true) {
        _run();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      probe.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyword.dispose();
    super.dispose();
  }

  void _run() {
    if (probe.running || _busy) return;
    final String keyword;
    try {
      keyword = normalizeKeyword(_keyword.text);
    } on SourceException {
      setState(() => _warning = '请输入有效的搜索关键词（1–100 个字符）');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _warning = null);
    unawaited(probe.run(keyword, 1));
  }

  void _close() {
    probe.stop();
    Navigator.of(context).pop();
  }

  Future<void> _disable() async {
    if (_busy || probe.slowSources.isEmpty) return;
    setState(() {
      _saving = true;
      _warning = null;
    });
    try {
      await widget.disableSlow();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _warning = '未能停用慢片源，请检查片源状态后重新测速。';
      });
      return;
    }
    if (mounted && ModalRoute.isCurrentOf(context) == true) _close();
  }

  Widget _controls(bool stacked) {
    final input = TextField(
      controller: _keyword,
      enabled: !probe.running && !_busy,
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => _run(),
      decoration: InputDecoration(
        labelText: '搜索关键词',
        isDense: true,
        filled: true,
        fillColor: const Color(0xff162337),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(11)),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(11),
          borderSide: const BorderSide(color: _stroke),
        ),
      ),
    );
    final action = probe.running
        ? OutlinedButton.icon(
            onPressed: probe.stop,
            icon: const Icon(Icons.stop_rounded, size: 20),
            label: const Text('停止测速'),
          )
        : FilledButton.icon(
            onPressed: _busy || probe.targets.isEmpty ? null : _run,
            icon: const Icon(Icons.speed_rounded, size: 19),
            label: Text(probe.hasRun ? '重新测速' : '开始测速'),
          );
    return stacked
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [input, action],
          )
        : Row(
            spacing: 10,
            children: [
              Expanded(child: input),
              action,
            ],
          );
  }

  Widget _content(BuildContext context, BoxConstraints box) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final compact = box.maxWidth < 720 * scale;
    final inset = compact ? 16.0 : 24.0;
    final slow = probe.slowSources;
    final completed = probe.rows
        .where((row) => row.complete && row.stage != ProbeStage.cancelled)
        .length;
    final state = probe.running
        ? '静音试播中'
        : probe.interrupted
        ? '已停止'
        : probe.hasRun
        ? '测试完成'
        : '待测';
    final short = box.maxHeight < 430 * scale;
    const rules = '首页、搜索、详情、播放首帧按 1:3:2:4 加权。任一项失败或综合耗时超过 15 秒算慢。';
    final summary =
        '将停用：${slow.map((r) => r.manifest.name).join('、')}。可在片源页重新启用。';
    final progress = Text(
      '$state · 已完成 $completed / ${probe.rows.length}',
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    );
    final disable = OutlinedButton(
      key: const Key('disable-slow-sources'),
      onPressed: _busy || slow.isEmpty ? null : _disable,
      child: Text(_saving ? '正在停用…' : '停用慢片源（${slow.length}）'),
    );
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: inset,
        vertical: short ? 4 : 12,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        spacing: short ? 4 : 10,
        children: [
          Row(
            spacing: 10,
            children: [
              const Icon(Icons.speed_rounded, color: _mint, size: 25),
              const Expanded(
                child: Text(
                  '一键测速',
                  style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
                ),
              ),
              if (short)
                const Tooltip(
                  message: rules,
                  triggerMode: TooltipTriggerMode.tap,
                  child: Icon(Icons.info_outline, color: _muted, size: 20),
                ),
              IconButton(
                key: const Key('close-source-speed'),
                tooltip: '关闭测速',
                onPressed: _busy ? null : _close,
                icon: const Icon(Icons.close_rounded, size: 21),
              ),
            ],
          ),
          _controls(!short && box.maxWidth < 380 * scale),
          if (!short)
            const Text(
              '优先匹配同名作品，否则取首个结果，静音试播默认线路首集。首帧包含地址解析。\n$rules',
              style: _note,
            ),
          if (probe.previews.isNotEmpty)
            ProbePreviews(probe, maxHeight: short ? 28 : 63),
          if (_warning != null)
            Text(_warning!, style: _note.copyWith(color: _amber))
          else if (slow.isNotEmpty && !short)
            Tooltip(
              message: summary,
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _note.copyWith(color: _amber),
              ),
            ),
          if (box.maxWidth >= 420 * scale)
            Row(
              children: [
                Expanded(child: progress),
                disable,
              ],
            )
          else ...[
            progress,
            disable,
          ],
          Flexible(
            child: SingleChildScrollView(
              key: const Key('source-speed-results'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 10,
                children: [
                  for (final row in probe.displayRows)
                    _SourceRow(
                      row.manifest.name,
                      row: row,
                      compact: compact,
                      onVerify:
                          !_busy &&
                              !probe.running &&
                              !probe.interrupted &&
                              row.needsVerification
                          ? () => _visit(row, verify: true)
                          : null,
                      onVisit:
                          !_busy &&
                              !probe.running &&
                              row.complete &&
                              row.stage != ProbeStage.cancelled &&
                              row.playbackPage != null
                          ? () => _visit(row)
                          : null,
                    ),
                  for (final manifest in widget.disabled)
                    _SourceRow(manifest.name, compact: compact),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (popped) probe.stop();
      },
      child: Dialog(
        key: const Key('source-speed-dialog'),
        backgroundColor: const Color(0xff101b2a),
        insetPadding: EdgeInsets.fromLTRB(12, 16 + widget.captionInset, 12, 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: _stroke),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 880, maxHeight: 720),
          child: ListenableBuilder(
            listenable: probe,
            builder: (context, _) => LayoutBuilder(builder: _content),
          ),
        ),
      ),
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow(
    this.name, {
    this.row,
    required this.compact,
    this.onVisit,
    this.onVerify,
  });
  final VoidCallback? onVisit, onVerify;
  final String name;
  final ProbeResult? row;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final result = row;
    final status = result == null
        ? '已停用'
        : [
            if (result.homeProblem case final problem?) '首页：$problem',
            if (!result.success) result.problem ?? result.stage.label,
            if (result.slowSource) '慢片源',
          ].join(' · ');
    final source = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
        if (result?.sampleTitle case final title?)
          Text('样本：$title', style: _note),
        if (status.isNotEmpty)
          Text(
            status,
            style: result != null && result.complete
                ? _note.copyWith(color: _amber)
                : _note,
          ),
      ],
    );
    final needsVerification = result?.needsVerification ?? false;
    final visit = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (needsVerification)
          TextButton.icon(
            key: ValueKey('verify-original-${result?.manifest.id}'),
            onPressed: onVerify,
            icon: const Icon(Icons.verified_user_outlined, size: 16),
            label: const Text('原站验证'),
            style: TextButton.styleFrom(
              foregroundColor: _amber,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
        if (!needsVerification || result?.playbackPage != null)
          TextButton.icon(
            key: ValueKey('visit-original-${result?.manifest.id}'),
            onPressed: onVisit,
            icon: const Icon(Icons.open_in_new_rounded, size: 16),
            label: const Text('访问原站'),
            style: TextButton.styleFrom(
              foregroundColor: _mint,
              padding: const EdgeInsets.symmetric(horizontal: 6),
            ),
          ),
      ],
    );
    final metrics = <Widget>[];
    if (result != null) {
      final score = result.scoreMs;
      for (final (label, ms) in [
        ('首页', result.homeMs),
        ('搜索', result.searchMs),
        ('详情', result.detailMs),
        ('播放首帧', result.frameMs),
        ('综合', score),
      ]) {
        final value = ms == null ? '—' : '$ms ms';
        final style = label == '综合' && score != null
            ? _note.copyWith(color: result.slowSource ? _amber : _mint)
            : _note;
        metrics.add(
          Text(compact ? '$label $value' : '$label\n$value', style: style),
        );
      }
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: const Color(0xff162336),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: _stroke),
      ),
      child: result == null
          ? source
          : compact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                source,
                Wrap(spacing: 14, runSpacing: 4, children: metrics),
                visit,
              ],
            )
          : Row(
              spacing: 8,
              children: [
                Expanded(flex: 2, child: source),
                for (final metric in metrics) Expanded(child: metric),
                visit,
              ],
            ),
    );
  }
}
