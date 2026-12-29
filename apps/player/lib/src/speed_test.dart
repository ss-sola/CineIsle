import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'probe_previews.dart';
import 'speed_probe.dart';

const _mint = Color(0xff7ae5ce);
const _muted = Color(0xffa9b9cf);
const _card = Color(0xff162336);
const _amber = Color(0xffffc28c);
const _stroke = Color(0x23b8d3ed);

String _seconds(int ms) =>
    ms < 1000 ? '$ms ms' : '${(ms / 1000).toStringAsFixed(2)} 秒';

String _frameTime(int ms) =>
    '${ms ~/ 1000}.${(ms % 1000).toString().padLeft(3, '0')} 秒';

class SpeedTestDialog extends StatefulWidget {
  const SpeedTestDialog({
    super.key,
    required this.probe,
    required this.title,
    this.initialEpisode = 1,
    this.captionInset = 0,
  });
  final SourceSpeedProbe probe;
  final String title;
  final int initialEpisode;
  final double captionInset;
  @override
  State<SpeedTestDialog> createState() => _SpeedTestDialogState();
}

class _SpeedTestDialogState extends State<SpeedTestDialog>
    with WidgetsBindingObserver {
  late final _episode = TextEditingController(
    text: widget.initialEpisode.toString(),
  );
  SourceSpeedProbe get probe => widget.probe;
  String? _warning;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !probe.hasRun && ModalRoute.of(context)?.isCurrent == true)
        _run();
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
    _episode.dispose();
    super.dispose();
  }

  void _run() {
    if (probe.running) return;
    final ep = int.tryParse(_episode.text);
    if (ep == null || ep <= 0 || ep > 999999) {
      setState(() => _warning = '请输入大于 0 的集数');
      return;
    }
    setState(() => _warning = null);
    FocusScope.of(context).unfocus();
    unawaited(probe.run(widget.title, ep));
  }

  void _close() {
    probe.stop();
    Navigator.of(context).pop();
  }

  Widget _inputs(bool compact) {
    final action = probe.running
        ? OutlinedButton.icon(
            key: const Key('probe-stop'),
            onPressed: probe.stop,
            icon: const Icon(Icons.stop_rounded, size: 20),
            label: const Text('停止测速'),
          )
        : FilledButton.icon(
            key: const Key('probe-run'),
            onPressed: _run,
            icon: const Icon(Icons.speed_rounded, size: 19),
            label: Text(probe.hasRun ? '重新测速' : '开始测速'),
          );
    InputDecoration field(String title) => InputDecoration(
      labelText: title,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      isDense: true,
      filled: true,
      fillColor: const Color(0xff162337),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(11)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(11),
        borderSide: const BorderSide(color: _stroke),
      ),
    );
    final episode = TextField(
      key: const Key('probe-episode'),
      controller: _episode,
      enabled: !probe.running,
      keyboardType: TextInputType.number,
      decoration: field('集数'),
      onSubmitted: (_) => _run(),
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(6),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (compact && MediaQuery.textScalerOf(context).scale(14) > 17) ...[
          episode,
          const SizedBox(height: 8),
          action,
        ] else
          Row(
            children: [
              Expanded(child: episode),
              const SizedBox(width: 10),
              action,
            ],
          ),
        if (_warning != null)
          Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(
              _warning!,
              style: const TextStyle(color: _amber, fontSize: 13),
            ),
          ),
      ],
    );
  }

  Widget _status() {
    final n = probe.rows.length;
    final label = probe.running
        ? '静音试播中 · ${probe.activeCount} 个片源'
        : probe.hasRun
        ? '${probe.interrupted ? '已停止' : '测试完成'} · ${probe.successful} 个片源可播放'
        : '待测片源';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  label,
                  key: Key(
                    probe.running
                        ? 'probe-running'
                        : probe.hasRun
                        ? 'probe-finished'
                        : 'probe-idle',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              probe.running
                  ? '${probe.completed} / $n'
                  : probe.hasRun
                  ? '${probe.successful} / $n'
                  : '$n 个片源',
              style: const TextStyle(color: _muted, fontSize: 13),
            ),
          ],
        ),
        if (probe.running) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            minHeight: 3,
            borderRadius: BorderRadius.circular(4),
            backgroundColor: const Color(0xff25384c),
            color: _mint,
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      onPopInvokedWithResult: (popped, _) {
        if (popped) probe.stop();
      },
      child: Dialog(
        key: const Key('speed-test'),
        backgroundColor: const Color(0xff101b2a),
        insetPadding: EdgeInsets.fromLTRB(12, 16 + widget.captionInset, 12, 16),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: const BorderSide(color: _stroke),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 688, maxHeight: 680),
          child: ListenableBuilder(
            listenable: probe,
            builder: (context, child) => LayoutBuilder(
              builder: (context, box) {
                final compact =
                    box.maxWidth < 510 ||
                    MediaQuery.textScalerOf(context).scale(14) > 18;
                final inset = compact ? 16.0 : 24.0;
                return SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(inset, 14, inset, inset),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.speed_rounded,
                            color: _mint,
                            size: 25,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              '片源测速',
                              style: TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            key: const Key('probe-close'),
                            tooltip: '关闭测速',
                            onPressed: _close,
                            icon: const Icon(Icons.close_rounded, size: 21),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        widget.title,
                        key: const Key('probe-title'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 17,
                          color: _mint,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '最多同时测试 ${probe.parallelism} 个片源，每个片源取同一集的首条匹配线路。',
                        style: const TextStyle(fontSize: 13, color: _muted),
                      ),
                      const SizedBox(height: 16),
                      _inputs(compact),
                      SizedBox(height: compact ? 16 : 22),
                      _status(),
                      if (probe.previews.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ProbePreviews(probe, maxHeight: 63),
                      ],
                      if (probe.fastest case final best?) ...[
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          key: const Key('play-fastest-source'),
                          onPressed: () => Navigator.of(context).pop(best),
                          icon: const Icon(Icons.play_arrow_rounded),
                          label: Text(
                            '${probe.successful > 1 ? '播放最快' : '播放'} · ${best.manifest.name} · 第 ${probe.testedEpisode} 集',
                            textAlign: TextAlign.center,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      for (final row in probe.displayRows)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 9),
                          child: _ResultCard(
                            key: ValueKey('probe-result-${row.manifest.id}'),
                            row: row,
                            fastest:
                                probe.successful > 1 &&
                                identical(row, probe.fastest),
                            compact: compact,
                          ),
                        ),
                      const SizedBox(height: 3),
                      const Text(
                        '首帧包含地址解析，超过 15 秒算慢。测速会消耗流量，结果仅在本次搜索中保留，不写入历史或评分。',
                        style: TextStyle(
                          fontSize: 12,
                          color: _muted,
                          height: 1.55,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _ResultCard extends StatelessWidget {
  const _ResultCard({
    super.key,
    required this.row,
    required this.compact,
    required this.fastest,
  });
  final bool fastest;
  final ProbeResult row;
  final bool compact;
  @override
  Widget build(BuildContext context) {
    final active = !row.complete && row.stage != ProbeStage.waiting;
    final color = row.slow || row.problem != null
        ? _amber
        : row.success || active
        ? _mint
        : _muted;
    final stacked =
        compact &&
        (MediaQuery.sizeOf(context).width < 350 ||
            MediaQuery.textScalerOf(context).scale(14) > 16);
    String duration(int ms) => compact
        ? _seconds(ms).replaceAll(' ms', 'ms').replaceAll(' 秒', 's')
        : _seconds(ms);
    final details = <String>[
      if (fastest) '最快',
      if (row.exactMatches > 1) '同名取第 1 项',
      if (row.line != null) '线路 ${row.line}',
      if (row.searchMs != null) '搜索 ${duration(row.searchMs!)}',
      if (row.detailMs != null) '详情 ${duration(row.detailMs!)}',
      if (row.resolveMs != null) '解析 ${duration(row.resolveMs!)}',
    ];
    final state = Text(
      row.success
          ? '首帧 ${_frameTime(row.frameMs!)}${row.slow ? ' · 缓慢' : ''}'
          : row.status,
      key: ValueKey('probe-state-${row.manifest.id}'),
      style: TextStyle(
        color: color,
        fontSize: row.success ? 16 : 13,
        fontWeight: FontWeight.w600,
      ),
    );
    return Container(
      padding: EdgeInsets.symmetric(
        vertical: compact ? 10 : 13,
        horizontal: compact ? 12 : 16,
      ),
      decoration: BoxDecoration(
        color: fastest ? const Color(0xff133135) : _card,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: active || fastest ? _mint.withAlpha(110) : _stroke,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                row.success
                    ? Icons.check_circle_outline_rounded
                    : row.problem != null
                    ? Icons.info_outline_rounded
                    : active
                    ? Icons.play_circle_outline_rounded
                    : Icons.layers_outlined,
                color: color,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  row.manifest.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (!stacked) ...[const SizedBox(width: 10), state],
            ],
          ),
          if (stacked) ...[const SizedBox(height: 6), state],
          if (details.isNotEmpty) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: compact ? 8 : 15,
              runSpacing: 5,
              children: [
                for (final d in details)
                  Text(d, style: const TextStyle(color: _muted, fontSize: 12)),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
