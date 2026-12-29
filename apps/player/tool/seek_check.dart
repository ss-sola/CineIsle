part of 'windows_site_check.dart';

/// Exercise the actual slider. A new playhead alone isn't proof of recovery.
/// The first frame is kept only once video time has advanced another 350 ms.
Future<void> exerciseSeeks(String plan) async {
  final values = plan.split(',').map(int.parse).take(8);
  if (Platform.isAndroid && _settings['CINE_SITE_PICKER'] == '1') {
    await frame(760);
  }
  int number = 0;
  for (final percent in values) {
    number++;
    final old = visiblePlayer;
    if (old == null || old.failure != null || old.completed) break;
    await _revealControls();
    final slider = member('timeline')?.widget;
    if (slider is! Slider ||
        slider.max < 30000 ||
        percent < 1 ||
        percent > 99) {
      record('no-timeline');
      break;
    }
    final badge = member('network-rate')?.widget;
    record('seek-controls', {
      'net': badge is Text ? badge.data : null,
      'current': slider.value.round(),
      'buffered': slider.secondaryTrackValue?.round(),
      'duration': slider.max.round(),
    });
    if (number == 1) await shot('transport');
    final length = slider.max.toInt();
    final target = (length * percent / 100).round();
    final from = old.position.inMilliseconds;
    final oldPts = await old.presentedPosition();
    final mark = _log.length;
    slider.onChangeStart?.call(slider.value);
    for (final part in [0.45, 0.86, 1.0]) {
      final bar = member('timeline')!.widget as Slider;
      bar.onChanged?.call(from + (target - from) * part);
      await frame(100);
    }
    await frame(220);
    final release = member('timeline')!.widget as Slider;
    record('seek-start', {
      'n': number,
      'percent': percent,
      'fromMs': from,
      'targetMs': target,
      'beforePtsMs': oldPts?.inMilliseconds,
    });
    final timer = Stopwatch()..start();
    release.onChangeEnd!.call(target.toDouble());
    bool ok = false;
    int? initialMs, initialPts, nearMs;
    int? clockMs;
    var owner = old;
    var minDistance = length;
    var samples = 0, samplesReported = 0;
    while (timer.elapsedMilliseconds < 33000) {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final b = visiblePlayer;
      if (b == null) {
        if (member('retry') != null) break;
        continue;
      }
      if (b != owner) {
        owner = b;
        initialPts = initialMs = clockMs = null;
      }
      if (b.failure != null || b.completed) break;
      final time = b.position.inMilliseconds;
      if (timer.elapsedMilliseconds ~/ 1000 >= (samplesReported)) {
        samplesReported++;
        record('seek-clock', {
          'elapsed': timer.elapsedMilliseconds,
          'at': time,
          'buffering': b.buffering,
          'playing': b.playing,
          'complete': b.completed,
          'current': b == old,
        });
      }
      if ((time - target).abs() <= 2000) nearMs ??= timer.elapsedMilliseconds;
      final pts = (await b.presentedPosition())?.inMilliseconds;
      if (pts != null) {
        samples++;
        if ((pts - target).abs() < minDistance)
          minDistance = (pts - target).abs();
      }
      if (pts == null || b.buffering || !b.hasVisualFrame || !b.playing)
        continue;
      if (initialMs == null) {
        if ((pts - target).abs() > 2000 || (time - target).abs() > 2200)
          continue;
        initialMs = timer.elapsedMilliseconds;
        initialPts = pts;
        clockMs = time;
      }
      if (pts - initialPts! >= 350 && time - clockMs! >= 300) {
        ok = true;
        break;
      }
    }
    record('seek-result', {
      'n': number,
      'percent': percent,
      'settled': _log.skip(mark).any((e) => e['stage'] == 'seek-presented'),
      'ready': ok,
      'nearMs': nearMs,
      'frameMs': ok ? initialMs : null,
      'confirmMs': timer.elapsedMilliseconds,
      'firstPts': initialPts,
      'samples': samples,
      'distanceMs': samples > 0 ? minDistance : null,
      'same': old == owner,
      'afterMs': owner.position.inMilliseconds,
      'buffering': owner.buffering,
      'failed': owner.failure != null,
      'segments': _log
          .skip(mark)
          .where((e) => e['stage'] == 'request-segment')
          .length,
      'lists': _log
          .skip(mark)
          .where((e) => e['stage'] == 'request-playlist')
          .length,
    });
    if (number == 1 || !ok) {
      await _revealControls();
      await shot(ok ? 'seek-ready' : 'seek-timeout');
    }
    if (!ok) break;
    await frame(900);
  }
}

/// A muted, isolated QA run. The progress widget, presentation clock and
/// decoded frame must all cross the selected boundary on the same player.
Future<void> exerciseEdgeTimeline(int boundaryMs) async {
  await _revealControls();
  if (_settings['CINE_SITE_INLINE'] != '1') {
    await activate('fullscreen');
    await frame(650);
    await _revealControls();
  }
  final root = _root.currentContext!.findRenderObject()! as RenderBox;
  Rect bounds(String name) {
    final box = member(name)!.findRenderObject()! as RenderBox;
    return box.localToGlobal(Offset.zero, ancestor: root) & box.size;
  }

  final box = bounds('timeline');
  final slider = member('timeline')!.widget as Slider;
  final backend = visiblePlayer!;
  final full = member('episodes') != null;
  record('edge-layout', {
    'full': full,
    'height': box.height,
    'bottom': root.size.height - box.bottom,
    'sideGaps': root.size.width - box.width,
    'aboveButtons': box.bottom <= bounds('play').top + .1,
    'duration': slider.max.round(),
    'buffer': slider.secondaryTrackValue?.round(),
    'removed': _log
        .where((e) => e['stage'] == 'vod-ad-ms')
        .map((e) => e['value'])
        .toList(),
    'parts': _log
        .where((e) => e['stage'] == 'vod-ad-parts')
        .map((e) => e['value'])
        .toList(),
  });
  await shot('edge-full');
  if (full) {
    final faded = await until(() => member('edge-progress') != null, 6500);
    if (!faded) {
      final host = member('stable-video')?.widget;
      final mouse = host is Positioned ? host.child : null;
      final tap = mouse is MouseRegion ? mouse.child : null;
      if (tap is GestureDetector) tap.onTap?.call();
      await frame(180);
    }
    if (member('edge-progress') == null)
      throw StateError('Missing idle progress');
    final strip = bounds('edge-progress');
    record('idle-layout', {
      'height': strip.height,
      'bottom': root.size.height - strip.bottom,
      'sideGaps': root.size.width - strip.width,
      'hidden': member('play') == null && member('timeline') == null,
      'auto': faded,
    });
    await shot('edge-idle');
    await _revealControls();
    await frame(160);
    record('edge-restored', {
      'normal':
          member('edge-progress') == null &&
          member('timeline') != null &&
          bounds('timeline').bottom <= bounds('play').top + .1,
    });
  }
  final target = boundaryMs - 5500;
  if (target < 0 || target + 11000 > slider.max)
    throw StateError('Boundary outside movie');
  final activeSlider = member('timeline')!.widget as Slider;
  activeSlider.onChangeStart!(activeSlider.value);
  await frame(90);
  (member('timeline')!.widget as Slider).onChanged!(target.toDouble());
  await frame(190);
  await shot('edge-drag');
  (member('timeline')!.widget as Slider).onChangeEnd!(target.toDouble());
  final sw = Stopwatch()..start();
  int? start, lastPos, lastPts, lastBar, resumedMs;
  var crossed = false, backsteps = 0, samples = 0, maxGap = 0, previousMs = 0;
  while (sw.elapsed.inSeconds < 75) {
    await frame(130);
    final b = visiblePlayer;
    if (b == null || b != backend || b.failure != null) break;
    final pts = (await b.presentedPosition())?.inMilliseconds;
    final pos = b.position.inMilliseconds;
    if (pts == null || b.buffering || !b.playing || !b.hasVisualFrame) continue;
    if (start == null) {
      if ((pts - target).abs() > 1800 || (pos - target).abs() > 2000) continue;
      start = pts;
      resumedMs = sw.elapsedMilliseconds;
      previousMs = resumedMs;
    }
    await _revealControls();
    final current = member('timeline')?.widget;
    if (current is! Slider) continue;
    final bar = current.value.round();
    if (lastPos != null &&
        (pos < lastPos - 400 || pts < lastPts! - 400 || bar < lastBar! - 400))
      backsteps++;
    if (maxGap < sw.elapsedMilliseconds - previousMs)
      maxGap = sw.elapsedMilliseconds - previousMs;
    previousMs = sw.elapsedMilliseconds;
    lastPos = pos;
    lastPts = pts;
    lastBar = bar;
    samples++;
    if (samples % 8 == 1)
      record('splice-sample', {'pts': pts, 'at': pos, 'bar': bar});
    if (_log.any((e) => e['stage'] == 'seek-stalled')) break;
    if (!crossed && pts >= boundaryMs + 350 && bar >= boundaryMs) {
      crossed = true;
      await shot('edge-crossing');
    }
    if (pts >= boundaryMs + 4600 &&
        pos >= boundaryMs + 4300 &&
        bar >= boundaryMs + 4300)
      break;
  }
  await _revealControls();
  record('edge-result', {
    'start': start,
    'lastPts': lastPts,
    'lastPlayer': lastPos,
    'lastBar': lastBar,
    'resumedMs': resumedMs,
    'samples': samples,
    'crossed': crossed,
    'backsteps': backsteps,
    'maxGap': maxGap,
    'duration': backend.duration.inMilliseconds,
    'same': visiblePlayer == backend,
    'failed': backend.failure != null,
    'ok':
        crossed &&
        backsteps == 0 &&
        (lastBar ?? 0) > boundaryMs + 4000 &&
        (lastPts ?? 0) > boundaryMs + 4000 &&
        visiblePlayer == backend &&
        backend.failure == null,
  });
  await shot('edge-end');
  if (member('fullscreen') != null && member('episodes') != null)
    await activate('fullscreen');
}
