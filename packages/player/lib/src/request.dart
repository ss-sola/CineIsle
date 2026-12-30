import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:flutter/widgets.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart'
    show DownloadPlayback, OfflineHlsVault;

/// Persist IDs and progress only; temporary media URLs never enter this value.
@immutable
class PlaybackProgress {
  const PlaybackProgress({
    required this.videoId,
    required this.lineId,
    required this.episodeId,
    required this.position,
    required this.duration,
    required this.completed,
  });

  final String videoId;
  final String lineId;
  final String episodeId;
  final Duration position;
  final Duration duration;
  final bool completed;

  int get positionMs => position.inMilliseconds;
  int get durationMs => duration.inMilliseconds;
}

enum PlayerSignal {
  firstFrame,
  seekFinished,
  headphonePause,
  failed,
  minimized,
  restored,
}

typedef ScreenModeCallback = Future<void> Function(bool fullscreen);

/// This request owns one playback route. The source is required for remote
/// content even when [resolve] is provided, so its manifest remains enforceable.
/// [localFile] may return only a trusted host-owned file URI (null = online).
class PlayerRequest {
  const PlayerRequest({
    required this.detail,
    required this.lineId,
    required this.episodeId,
    this.source,
    this.resolve,
    this.resolveLine,
    this.localOnLine,
    this.downloadFor,
    this.cancelResolve,
    this.prepareAlternative,
    this.cancelPreparation,
    this.preferences = const PlaybackPreferences(),
    this.onPreferences,
    this.prepareNext,
    this.preparedMedia,
    this.canPrepare,
    this.lineRating,
    this.lineTimings,
    this.onLineUnavailable,
    this.measureLines,
    this.manualLine = false,
    this.onDownloadLine,
    this.probe = false,
    this.automaticLines = true,
    this.localFile,
    this.hlsVault,
    this.startAt = Duration.zero,
    this.savedDuration = Duration.zero,
    this.preview = false,
    this.builtIn = false,
    this.segmentOrigins = const [],
    this.replicaFor,
    this.previewCover,
    this.onProgress,
    this.onSignal,
    this.diagnostics,
    this.onPlaybackPriority,
    this.onAttempt,
    this.onDownload,
    this.onChallenge,
    this.requestAnother,
    this.network = 'unknown',
    this.quality = 'auto',
    this.startedAt,
    this.onScreenMode,
    this.captionWidth = 0,
    this.dragRegion,
    this.sourceId,
    this.onEpisodeChanged,
    this.onActiveMedia,
  });

  final VideoDetail detail;
  final String lineId;
  final String episodeId;
  final SourceProvider? source;
  final String? sourceId;
  final Future<MediaTarget> Function(Episode)? resolve;

  /// Resolve from the actual line chosen for this attempt, including recovery.
  final Future<MediaTarget> Function(PlayLine, Episode)? resolveLine;
  final Future<Uri?> Function(PlayLine, Episode)? localOnLine;

  /// Host-only access to the exact episode. Never supplied by a plugin.
  final DownloadPlayback Function(PlayLine, Episode)? downloadFor;
  final VoidCallback? cancelResolve, cancelPreparation;
  final void Function(PlayLine, Episode)? prepareAlternative;
  final PlaybackPreferences preferences;
  final ValueChanged<PlaybackPreferences>? onPreferences;
  final void Function(PlayLine, Episode)? prepareNext;
  final Future<MediaTarget?> Function(PlayLine, Episode)? preparedMedia;
  final bool Function()? canPrepare;
  final SpeedBadge? Function(String lineId, bool warm)? lineRating;
  final bool manualLine;
  final Map<String, LineTiming> Function(LineChoice)? lineTimings;
  final ValueChanged<LineChoice>? onLineUnavailable;
  final Future<PlayLine?> Function(
    BuildContext context,
    LineChoice selected,
    bool fullscreen,
    String? single,
  )?
  measureLines;

  /// Keep the next-episode countdown suspended while a picker is open.
  final FutureOr<void> Function(BuildContext, PlayLine, Episode)?
  onDownloadLine;

  /// A diagnostic playback stays muted, tries exactly one line and never
  /// generates progress, callbacks to episode history or speed badge samples.
  final bool probe, automaticLines;
  final OfflineHlsVault? hlsVault;
  final Future<Uri?> Function(Episode)? localFile;
  final Duration startAt;

  /// Duration stored alongside [startAt] for this episode and line.
  final Duration savedDuration;

  /// Preview mode cannot access the network or contribute speed samples.
  final bool preview;

  /// Host trust flag. Never set by a manifest or plugin response.
  final bool builtIn;
  final List<String> segmentOrigins;
  final Uri? Function(Uri)? replicaFor;
  final Widget? previewCover;
  final ValueChanged<PlaybackProgress>? onProgress;
  final void Function(PlayerSignal signal, int? value, String? error)? onSignal;
  final RuntimeTrace? diagnostics;
  final ValueChanged<bool>? onPlaybackPriority;
  final ValueChanged<Map<String, dynamic>>? onAttempt;
  final ValueChanged<Episode>? onEpisodeChanged;

  /// Report the validated selection after promotion, never a probe or
  /// speculative candidate. The host may reuse it for an explicit save.
  final void Function(PlayLine, Episode, MediaTarget?)? onActiveMedia;
  final void Function(BuildContext, Episode)? onDownload;

  /// Called only after an explicit user action. true requests one retry.
  final Future<bool> Function(BuildContext, SourceException)? onChallenge;
  final ValueChanged<int?>? requestAnother;
  final String network;
  final String quality;
  final Stopwatch? startedAt;
  final ScreenModeCallback? onScreenMode;
  final double captionWidth;
  final Widget Function(Widget)? dragRegion;
}
