part of 'shell.dart';

/// Let the horizon fill an empty library, then leave room for the user's
/// actual resume row. No network artwork or recommendation data on startup.
class _SearchHero extends StatelessWidget {
  const _SearchHero({
    required this.compact,
    required this.app,
    required this.search,
    required this.enable,
    required this.availableHeight,
    required this.hasRecent,
    required this.filter,
    required this.onFilter,
  });
  final bool compact, hasRecent;
  final String? filter;
  final ValueChanged<String?> onFilter;
  final double availableHeight;
  final CineIsleController app;
  final Widget search;
  final VoidCallback enable;

  @override
  Widget build(BuildContext context) {
    final enabled = app.sources.where((s) => s.enabled);
    return LayoutBuilder(
      builder: (context, bounds) {
        final w = bounds.maxWidth;
        final portrait = w < 565;
        final roomy = !hasRecent && availableHeight > 365;
        final maxHeight = portrait
            ? (w * 1.96).clamp(450.0, 830.0)
            : (w * .63).clamp(340.0, 760.0);
        final narrowHeight =
            availableHeight < 356 &&
            hasRecent &&
            enabled.isNotEmpty &&
            w >= 460;
        final h = narrowHeight
            ? 122.0
            : roomy
            ? (availableHeight - 5).clamp(310.0, maxHeight).toDouble()
            : portrait
            ? (w * .705).clamp(219.0, 296.0).toDouble()
            : (availableHeight * (availableHeight < 660 ? .34 : .415))
                  .clamp(206.0, (w * .295).clamp(230.0, 405.0))
                  .toDouble();
        final textSize = portrait
            ? (w * .089).clamp(25.0, 39.0).toDouble()
            : (w * (roomy ? .052 : .040)).clamp(31.0, 62.0).toDouble();
        final pad = (w * (portrait ? .052 : .056)).clamp(16.0, 80.0).toDouble();
        final showScope = enabled.isNotEmpty;
        final title = FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(
              children: const [
                TextSpan(text: '今天看什么'),
                TextSpan(
                  text: '？',
                  style: TextStyle(color: _accent),
                ),
              ],
            ),
            style: TextStyle(
              color: const Color(0xfff6f9ff),
              fontSize: textSize,
              fontWeight: FontWeight.w700,
              height: 1.2,
              letterSpacing: textSize * .035,
              shadows: const [
                Shadow(
                  color: Color(0x5c061328),
                  blurRadius: 24,
                  offset: Offset(0, 4),
                ),
              ],
            ),
          ),
        );
        return RepaintBoundary(
          child: ClipRRect(
            key: const Key('home-horizon'),
            borderRadius: BorderRadius.circular(compact ? 20 : 26),
            child: Stack(
              children: [
                Positioned.fill(
                  child: Image.asset(
                    'assets/isle.webp',
                    package: 'cineisle_ui',
                    fit: BoxFit.cover,
                    alignment: portrait
                        ? (roomy
                              ? const Alignment(.56, -.12)
                              : const Alignment(.39, -.12))
                        : const Alignment(.48, -.12),
                    excludeFromSemantics: true,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: portrait
                          ? LinearGradient(
                              begin: Alignment.bottomCenter,
                              end: Alignment.topCenter,
                              colors: const [
                                Color(0xf2081324),
                                Color(0x9b0a1526),
                                Color(0x030b1528),
                              ],
                              stops: roomy
                                  ? const [0, .26, .57]
                                  : const [0, .50, .81],
                            )
                          : const LinearGradient(
                              begin: Alignment.centerLeft,
                              end: Alignment.centerRight,
                              colors: [
                                Color(0xab030d20),
                                Color(0x6d031428),
                                Color(0x00081834),
                              ],
                              stops: [0, .31, .71],
                            ),
                    ),
                  ),
                ),
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(compact ? 20 : 26),
                      border: Border.all(color: const Color(0x1caddbff)),
                    ),
                  ),
                ),
                Container(
                  width: w,
                  constraints: BoxConstraints(minHeight: h),
                  padding: EdgeInsets.fromLTRB(
                    pad,
                    narrowHeight
                        ? 11
                        : portrait
                        ? 14
                        : 18,
                    pad,
                    narrowHeight
                        ? 6
                        : portrait && roomy
                        ? (h * .065).clamp(19.0, 50.0).toDouble()
                        : portrait
                        ? 10
                        : 18,
                  ),
                  alignment: portrait
                      ? Alignment.bottomLeft
                      : const Alignment(-1, .03),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: portrait
                          ? w
                          : (w * .495).clamp(295.0, 690.0).toDouble(),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!narrowHeight) ...[
                          title,
                          SizedBox(
                            height: compact
                                ? 12
                                : roomy
                                ? 26
                                : 17,
                          ),
                        ],
                        if (enabled.isNotEmpty)
                          search
                        else
                          FilledButton.icon(
                            key: const Key('enable-sources'),
                            onPressed: enable,
                            icon: const Icon(Icons.add_rounded),
                            label: Text(app.sources.isEmpty ? '添加片源' : '启用片源'),
                          ),
                        if (showScope) ...[
                          SizedBox(
                            height: narrowHeight
                                ? 3
                                : portrait
                                ? 5
                                : 10,
                          ),
                          _HomeScope(
                            sources: enabled.toList(),
                            active: filter,
                            choose: onFilter,
                            manage: enable,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Suggestions come exclusively from this device's library. Typing never
/// transmits a query until the user submits a search.
class _SearchField extends StatefulWidget {
  const _SearchField({
    required this.app,
    required this.compact,
    required this.editor,
    required this.focus,
    required this.submit,
    required this.hero,
  });
  final CineIsleController app;
  final bool compact;
  final TextEditingController editor;
  final FocusNode focus;
  final ValueChanged<String> submit;
  final bool hero;
  @override
  State<_SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<_SearchField> {
  final _overlay = OverlayPortalController();
  final _target = LayerLink();
  final _box = GlobalKey();
  int _highlight = -1;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(_SearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focus != oldWidget.focus) {
      oldWidget.focus.removeListener(_focusChanged);
      widget.focus.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.focus.removeListener(_focusChanged);
    super.dispose();
  }

  List<String> get _options {
    final q = widget.editor.text.trim().toLowerCase();
    final titles = <String>{};
    final enabled = widget.app.sources
        .where((s) => s.enabled)
        .map((s) => s.id)
        .toSet();
    for (final item in widget.app.history.followedBy(widget.app.favorites)) {
      if (enabled.contains(item.sourceId) &&
          item.title.toLowerCase().contains(q))
        titles.add(item.title);
      if (titles.length >= 4) break;
    }
    return titles.toList();
  }

  void _focusChanged() {
    if (!mounted) return;
    _update();
  }

  void _update() {
    setState(() => _highlight = -1);
    if (widget.focus.hasFocus && _options.isNotEmpty) {
      _overlay.show();
    } else {
      _overlay.hide();
    }
  }

  void _submit(String value) {
    final options = _options;
    final selected =
        _overlay.isShowing && _highlight >= 0 && _highlight < options.length
        ? options[_highlight]
        : value;
    _overlay.hide();
    widget.submit(selected);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || !_overlay.isShowing)
      return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      _overlay.hide();
      setState(() => _highlight = -1);
      return KeyEventResult.handled;
    }
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp)
      return KeyEventResult.ignored;
    final n = _options.length;
    if (n == 0) return KeyEventResult.ignored;
    setState(() {
      _highlight = key == LogicalKeyboardKey.arrowDown
          ? (_highlight + 1) % n
          : _highlight < 0
          ? n - 1
          : (_highlight - 1 + n) % n;
    });
    return KeyEventResult.handled;
  }

  Widget _suggestions(BuildContext context, double width) {
    final options = _options;
    if (options.isEmpty) return const SizedBox.shrink();
    final media = MediaQuery.of(context);
    final box = _box.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return const SizedBox.shrink();
    final pos = box.localToGlobal(Offset.zero);
    final below =
        media.size.height -
        media.viewInsets.bottom -
        pos.dy -
        box.size.height -
        12;
    final above = pos.dy - media.padding.top - 12;
    final up = below < 144 && above > below;
    final room = (up ? above : below).clamp(0.0, 242.0).toDouble();
    if (room < 52) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.topLeft,
      child: CompositedTransformFollower(
        link: _target,
        showWhenUnlinked: false,
        targetAnchor: up ? Alignment.topLeft : Alignment.bottomLeft,
        followerAnchor: up ? Alignment.bottomLeft : Alignment.topLeft,
        offset: Offset(0, up ? -7 : 7),
        child: TextFieldTapRegion(
          child: Material(
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            color: const Color(0xff152031),
            elevation: 8,
            child: Container(
              width: width,
              constraints: BoxConstraints(maxHeight: room),
              child: ListView(
                primary: false,
                shrinkWrap: true,
                padding: const EdgeInsets.all(6),
                children: [
                  for (int i = 0; i < options.length; i++)
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: () {
                        _overlay.hide();
                        widget.submit(options[i]);
                      },
                      child: Ink(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          color: i == _highlight
                              ? const Color(0xff293951)
                              : null,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.history,
                                size: 18,
                                color: _secondary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  options[i],
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const Icon(
                                Icons.chevron_right,
                                size: 16,
                                color: _secondary,
                              ),
                            ],
                          ),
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

  @override
  Widget build(BuildContext context) {
    final compact = widget.compact;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return CompositedTransformTarget(
          link: _target,
          child: OverlayPortal(
            controller: _overlay,
            overlayChildBuilder: (context) => _suggestions(context, width),
            child: AnimatedContainer(
              duration: _motion(context),
              curve: Curves.easeOut,
              key: _box,
              padding: EdgeInsets.fromLTRB(compact ? 12 : 17, 5, 5, 5),
              decoration: BoxDecoration(
                color: widget.hero
                    ? const Color(0xe10c1c31)
                    : const Color(0xff101b2b),
                borderRadius: BorderRadius.circular(compact ? 15 : 18),
                border: Border.all(
                  color: widget.focus.hasFocus
                      ? _accent
                      : widget.hero
                      ? const Color(0x59c9def5)
                      : const Color(0x35496485),
                ),
                boxShadow: [
                  if (widget.hero)
                    const BoxShadow(
                      color: Color(0x31000716),
                      blurRadius: 24,
                      offset: Offset(0, 8),
                    ),
                  if (widget.focus.hasFocus)
                    const BoxShadow(
                      color: Color(0x257ae5ce),
                      blurRadius: 16,
                      spreadRadius: 1,
                    ),
                ],
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.search_rounded,
                    size: compact ? 20 : 23,
                    color: widget.focus.hasFocus
                        ? _accent
                        : const Color(0xffc9d5e6),
                  ),
                  SizedBox(width: compact ? 8 : 13),
                  Expanded(
                    child: Focus(
                      canRequestFocus: false,
                      onKeyEvent: _key,
                      child: TextField(
                        key: const Key('keyword'),
                        focusNode: widget.focus,
                        controller: widget.editor,
                        style: const TextStyle(color: _ink, fontSize: 16),
                        textInputAction: TextInputAction.search,
                        onChanged: (_) => _update(),
                        onTap: _update,
                        onTapOutside: (_) => widget.focus.unfocus(),
                        onEditingComplete: () {},
                        onSubmitted: _submit,
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: '搜索片名',
                          hintStyle: TextStyle(color: Color(0xffb6c4d7)),
                          border: InputBorder.none,
                          contentPadding: EdgeInsets.symmetric(vertical: 12),
                        ),
                      ),
                    ),
                  ),
                  if (widget.editor.text.isNotEmpty && width >= 280)
                    IconButton(
                      key: const Key('clear-query'),
                      tooltip: '清除输入',
                      style: IconButton.styleFrom(
                        minimumSize: const Size(34, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () {
                        widget.editor.clear();
                        widget.focus.requestFocus();
                        _update();
                      },
                      icon: const Icon(Icons.close_rounded, size: 18),
                    )
                  else if (!compact && width > 400 && !widget.focus.hasFocus)
                    Container(
                      margin: const EdgeInsets.only(right: 12),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _line),
                      ),
                      child: const Text(
                        '/',
                        style: TextStyle(color: _secondary, fontSize: 13),
                      ),
                    ),
                  FilledButton(
                    key: const Key('submit-search'),
                    onPressed: () => _submit(widget.editor.text),
                    style: FilledButton.styleFrom(
                      textStyle: Theme.of(context).textTheme.labelLarge
                          ?.copyWith(
                            fontSize: compact ? 14 : 16,
                            fontWeight: FontWeight.w600,
                          ),
                      minimumSize: Size(
                        compact
                            ? 62
                            : widget.hero
                            ? 96
                            : 84,
                        compact
                            ? 43
                            : widget.hero
                            ? 49
                            : 43,
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('搜索'),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _SearchProgress extends StatelessWidget {
  const _SearchProgress({
    required this.pending,
    required this.compact,
    required this.hasResults,
  });
  final List<UiSource> pending;
  final bool compact, hasResults;
  @override
  Widget build(BuildContext context) {
    final waiting = '正在搜索 ${pending.map((s) => s.name).join('、')}';
    final reduce = MediaQuery.disableAnimationsOf(context);
    if (hasResults)
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 16,
              child: reduce
                  ? const Icon(Icons.search_rounded, size: 16, color: _accent)
                  : const CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                waiting,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: _secondary),
              ),
            ),
          ],
        ),
      );
    return Semantics(
      liveRegion: true,
      child: Container(
        key: const Key('search-pending'),
        width: double.infinity,
        clipBehavior: Clip.antiAlias,
        margin: const EdgeInsets.only(bottom: 14),
        decoration: BoxDecoration(
          color: _surface,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Stack(
          children: [
            Positioned.fill(
              child: Image.asset(
                'assets/isle.webp',
                package: 'cineisle_ui',
                fit: BoxFit.cover,
                excludeFromSemantics: true,
                alignment: const Alignment(.65, -.2),
              ),
            ),
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      const Color(0xff0d1e33),
                      const Color(0xd8142b44),
                      Color(compact ? 0xad0f1c2e : 0x230f1c2e),
                    ],
                    stops: const [0, .47, 1],
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 19 : 32,
                vertical: compact ? 26 : 40,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.manage_search_rounded,
                        size: 24,
                        color: _accent,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          waiting,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: compact ? 14 : 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 18),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 395),
                    child: LinearProgressIndicator(
                      value: reduce ? 0 : null,
                      minHeight: 3,
                      backgroundColor: Colors.white24,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
