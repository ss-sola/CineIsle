part of 'page.dart';

class _SoundControl extends StatelessWidget {
  const _SoundControl({
    required this.s,
    required this.inline,
    required this.onDrag,
    required this.onOpen,
  });
  final PlaybackSession s;
  final bool inline;
  final ValueChanged<bool> onDrag;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final icon = s.muted
        ? Icons.volume_off_rounded
        : s.volume < .5
        ? Icons.volume_down_rounded
        : Icons.volume_up_rounded;
    final toggle = IconButton(
      key: const Key('sound'),
      tooltip: inline
          ? s.muted
                ? '取消静音 (M)'
                : '静音 (M)'
          : '调节音量，长按静音',
      onPressed: inline ? s.toggleMute : onOpen,
      icon: Icon(icon, size: 22),
    );
    if (!inline)
      return GestureDetector(onLongPress: s.toggleMute, child: toggle);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        toggle,
        SizedBox(
          width: 110,
          child: _GainSlider(s: s, onDrag: onDrag),
        ),
      ],
    );
  }
}

class _GainSlider extends StatelessWidget {
  const _GainSlider({required this.s, required this.onDrag});
  final PlaybackSession s;
  final ValueChanged<bool> onDrag;
  @override
  Widget build(BuildContext context) => SliderTheme(
    data: SliderTheme.of(context).copyWith(
      trackHeight: 3,
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
    ),
    child: Slider(
      key: const Key('volume-level'),
      value: s.volume,
      label: '${(s.volume * 100).round()}%',
      activeColor: _accent,
      inactiveColor: Colors.white30,
      semanticFormatterCallback: (v) => '音量 ${(v * 100).round()}%',
      onChangeStart: (_) => onDrag(true),
      onChanged: s.setVolume,
      onChangeEnd: (_) => onDrag(false),
    ),
  );
}

class _AutoNextButton extends StatelessWidget {
  const _AutoNextButton(this.s, {this.dense = false});
  final PlaybackSession s;
  final bool dense;
  @override
  Widget build(BuildContext context) => Semantics(
    toggled: s.autoNext,
    child: TextButton.icon(
      key: const Key('auto-next'),
      onPressed: () => s.setAutoNext(!s.autoNext),
      icon: Icon(
        s.autoNext ? Icons.toggle_on_rounded : Icons.toggle_off_rounded,
        size: 26,
      ),
      label: Text(dense ? '连播' : '自动连播', maxLines: 1),
      style: TextButton.styleFrom(
        foregroundColor: s.autoNext ? _accent : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        minimumSize: const Size(66, 42),
      ),
    ),
  );
}

class _NextCard extends StatelessWidget {
  const _NextCard(this.s);
  final PlaybackSession s;
  @override
  Widget build(BuildContext context) {
    final next = s.autoNextEpisode;
    if (next == null || s.advanceSeconds == null)
      return const SizedBox.shrink();
    return Center(
      child: Material(
        color: const Color(0xf3132333),
        borderRadius: BorderRadius.circular(14),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 326),
          child: Row(
            children: [
              const SizedBox(width: 14),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    '${s.advanceSeconds} 秒后播放 · ${next.title}',
                    key: const Key('up-next'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              TextButton(
                key: const Key('play-up-next'),
                onPressed: s.next,
                style: TextButton.styleFrom(
                  foregroundColor: _accent,
                  minimumSize: const Size(52, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: const Text('立即播放'),
              ),
              IconButton(
                key: const Key('cancel-up-next'),
                tooltip: '本次不连播',
                onPressed: s.cancelAdvance,
                icon: const Icon(Icons.close_rounded, size: 19),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Refresh the tiny badge independently of the texture and the controls.
class _RateIndicator extends StatefulWidget {
  const _RateIndicator({required this.session, required this.quiet});
  final PlaybackSession session;
  final bool quiet;
  @override
  State<_RateIndicator> createState() => _RateIndicatorState();
}

class _RateIndicatorState extends State<_RateIndicator> {
  late final Timer _timer;
  String _label = '';
  String? _progress;
  String? _downloadProgress() {
    final d = widget.session.currentDownload;
    if (d == null) return null;
    final total = d.total ?? 0;
    final fraction = total > 0
        ? d.bytes / total
        : d.partCount > 0
        ? d.partsDone / d.partCount
        : null;
    return fraction == null
        ? '边下边播'
        : '边下边播 ${(fraction * 100).floor().clamp(0, 100)}%';
  }

  @override
  void initState() {
    super.initState();
    _label = ReceiveRate.format(widget.session.bytesPerSecond);
    _progress = _downloadProgress();
    _timer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted || !TickerMode.valuesOf(context).enabled) return;
      final value = ReceiveRate.format(widget.session.bytesPerSecond);
      final progress = _downloadProgress();
      if (value != _label || progress != _progress) {
        setState(() {
          _label = value;
          _progress = progress;
        });
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: Semantics(
        label: '当前视频接收速度 $_label${_progress == null ? '' : '，$_progress'}',
        excludeSemantics: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: widget.quiet
                ? const Color(0x81030b15)
                : const Color(0xa3122030),
            borderRadius: BorderRadius.circular(8),
          ),
          child: SizedBox(
            width: 90,
            height: _progress == null || widget.quiet ? 27 : 42,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.south_rounded,
                        size: 14,
                        color: widget.quiet ? Colors.white70 : _accent,
                      ),
                      const SizedBox(width: 4),
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            _label,
                            key: const Key('network-rate'),
                            maxLines: 1,
                            style: TextStyle(
                              color: widget.quiet
                                  ? Colors.white70
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_progress != null && !widget.quiet)
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _progress!,
                        key: const Key('downloading-progress'),
                        maxLines: 1,
                        style: const TextStyle(
                          color: _accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
