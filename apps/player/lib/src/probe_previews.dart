import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'speed_probe.dart';

/// Every active decoder needs its own attached surface for first-frame
/// detection. Keep these outside the lazily built, scrollable line list.
class ProbePreviews extends StatelessWidget {
  const ProbePreviews(this.probe, {super.key, required this.maxHeight});
  final SourceSpeedProbe probe;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final items = probe.previews;
    if (items.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        const gap = 5.0;
        final width = math.min(
          maxHeight * 16 / 9,
          math.max(
            0.0,
            (constraints.maxWidth - gap * (items.length - 1)) / items.length,
          ),
        );
        return Row(
          mainAxisSize: MainAxisSize.min,
          spacing: gap,
          children: [
            for (final (:row, :session) in items)
              SizedBox(
                key: ObjectKey(session),
                width: width,
                height: width * 9 / 16,
                child: Tooltip(
                  message: row.target.selection == null
                      ? row.manifest.name
                      : '线路 ${row.line}',
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: ColoredBox(
                      color: Colors.black,
                      child: ListenableBuilder(
                        listenable: session,
                        builder: (context, _) {
                          final backend = session.preparing ?? session.visible;
                          return Stack(
                            fit: StackFit.expand,
                            children: [
                              if (backend != null)
                                KeyedSubtree(
                                  key: ObjectKey(backend),
                                  child: IgnorePointer(
                                    child: backend.buildSurface(),
                                  ),
                                ),
                              if (backend?.hasVisualFrame != true)
                                ColoredBox(
                                  color: const Color(0xff1f3045),
                                  child: Center(
                                    child: width < 55
                                        ? const Icon(
                                            Icons.volume_off_rounded,
                                            size: 12,
                                            color: Color(0xff91b6de),
                                          )
                                        : Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 4,
                                            ),
                                            child: Text(
                                              row.target.selection == null
                                                  ? row.manifest.name
                                                  : '线路 ${row.line}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 12,
                                                color: Color(0xffa9b9cf),
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
