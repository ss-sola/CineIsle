import 'package:cineisle_core/cineisle_core.dart';
import 'package:flutter/foundation.dart';

export 'package:cineisle_core/cineisle_core.dart'
    show
        LogSection,
        LogLevel,
        RuntimeStage,
        RuntimeTrace,
        MediaFormat,
        DecoderKind;

typedef ActivityKind = RuntimeStage;

extension SectionLabel on LogSection {
  String get label => switch (this) {
    LogSection.playback => '播放',
    LogSection.network => '网络',
    LogSection.source => '片源',
    LogSection.download => '下载',
    LogSection.system => '系统',
  };
}

extension LevelLabel on LogLevel {
  String get label => switch (this) {
    LogLevel.debug => '调试',
    LogLevel.info => '信息',
    LogLevel.warning => '警告',
    LogLevel.error => '错误',
  };
}

extension StageLabel on RuntimeStage {
  String get text => switch (this) {
    RuntimeStage.started => '运行环境已初始化',
    RuntimeStage.startupFailed => '应用初始化失败',
    RuntimeStage.flutterError => 'Flutter 框架异常',
    RuntimeStage.uncaughtError => '未处理的异步异常',
    RuntimeStage.storageError => '本机数据写入失败',
    RuntimeStage.wifi => '网络可用 · Wi-Fi',
    RuntimeStage.mobile => '网络可用 · 移动数据',
    RuntimeStage.ethernet => '网络可用 · 以太网',
    RuntimeStage.otherNetwork => '网络类型变化',
    RuntimeStage.offline => '网络连接不可用',
    RuntimeStage.sourceHttp => '片源 HTTP 请求',
    RuntimeStage.playlist => '播放清单响应',
    RuntimeStage.mediaSegment => '媒体分片响应',
    RuntimeStage.mediaFile => '媒体文件响应',
    RuntimeStage.keyRequest => '播放密钥响应',
    RuntimeStage.subtitleRequest => '字幕响应',
    RuntimeStage.segmentRetry => '分片请求重试',
    RuntimeStage.partialRead => '分片中途断开，尝试续接',
    RuntimeStage.gatewayFailure => '媒体读取异常',
    RuntimeStage.search => '搜索接口响应',
    RuntimeStage.searchFailed => '搜索接口失败',
    RuntimeStage.detail => '详情接口响应',
    RuntimeStage.resolve => '播放地址解析',
    RuntimeStage.lineStart => '开始准备线路',
    RuntimeStage.lineSwitch => '切换到备用线路',
    RuntimeStage.decoder => '初始化解码器',
    RuntimeStage.backendError => '解码器异常',
    RuntimeStage.playbackError => '线路播放失败',
    RuntimeStage.firstFrame => '首帧已显示',
    RuntimeStage.localPlayback => '本地视频首帧',
    RuntimeStage.waitingFrame => '仍在等待首帧',
    RuntimeStage.stall => '缓冲停滞',
    RuntimeStage.recovered => '缓冲恢复',
    RuntimeStage.seek => '定位后画面恢复',
    RuntimeStage.seekFailed => '定位失败',
    RuntimeStage.downloadHit => '已复用下载数据',
    RuntimeStage.onlineFallback => '本地数据不足，回退在线请求',
    RuntimeStage.downloadResolve => '下载地址解析',
    RuntimeStage.downloadPlan => '分片计划就绪',
    RuntimeStage.segmentFailed => '下载分片失败',
    RuntimeStage.fragmentRetry => '重试下载分片',
    RuntimeStage.downloadRefresh => '重新获取下载地址',
    RuntimeStage.assembling => '合并并校验分片',
    RuntimeStage.downloaded => '下载校验完成',
    RuntimeStage.stored => '密文已保存，离线播放未验证',
    RuntimeStage.downloadFailed => '下载任务失败',
    RuntimeStage.checkpointFailed => '写入下载进度失败',
    RuntimeStage.fileCheck => '本地文件校验',
    RuntimeStage.waitingWifi => '等待 Wi-Fi 续传',
    RuntimeStage.resumed => 'Wi-Fi 续传已调度',
  };
}

const _knownErrors = {
  'INVALID_PLAYLIST',
  'UNSUPPORTED_MEDIA',
  'FILE_DAMAGED',
  'FILE_MISSING',
  'FILE_IO',
  'PROTECTED_MEDIA',
  'INVALID_FRAGMENT',
  'OFFLINE_KEY_NOT_CACHEABLE',
  'OFFLINE_MEDIA_NOT_CACHEABLE',
  'OFFLINE_CACHE_UNSPECIFIED',
  'OFFLINE_CACHE_INVALID',
  'OFFLINE_CACHE_EXPIRED',
  'OFFLINE_REVALIDATION',
  'OFFLINE_KEY_EXPIRED',
  'OFFLINE_ENCRYPTED_ONLY',
  'OFFLINE_KEY_NOT_GRANTED',
  'OFFLINE_KEY_INVALID',
  'OFFLINE_KEY_MISSING',
  'OFFLINE_KEY_STORAGE',
  'VERIFICATION_REQUIRED',
  'LOGIN_REQUIRED',
  'CHECKPOINT_FAILED',
  'DNS_FILTERED',
  'NO_MEDIA',
  'LIVE_MEDIA',
  'EXPIRED',
  'RANGE_UNSUPPORTED',
  'STALE_RANGE',
  'RATE_LIMITED',
  'TOO_LARGE',
  'ACCESS_DENIED',
  'POLICY_DENIED',
  'DOWNLOAD_DENIED',
  'DOWNLOAD_FOLDER_UNWRITABLE',
  'INVALID_RESPONSE',
  'TIMEOUT',
  'UNAVAILABLE',
  'NOT_FOUND',
  'INCOMPLETE',
  'INVALID_MP4',
  'LENGTH_MISMATCH',
  'MEDIA_UNPLAYABLE',
  'PAGE_CHANGED',
  'NETWORK_ERROR',
  'DECODER_ERROR',
  'BAD_RESPONSE',
  'NO_SOURCE',
  'SOURCE_DISABLED',
  'INVALID_ARGUMENT',
  'UNSUPPORTED_PROTOCOL',
  'PROXY_UNAVAILABLE',
  'INVALID_MANIFEST',
  'INVALID_GRANT',
  'UNSUPPORTED_FORMAT',
  'INSUFFICIENT_SPACE',
  'BROKEN_STREAM',
  'SLOW_RESPONSE',
  'CANCELLED',
  'UNKNOWN',
};

// Unknown plugin errors and arbitrary exception messages do not cross this
// boundary. The exact same allow-list is applied after a restart.
String? _code(Object? value) => value == null
    ? null
    : value is String && _knownErrors.contains(value)
    ? value
    : 'UNKNOWN';
int? _num(Object? value, [int max = 2147483647]) =>
    value is int && value >= 0 && value <= max ? value : null;
final _sourcePattern = RegExp(
  r'^[a-z][a-z0-9_-]{0,23}(?:\.[a-z][a-z0-9_-]{0,23}){1,6}$',
);
String? _source(Object? value) =>
    value is String && value.length <= 96 && _sourcePattern.hasMatch(value)
    ? value
    : null;
const _exceptions = <String>{
  'HttpException',
  'SocketException',
  'HandshakeException',
  'TlsException',
  'TimeoutException',
  'FormatException',
  'SourceException',
  'TransferFailure',
  'PlatformException',
  'FileSystemException',
  'PathAccessException',
  'PathNotFoundException',
  'FileSystemEntityType',
  'MissingPluginException',
  'StateError',
  'ArgumentError',
  'RangeError',
  'UnsupportedError',
  'FlutterError',
  'AssertionError',
  'TypeError',
  'SqliteException',
  'DatabaseException',
  'IOException',
  'ClientException',
  'OSError',
  'Exception',
  'Error',
};
String? _exception(Object? value) {
  if (value == null) return null;
  final name = value is String ? value.replaceFirst(RegExp(r'^_+'), '') : '';
  return _exceptions.contains(name) ? name : 'Exception';
}

// Only accept positions in the app's packages and framework. Raw stack text
// can contain absolute paths, signed URLs and messages injected by a source.
final _position = RegExp(
  r'package:(?:cineisle(?:_[a-z_]+)?|flutter)/[A-Za-z0-9_/-]{1,116}\.dart:\d{1,7}(?::\d{1,6})?',
);
List<String> _frames(String raw) {
  final result = <String>{};
  for (final line in raw.split('\n').take(32)) {
    final frame = _position.firstMatch(line)?.group(0);
    if (frame != null) result.add(frame);
    if (result.length == 6) break;
  }
  return List.unmodifiable(result);
}

final class ActivityEntry {
  ActivityEntry._(
    this.at,
    this.kind,
    this.level,
    this.traceId,
    this.source,
    this.value,
    this.reason,
    this.ms,
    this.status,
    this.line,
    this.part,
    this.total,
    this.bytes,
    this.retry,
    this.nativeCode,
    this.format,
    this.decoder,
    this.errorType,
    this.frames,
  );
  final DateTime at;
  final RuntimeStage kind;
  final LogLevel level;
  final int? traceId,
      value,
      ms,
      status,
      line,
      part,
      total,
      bytes,
      retry,
      nativeCode;
  final String? source, reason, errorType;
  final MediaFormat? format;
  final DecoderKind? decoder;
  final List<String> frames;

  String get label => kind.text;
  String get timestamp {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = at.toLocal();
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, "0")}';
  }

  String get metrics => [
    if (source != null) source!,
    if (line != null) '线路 $line',
    if (format != null) format!.name.toUpperCase(),
    if (decoder != null)
      decoder == DecoderKind.media3
          ? 'Media3'
          : decoder == DecoderKind.mediaKit
          ? 'media_kit'
          : '其他解码器',
    if (status != null) 'HTTP $status',
    if (ms != null) '$ms 毫秒',
    if (part != null && total != null)
      '分片 $part/$total'
    else if (part != null)
      '分片 $part'
    else if (total != null)
      '共 $total 段',
    if (retry != null) '第 $retry 次重试',
    if (bytes != null) '$bytes B',
    if (value != null &&
        kind != RuntimeStage.firstFrame &&
        kind != RuntimeStage.localPlayback)
      switch (kind) {
        RuntimeStage.search => '$value 条结果',
        RuntimeStage.detail => '$value 条线路',
        RuntimeStage.resumed => '$value 个任务',
        RuntimeStage.downloadPlan => '已复用 $value 段',
        RuntimeStage.lineSwitch => '上一线路 $value',
        RuntimeStage.seek || RuntimeStage.seekFailed => '目标 $value 毫秒',
        _ => '$value',
      },
    if (nativeCode != null) '原生错误 $nativeCode',
    if (errorType != null) errorType!,
  ].join(' · ');

  String get text => [
    timestamp,
    '[${level.name.toUpperCase()}]',
    '[${kind.section.name}]',
    if (traceId != null) '#$traceId',
    kind.name,
    label,
    if (metrics.isNotEmpty) metrics,
    if (reason != null) 'code=$reason',
    for (final frame in frames) '\n    at $frame',
  ].join(' ');

  Map<String, Object> toJson() => {
    't': at.millisecondsSinceEpoch,
    'k': kind.name,
    'l': level.name,
    if (traceId != null) 'id': traceId!,
    if (source != null) 's': source!,
    if (value != null) 'v': value!,
    if (reason != null) 'r': reason!,
    if (ms != null) 'ms': ms!,
    if (status != null) 'http': status!,
    if (line != null) 'line': line!,
    if (part != null) 'p': part!,
    if (total != null) 'n': total!,
    if (bytes != null) 'b': bytes!,
    if (retry != null) 'retry': retry!,
    if (nativeCode != null) 'native': nativeCode!,
    if (format != null) 'fmt': format!.name,
    if (decoder != null) 'decoder': decoder!.name,
    if (errorType != null) 'ex': errorType!,
    if (frames.isNotEmpty) 'at': frames,
  };

  static ActivityEntry _make(
    DateTime at,
    RuntimeEvent e,
    int? id,
    String? source,
  ) {
    final reason = _code(e.code);
    final code = e.nativeCode;
    final status = e.status;
    final first =
        e.stage == RuntimeStage.firstFrame ||
        e.stage == RuntimeStage.localPlayback;
    final compatibility = first && e.ms == null;
    return ActivityEntry._(
      at,
      e.stage,
      e.level,
      _num(id),
      _source(source),
      _num(e.value),
      reason,
      _num(e.ms ?? (compatibility ? e.value : null)),
      status != null && status >= 100 && status <= 599 ? status : null,
      _num(e.line, 100000),
      _num(e.part, 100000),
      _num(e.total, 100000),
      _num(e.bytes, 1 << 48),
      _num(e.retry, 1000),
      code != null && code.abs() <= 2147483647 ? code : null,
      e.format,
      e.decoder,
      _exception(e.errorType),
      e.stack == null ? const [] : _frames(e.stack.toString()),
    );
  }

  static ActivityEntry? fromJson(Map row) {
    final kind = RuntimeStage.values
        .where((e) => e.name == row['k'])
        .firstOrNull;
    final epoch = row['t'];
    if (kind == null || epoch is! int || epoch <= 0 || epoch > 253402300799999)
      return null;
    final reason = _code(row['r']);
    final level =
        LogLevel.values.where((l) => l.name == row['l']).firstOrNull ??
        (reason != null ? LogLevel.error : LogLevel.info);
    final raw = row['at'];
    final stack = raw is List
        ? StackTrace.fromString(
            raw
                .take(6)
                .whereType<String>()
                .where((s) => s.length <= 196)
                .join('\n'),
          )
        : null;
    return _make(
      DateTime.fromMillisecondsSinceEpoch(epoch),
      RuntimeEvent(
        kind,
        level,
        code: reason,
        value: _num(row['v']),
        ms: _num(row['ms']),
        status: _num(row['http']),
        line: _num(row['line']),
        part: _num(row['p']),
        total: _num(row['n']),
        bytes: _num(row['b'], 1 << 48),
        retry: _num(row['retry']),
        nativeCode: row['native'] is int ? row['native'] as int : null,
        format: MediaFormat.values
            .where((f) => f.name == row['fmt'])
            .firstOrNull,
        decoder: DecoderKind.values
            .where((d) => d.name == row['decoder'])
            .firstOrNull,
        errorType: _exception(row['ex']),
        stack: stack,
      ),
      _num(row['id']),
      _source(row['s']),
    );
  }
}

class ActivityLog extends ChangeNotifier {
  static const limit = 500;
  bool _enabled = true, _disposed = false;
  int _serial = 0;
  String _build = '';
  final _entries = <ActivityEntry>[];
  bool get enabled => _enabled;
  List<ActivityEntry> get entries => List.unmodifiable(_entries);
  int get length => _entries.length;
  bool get latestIsError => _entries.firstOrNull?.level == LogLevel.error;
  String get environment => [
    'CineIsle',
    if (_build.isNotEmpty) _build,
    defaultTargetPlatform.name,
    kReleaseMode
        ? 'release'
        : kProfileMode
        ? 'profile'
        : 'debug',
  ].join(' · ');
  void configureBuild(String version, String number) {
    if (_disposed || !RegExp(r'^\d{1,5}\.\d{1,5}\.\d{1,5}$').hasMatch(version))
      return;
    _build = RegExp(r'^\d{1,10}$').hasMatch(number)
        ? '$version+$number'
        : version;
  }

  RuntimeTrace trace({String? sourceId}) {
    final id = _serial = _serial >= 2147483646 ? 1 : _serial + 1;
    final source = _source(sourceId);
    return RuntimeTrace((event) => _append(event, id, source));
  }

  void add(RuntimeStage kind, {int? value, String? reason, LogLevel? level}) {
    _append(
      RuntimeEvent(
        kind,
        level ?? (reason == null ? LogLevel.info : LogLevel.error),
        value: value,
        code: reason,
      ),
      null,
      null,
    );
  }

  void _append(RuntimeEvent event, int? id, String? source) {
    if (_disposed || !_enabled) return;
    _entries.insert(0, ActivityEntry._make(DateTime.now(), event, id, source));
    if (_entries.length > limit) _entries.removeLast();
    notifyListeners();
  }

  String export(Iterable<ActivityEntry> selected) {
    final offset = DateTime.now().timeZoneOffset.inMinutes;
    final zone =
        'UTC${offset < 0 ? "-" : "+"}${(offset.abs() ~/ 60).toString().padLeft(2, "0")}:${(offset.abs() % 60).toString().padLeft(2, "0")}';
    return [
      '$environment · $zone',
      for (final e in selected.toList().reversed) e.text,
    ].join('\n');
  }

  void setEnabled(bool enabled) {
    if (_enabled == enabled || _disposed) return;
    _enabled = enabled;
    notifyListeners();
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }

  Map<String, Object> snapshot() => {
    'enabled': enabled,
    'serial': _serial,
    'entries': [for (final e in _entries) e.toJson()],
  };
  void restore(Object? saved) {
    if (saved is! Map) return;
    _enabled = saved['enabled'] != false;
    _serial = _num(saved['serial']) ?? 0;
    _entries.clear();
    final rows = saved['entries'];
    if (rows is List) {
      for (final row in rows.take(limit)) {
        if (row is! Map) continue;
        final e = ActivityEntry.fromJson(row);
        if (e == null) continue;
        _entries.add(e);
        if ((e.traceId ?? 0) > _serial) _serial = e.traceId!;
      }
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
