import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

/// Windows owns the resize frame and the taskbar title. Flutter owns the
/// interactive caption, sharing the same vertical space as the current page.
class WindowsFrame extends StatefulWidget {
  const WindowsFrame({super.key, required this.child});
  final Widget child;
  static const buttonWidth = 46.0;
  static const height = 48.0;
  static const width = buttonWidth * 3;
  static bool _enabled = false;
  static bool get enabled => _enabled;
  static final _full = ValueNotifier<bool>(false);

  static Future<void> configure() async {
    if (!Platform.isWindows) return;
    await windowManager.setTitleBarStyle(
      TitleBarStyle.hidden,
      windowButtonVisibility: false,
    );
    _enabled = true;
  }

  static Future<void> fullscreen(bool value) async {
    final previous = _full.value;
    if (value) _full.value = true;
    try {
      await windowManager.setFullScreen(value);
      _full.value = value;
    } catch (_) {
      _full.value = previous;
      rethrow;
    }
  }

  static Future<void> toggleMaximize() async {
    if (_full.value) return;
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  /// Only place this behind header controls or around non-interactive text.
  static Widget dragRegion(Widget child) {
    if (!enabled) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onPanStart: (_) {
        if (!_full.value) unawaited(windowManager.startDragging());
      },
      onDoubleTap: toggleMaximize,
      onSecondaryTap: () {
        if (!_full.value) unawaited(windowManager.popUpWindowMenu());
      },
      child: child,
    );
  }

  @override
  State<WindowsFrame> createState() => _WindowsFrameState();
}

class _WindowsFrameState extends State<WindowsFrame> with WindowListener {
  bool _maximized = false;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    unawaited(_sync());
  }

  Future<void> _sync() async {
    final value = await windowManager.isMaximized();
    if (mounted && value != _maximized) setState(() => _maximized = value);
  }

  @override
  void dispose() {
    windowManager.removeListener(this);
    super.dispose();
  }

  @override
  void onWindowMaximize() => setState(() => _maximized = true);
  @override
  void onWindowUnmaximize() => setState(() => _maximized = false);
  @override
  void onWindowRestore() => unawaited(_sync());
  @override
  void onWindowEnterFullScreen() => WindowsFrame._full.value = true;
  @override
  void onWindowLeaveFullScreen() {
    WindowsFrame._full.value = false;
    unawaited(_sync());
  }

  @override
  Widget build(BuildContext context) {
    // Keep the Navigator mounted while entering fullscreen. Replacing it
    // would also replace the active video texture.
    return ValueListenableBuilder<bool>(
      valueListenable: WindowsFrame._full,
      child: widget.child,
      builder: (context, full, child) => Stack(
        fit: StackFit.expand,
        children: [
          child!,
          if (!full)
            Positioned(
              top: 0,
              right: 0,
              child: Material(
                type: MaterialType.transparency,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _CaptionButton(
                      action: _Action.minimize,
                      onPressed: windowManager.minimize,
                    ),
                    _CaptionButton(
                      action: _maximized ? _Action.restore : _Action.maximize,
                      onPressed: WindowsFrame.toggleMaximize,
                    ),
                    _CaptionButton(
                      action: _Action.close,
                      onPressed: windowManager.close,
                    ),
                  ],
                ),
              ),
            ),
          if (!full && !_maximized)
            // TitleBarStyle.hidden retains native hit testing on the other
            // edges. Restore just the missing top edge and both corners.
            const Positioned(
              left: 0,
              top: 0,
              right: 0,
              height: 4,
              child: Row(
                children: [
                  SizedBox(
                    width: 8,
                    child: _ResizeStrip(
                      ResizeEdge.topLeft,
                      SystemMouseCursors.resizeUpLeftDownRight,
                    ),
                  ),
                  Expanded(
                    child: _ResizeStrip(
                      ResizeEdge.top,
                      SystemMouseCursors.resizeUpDown,
                    ),
                  ),
                  SizedBox(
                    width: 8,
                    child: _ResizeStrip(
                      ResizeEdge.topRight,
                      SystemMouseCursors.resizeUpRightDownLeft,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ResizeStrip extends StatelessWidget {
  const _ResizeStrip(this.edge, this.cursor);
  final ResizeEdge edge;
  final MouseCursor cursor;
  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: cursor,
    child: GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      onPanStart: (_) => windowManager.startResizing(edge),
    ),
  );
}

enum _Action {
  minimize('最小化'),
  maximize('最大化'),
  restore('还原'),
  close('关闭窗口');

  const _Action(this.label);
  final String label;
}

class _CaptionButton extends StatelessWidget {
  const _CaptionButton({required this.action, required this.onPressed});
  final _Action action;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) {
    final close = action == _Action.close;
    return Semantics(
      label: action.label,
      child: SizedBox(
        width: WindowsFrame.buttonWidth,
        height: WindowsFrame.height,
        child: TextButton(
          key: ValueKey('window-${action.name}'),
          style: ButtonStyle(
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const WidgetStatePropertyAll(EdgeInsets.zero),
            minimumSize: const WidgetStatePropertyAll(Size.zero),
            shape: const WidgetStatePropertyAll(RoundedRectangleBorder()),
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.pressed))
                return close ? const Color(0xffa51f32) : Colors.white24;
              if (states.contains(WidgetState.hovered) ||
                  states.contains(WidgetState.focused)) {
                return close
                    ? const Color(0xffc82c3f)
                    : const Color(0xff253245);
              }
              return Colors.transparent;
            }),
            overlayColor: const WidgetStatePropertyAll(Colors.transparent),
            mouseCursor: const WidgetStatePropertyAll(SystemMouseCursors.basic),
          ),
          onPressed: onPressed,
          child: CustomPaint(
            size: const Size.square(16),
            painter: _CaptionGlyph(action),
          ),
        ),
      ),
    );
  }
}

class _CaptionGlyph extends CustomPainter {
  const _CaptionGlyph(this.action);
  final _Action action;
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..style = PaintingStyle.stroke
      ..color = const Color(0xffe0e7ef)
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    switch (action) {
      case _Action.minimize:
        canvas.drawLine(const Offset(3, 8.5), const Offset(13, 8.5), ink);
      case _Action.maximize:
        canvas.drawRect(const Rect.fromLTRB(3, 3, 13, 13), ink);
      case _Action.restore:
        canvas.drawPath(
          Path()
            ..moveTo(5, 5)
            ..lineTo(5, 2.5)
            ..lineTo(13.5, 2.5)
            ..lineTo(13.5, 11)
            ..lineTo(11, 11),
          ink,
        );
        canvas.drawRect(const Rect.fromLTRB(2.5, 5, 11, 13.5), ink);
      case _Action.close:
        canvas.drawLine(const Offset(3, 3), const Offset(13, 13), ink);
        canvas.drawLine(const Offset(13, 3), const Offset(3, 13), ink);
    }
  }

  @override
  bool shouldRepaint(_CaptionGlyph oldDelegate) => action != oldDelegate.action;
}
