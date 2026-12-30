import 'dart:async';

enum LogLevel { debug, info, warning, error }

enum LogSection { playback, download, source, network, system }

/// Fixed event identifiers across plugins, the HTTP gateway and worker tasks.
/// A provider cannot supply a logger, free-form message or field names.
enum RuntimeStage {
  started(LogSection.system),
  startupFailed(LogSection.system),
  flutterError(LogSection.system),
  uncaughtError(LogSection.system),
  storageError(LogSection.system),
  wifi(LogSection.network),
  mobile(LogSection.network),
  ethernet(LogSection.network),
  otherNetwork(LogSection.network),
  offline(LogSection.network),
  sourceHttp(LogSection.network),
  playlist(LogSection.network),
  mediaSegment(LogSection.network),
  mediaFile(LogSection.network),
  keyRequest(LogSection.network),
  subtitleRequest(LogSection.network),
  segmentRetry(LogSection.network),
  partialRead(LogSection.network),
  gatewayFailure(LogSection.network),
  search(LogSection.source),
  searchFailed(LogSection.source),
  detail(LogSection.source),
  resolve(LogSection.source),
  lineStart(LogSection.playback),
  lineSwitch(LogSection.playback),
  decoder(LogSection.playback),
  backendError(LogSection.playback),
  playbackError(LogSection.playback),
  firstFrame(LogSection.playback),
  localPlayback(LogSection.playback),
  waitingFrame(LogSection.playback),
  stall(LogSection.playback),
  recovered(LogSection.playback),
  seek(LogSection.playback),
  seekFailed(LogSection.playback),
  downloadHit(LogSection.playback),
  onlineFallback(LogSection.playback),
  downloadResolve(LogSection.download),
  downloadPlan(LogSection.download),
  segmentFailed(LogSection.download),
  fragmentRetry(LogSection.download),
  downloadRefresh(LogSection.download),
  assembling(LogSection.download),
  downloaded(LogSection.download),
  stored(LogSection.download),
  downloadFailed(LogSection.download),
  checkpointFailed(LogSection.download),
  fileCheck(LogSection.download),
  waitingWifi(LogSection.download),
  resumed(LogSection.download);

  const RuntimeStage(this.section);
  final LogSection section;
}

enum MediaFormat { hls, mp4, dash, local }

enum DecoderKind { media3, mediaKit, other }

/// Short-lived context. A trace follows one logical attempt even as async
/// callbacks or standby lines change. Data is sanitized at the host sink.
final class RuntimeTrace {
  RuntimeTrace(this._sink, {this.line});
  final void Function(RuntimeEvent event) _sink;
  final int? line;
  static final _key = Object();
  static RuntimeTrace? get current => Zone.current[_key] as RuntimeTrace?;
  T run<T>(T Function() work) => runZoned(work, zoneValues: {_key: this});
  RuntimeTrace forLine(int n) => RuntimeTrace(_sink, line: n);

  void record(
    RuntimeStage stage, {
    LogLevel level = LogLevel.info,
    String? code,
    int? ms,
    int? status,
    int? part,
    int? total,
    int? bytes,
    int? retry,
    int? value,
    int? nativeCode,
    MediaFormat? format,
    DecoderKind? decoder,
    Object? error,
    StackTrace? stack,
  }) {
    // Reporting must never interrupt playback, including at shutdown.
    try {
      _sink(RuntimeEvent(stage, level,
          code: code,
          line: line,
          ms: ms,
          status: status,
          part: part,
          total: total,
          bytes: bytes,
          retry: retry,
          value: value,
          nativeCode: nativeCode,
          format: format,
          decoder: decoder,
          errorType: error?.runtimeType.toString(),
          stack: stack));
    } catch (_) {}
  }
}

final class RuntimeEvent {
  const RuntimeEvent(
    this.stage,
    this.level, {
    this.code,
    this.line,
    this.ms,
    this.status,
    this.part,
    this.total,
    this.bytes,
    this.retry,
    this.value,
    this.nativeCode,
    this.format,
    this.decoder,
    this.errorType,
    this.stack,
  });
  final RuntimeStage stage;
  final LogLevel level;
  final int? ms, status, line, part, total, bytes, retry, value, nativeCode;
  final String? code, errorType;
  final StackTrace? stack;
  final MediaFormat? format;
  final DecoderKind? decoder;
}
