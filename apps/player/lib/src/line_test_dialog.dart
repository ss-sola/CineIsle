import 'dart:async';
import 'dart:math' as math;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';

import 'probe_previews.dart';
import 'speed_probe.dart';

const _mint = Color(0xff7ae5ce);
const _soft = Color(0xffa9b9cf);
const _amber = Color(0xffffc28c);
const _stroke = Color(0x28bed3ed);

/// The selected work is already known. Keep the original line order so that
/// a changing result cannot move another test button underneath the pointer.
class LineTestDialog extends StatefulWidget {
  const LineTestDialog({
    super.key,
    required this.probe,
    required this.detail,
    required this.selected,
    required this.timings,
    this.single,
    this.inPlayer = false,
    this.fullscreen = false,
    this.captionInset = 0,
  });
  final SourceSpeedProbe probe;
  final VideoDetail detail;
  final LineChoice selected;
  final Map<String, LineTiming> Function() timings;
  final String? single;
  final bool inPlayer, fullscreen;
  final double captionInset;
  @override
  State<LineTestDialog> createState() => _LineTestDialogState();
}

class _LineTestDialogState extends State<LineTestDialog>
    with WidgetsBindingObserver {
  SourceSpeedProbe get probe => widget.probe;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.single != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(probe.runLines(single: widget.single));
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached)
      probe.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _close([PlayLine? choice]) {
    probe.stop();
    Navigator.of(context).pop(choice);
  }

  Widget _header(bool slim) {
    final running = probe.running;
    final many = probe.targets.length > 1;
    return Row(
      children: [
        if (!slim) ...[
          const Icon(Icons.speed_rounded, color: _mint, size: 23),
          const SizedBox(width: 9),
        ],
        const Expanded(
          child: Text(
            '线路测速',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
        ),
        if (running)
          TextButton.icon(
            key: const Key('line-test-stop'),
            onPressed: probe.stop,
            icon: const Icon(Icons.stop_rounded, size: 19),
            label: const Text('停止'),
          )
        else if (many)
          FilledButton(
            key: const Key('line-test-all'),
            style: FilledButton.styleFrom(
              minimumSize: const Size(72, 38),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: () => unawaited(probe.runLines()),
            child: const Text('全部测速', style: TextStyle(fontSize: 14)),
          ),
        IconButton(
          key: const Key('line-test-close'),
          tooltip: '关闭测速',
          onPressed: () => _close(),
          icon: const Icon(Icons.close_rounded, size: 21),
        ),
      ],
    );
  }

  Widget _line(
    PlayLine line,
    int index,
    ProbeResult? row,
    LineTiming? time,
    LineChoice? best,
    bool narrow,
  ) {
    final measured = row != null && row.stage != ProbeStage.waiting;
    final busy = row != null && !row.complete && measured;
    final active = widget.selected.line.id == line.id;
    final fastest = best?.line.id == line.id && time?.available == true;
    final late = time?.frameMs != null && isSlowFirstFrame(time!.frameMs!);
    final status = row == null
        ? '未匹配同集'
        : probe.running &&
              probe.batchSize > 1 &&
              row.stage == ProbeStage.waiting
        ? '排队中'
        : busy
        ? row.stage.label
        : row.problem != null
        ? row.status
        : time != null
        ? time.available
              ? '${time.sameEpisode ? '首帧' : '第${time.number}集'} ${time.duration}${late ? ' · 缓慢' : ''}'
              : '未出画'
        : row.stage == ProbeStage.cancelled
        ? '已取消'
        : row.target.selection!.choice.episode.title;
    final color = busy
        ? _mint
        : row == null
        ? _soft
        : row.problem != null || time != null && !time.available || late
        ? _amber
        : time?.available == true
        ? _mint
        : _soft;
    final title = Row(
      children: [
        Flexible(
          child: Text(
            '线路 $index',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
          ),
        ),
        if (active) ...[
          const SizedBox(width: 6),
          const Text('当前', style: TextStyle(fontSize: 12, color: _soft)),
        ],
        if (fastest && !probe.running) ...[
          const SizedBox(width: 6),
          Text(
            '最快',
            key: ValueKey('line-best-${line.id}'),
            style: const TextStyle(
              color: _mint,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
    final message = Text(
      status,
      key: ValueKey('line-result-${line.id}'),
      maxLines: narrow ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: color, fontSize: 13, fontWeight: FontWeight.w500),
    );
    return Container(
      padding: const EdgeInsets.only(left: 13, right: 4, top: 6, bottom: 6),
      decoration: BoxDecoration(
        color: fastest ? const Color(0xff143238) : const Color(0xff182638),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: fastest ? const Color(0xff366e67) : _stroke),
      ),
      child: Row(
        children: [
          Expanded(
            child: narrow
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [title, const SizedBox(height: 4), message],
                  )
                : Row(
                    children: [
                      Expanded(child: title),
                      const SizedBox(width: 6),
                      Flexible(child: message),
                    ],
                  ),
          ),
          if (row != null)
            TextButton(
              key: ValueKey('line-test-${line.id}'),
              onPressed: probe.running
                  ? null
                  : () => unawaited(probe.runLines(single: line.id)),
              child: busy
                  ? const SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(measured || time != null ? '重测' : '测速'),
            ),
        ],
      ),
    );
  }

  Widget _status(LineChoice? best, bool short) {
    final sample = probe.rows
        .where((row) => !row.complete && row.stage != ProbeStage.waiting)
        .firstOrNull;
    final total = widget.detail.lines.length;
    final tested = probe.targets.length;
    final number = best == null
        ? null
        : widget.detail.lines.indexOf(best.line) + 1;
    final label = probe.running
        ? probe.batchSize > 1
              ? '并行测速 · ${probe.activeCount} 条进行中\n已完成 ${probe.batchCompleted} / ${probe.batchSize}'
              : '线路 ${sample?.line ?? ''} · ${sample?.stage.label ?? '准备中'}'
        : probe.interrupted
        ? '已停止 · 已完成的实测已保留'
        : best != null
        ? '下次默认优先线路 $number'
        : (tested < total ? '仅比较同一集，其他线路请先选集' : '并行静音试播，首帧包含地址解析');
    return Row(
      children: [
        if (probe.previews.isNotEmpty) ...[
          Flexible(child: ProbePreviews(probe, maxHeight: short ? 32 : 45)),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Semantics(
            liveRegion: true,
            child: Text(
              label,
              key: Key(
                probe.running
                    ? 'line-testing'
                    : probe.hasRun
                    ? 'line-tested'
                    : 'line-test-idle',
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: _soft, height: 1.4),
            ),
          ),
        ),
        if (best != null && !probe.running)
          TextButton(
            key: const Key('line-use-best'),
            onPressed: () => _close(best.line),
            child: Text(
              widget.inPlayer && best.line.id != widget.selected.line.id
                  ? '切到线路 $number'
                  : '使用最快',
            ),
          ),
      ],
    );
  }

  Widget _panel(BuildContext context, BoxConstraints size) {
    final short = size.maxHeight < 450;
    final narrow =
        size.maxWidth < 460 || MediaQuery.textScalerOf(context).scale(14) > 17;
    final rows = probe.rows;
    final lookup = {
      for (final row in rows) row.target.selection!.choice.line.id: row,
    };
    final times = widget.timings();
    final best = fastestLine(widget.detail, widget.selected, times);
    final lines = widget.detail.lines;
    final width = math.min(570.0, size.maxWidth - 24);
    final maxHeight = math.min(
      630.0,
      size.maxHeight - widget.captionInset - (short ? 12 : 36),
    );
    return Padding(
      padding: EdgeInsets.only(top: widget.captionInset),
      child: Center(
        child: Material(
          color: const Color(0xff101b2a),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: _stroke),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width, maxHeight: maxHeight),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                narrow ? 13 : 20,
                short ? 4 : 12,
                narrow ? 13 : 20,
                short ? 4 : 12,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _header(narrow),
                  Text(
                    '${widget.detail.title} · ${widget.selected.episode.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _soft, fontSize: 13),
                  ),
                  SizedBox(height: short ? 6 : 14),
                  Flexible(
                    child: ListView.separated(
                      key: const Key('line-test-list'),
                      primary: false,
                      shrinkWrap: true,
                      padding: EdgeInsets.zero,
                      itemCount: lines.length,
                      separatorBuilder: (_, i) => const SizedBox(height: 7),
                      itemBuilder: (context, i) => _line(
                        lines[i],
                        i + 1,
                        lookup[lines[i].id],
                        times[lines[i].id],
                        best,
                        narrow,
                      ),
                    ),
                  ),
                  SizedBox(height: short ? 5 : 10),
                  _status(best, short),
                  if (!short) ...[
                    const SizedBox(height: 6),
                    const Text(
                      '测速会消耗流量，不写入观看记录。结果在本机保留 24 小时，首帧超过 15 秒标为缓慢。',
                      style: TextStyle(fontSize: 12, color: _soft, height: 1.5),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (popped, _) {
      if (popped) probe.stop();
    },
    child: ListenableBuilder(
      listenable: probe,
      builder: (context, _) => LayoutBuilder(
        builder: (context, box) => RotatedBox(
          quarterTurns: widget.fullscreen && box.maxHeight > box.maxWidth
              ? 1
              : 0,
          child: LayoutBuilder(builder: _panel),
        ),
      ),
    ),
  );
}
