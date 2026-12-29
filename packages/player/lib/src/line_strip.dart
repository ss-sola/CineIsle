import 'package:cineisle_core/cineisle_core.dart';
import 'package:material_ui/material_ui.dart';

/// Stays inside the rotated player so presses and scroll gestures also work
/// on phones with system rotation locked.
class LineStrip extends StatefulWidget {
  const LineStrip({
    super.key,
    required this.lines,
    required this.selected,
    required this.onSelect,
    required this.loading,
    this.timings = const {},
    this.onTest,
  });
  final List<PlayLine> lines;
  final PlayLine selected;
  final bool loading;
  final Map<String, LineTiming> timings;
  final ValueChanged<PlayLine>? onTest;
  final ValueChanged<PlayLine> onSelect;

  @override
  State<LineStrip> createState() => _LineStripState();
}

class _LineStripState extends State<LineStrip> {
  static const _mint = Color(0xff7ae5ce);
  double _extent = 80;
  static const _arrow = 32.0;
  final _scroll = ScrollController();
  double? _width;

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final p = _scroll.position;
      final i = widget.lines.indexWhere((l) => l.id == widget.selected.id);
      if (i < 0) return;
      final left = i * _extent;
      if (left >= p.pixels && left + _extent <= p.pixels + p.viewportDimension)
        return;
      final target = left + (_extent - p.viewportDimension) / 2;
      _scroll.jumpTo(target.clamp(0.0, p.maxScrollExtent));
    });
  }

  @override
  void didUpdateWidget(LineStrip old) {
    super.didUpdateWidget(old);
    if (old.selected.id != widget.selected.id) _reveal();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Widget _button(int i) {
    final line = widget.lines[i];
    final chosen = widget.selected.id == line.id;
    final name = '线路 ${i + 1}';
    final time = widget.timings[line.id];
    return Padding(
      padding: const EdgeInsets.only(right: 6, top: 3, bottom: 3),
      child: Semantics(
        selected: chosen,
        child: Tooltip(
          message:
              '$name · ${line.episodes.length} 集'
              '${time == null ? '' : ' · ${time.sameEpisode ? '本集' : '第${time.number}集'}首帧 ${time.duration}'}'
              '${widget.onTest == null ? '' : ' · 长按测速'}',
          child: TextButton(
            key: ValueKey('player-line-${line.id}'),
            style: TextButton.styleFrom(
              foregroundColor: chosen ? _mint : const Color(0xffc7d5e8),
              backgroundColor: chosen
                  ? const Color(0xff163b40)
                  : const Color(0xff19283a),
              padding: const EdgeInsets.symmetric(horizontal: 5),
              shape: RoundedRectangleBorder(
                side: BorderSide(
                  color: chosen ? const Color(0xff43877e) : Colors.transparent,
                ),
                borderRadius: BorderRadius.circular(9),
              ),
            ),
            onPressed: () => widget.onSelect(line),
            onLongPress: widget.onTest == null
                ? null
                : () => widget.onTest!(line),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (chosen && _extent >= 72) ...[
                          Icon(
                            widget.loading
                                ? Icons.hourglass_top_rounded
                                : Icons.check_rounded,
                            size: 15,
                          ),
                          const SizedBox(width: 3),
                        ],
                        Text(
                          name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (time != null)
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '${time.sameEpisode ? '' : '上次 '}${time.duration}',
                      key: ValueKey('player-time-${line.id}'),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color:
                            !time.available || isSlowFirstFrame(time.frameMs!)
                            ? const Color(0xffffc28c)
                            : null,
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

  Widget _step(int direction) => SizedBox(
    width: _arrow,
    child: IconButton(
      padding: EdgeInsets.zero,
      tooltip: direction < 0 ? '向前查看线路' : '向后查看线路',
      icon: Icon(
        direction < 0
            ? Icons.chevron_left_rounded
            : Icons.chevron_right_rounded,
        size: 21,
      ),
      onPressed: () {
        if (!_scroll.hasClients) return;
        final p = _scroll.position;
        final page = (p.viewportDimension / _extent).floor().clamp(
          1,
          widget.lines.length,
        );
        _scroll.animateTo(
          (p.pixels + direction * _extent * page).clamp(0.0, p.maxScrollExtent),
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
        );
      },
    ),
  );
  @override
  Widget build(BuildContext context) => SizedBox(
    height: widget.timings.isEmpty ? 44 : 60,
    child: LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth != _width) {
          _width = c.maxWidth;
          _reveal();
        }
        // Fit up to six lines across the normal desktop panel. On smaller
        // screens show complete tabs only, with arrows for the next page.
        final minimum = MediaQuery.textScalerOf(context).scale(13) > 15
            ? 76.0
            : 62.0;
        final arrows = widget.lines.length * minimum > c.maxWidth;
        final available = arrows ? c.maxWidth - 2 * _arrow : c.maxWidth;
        final count = arrows
            ? (available / minimum).floor().clamp(1, widget.lines.length)
            : widget.lines.length;
        _extent = (available / count).clamp(48.0, 90.0);
        return Row(
          children: [
            if (arrows) _step(-1),
            Expanded(
              child: ListView.builder(
                primary: false,
                itemCount: widget.lines.length,
                itemExtent: _extent,
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                itemBuilder: (_, i) => _button(i),
              ),
            ),
            if (arrows) _step(1),
          ],
        );
      },
    ),
  );
}
