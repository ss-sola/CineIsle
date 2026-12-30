import 'package:flutter/foundation.dart';

enum LogSection {
  playback('播放'),
  download('下载'),
  source('片源'),
  network('网络'),
  system('系统');

  const LogSection(this.label);
  final String label;
}

/// Only host-defined events, bounded numbers and known error codes can enter
/// the activity log. No query, title, URL, account, path or HTTP data.
enum ActivityKind {
  started(LogSection.system, '应用已启动'),
  loggingEnabled(LogSection.system, '已开启日志记录'),
  wifi(LogSection.network, '已连接 Wi-Fi'),
  mobile(LogSection.network, '已切换到移动网络'),
  ethernet(LogSection.network, '已连接有线网络'),
  otherNetwork(LogSection.network, '网络已切换'),
  offline(LogSection.network, '网络连接已断开'),
  search(LogSection.source, '搜索完成', ' 条结果'),
  searchFailed(LogSection.source, '片源搜索失败'),
  sourceEnabled(LogSection.source, '已启用片源'),
  sourceDisabled(LogSection.source, '已停用片源'),
  sourceRemoved(LogSection.source, '已移除片源'),
  installed(LogSection.source, '已安装插件', ' 个'),
  downloadQueued(LogSection.download, '加入下载队列'),
  downloading(LogSection.download, '开始下载'),
  paused(LogSection.download, '下载已暂停'),
  waitingWifi(LogSection.download, '等待 Wi-Fi 续传'),
  resumed(LogSection.download, 'Wi-Fi 自动续传', ' 项'),
  downloaded(LogSection.download, '下载完成'),
  stored(LogSection.download, '已保存密文，离线播放未验证'),
  downloadFailed(LogSection.download, '下载失败'),
  downloadRemoved(LogSection.download, '已移除下载'),
  playing(LogSection.playback, '正在打开视频'),
  firstFrame(LogSection.playback, '首帧已显示', ' 毫秒'),
  localPlayback(LogSection.playback, '正在播放离线视频'),
  playbackError(LogSection.playback, '播放异常'),
  seek(LogSection.playback, '拖动后恢复', ' 毫秒'),
  headphones(LogSection.playback, '耳机断开，已暂停'),
  floating(LogSection.playback, '已切换到悬浮窗'),
  restored(LogSection.playback, '已还原播放页'),
  closed(LogSection.playback, '已关闭播放器');

  const ActivityKind(this.section, this.text, [this.unit = '']);
  final LogSection section;
  final String text, unit;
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
  'UNKNOWN',
};

class ActivityEntry {
  ActivityEntry._(this.at, this.kind, this.value, this.reason);
  final DateTime at;
  final ActivityKind kind;
  final int? value;
  final String? reason;
  String get label =>
      value == null ? kind.text : '${kind.text} · $value${kind.unit}';
  String get timestamp {
    String two(int n) => n.toString().padLeft(2, '0');
    final t = at.toLocal();
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
  }

  Map<String, Object> toJson() => {
    't': at.millisecondsSinceEpoch,
    'k': kind.name,
    if (value != null) 'v': value!,
    if (reason != null) 'r': reason!,
  };
}

class ActivityLog extends ChangeNotifier {
  static const limit = 200;
  bool _enabled = true;
  bool get enabled => _enabled;
  final _entries = <ActivityEntry>[];
  List<ActivityEntry> get entries => List.unmodifiable(_entries);
  static String? _reason(Object? code) => code == null
      ? null
      : code is String && _knownErrors.contains(code)
      ? code
      : 'UNKNOWN';
  static int? _number(Object? n) =>
      n is int && n >= 0 && n <= 2147483647 ? n : null;
  void add(ActivityKind kind, {int? value, String? reason}) {
    if (!_enabled) return;
    _entries.insert(
      0,
      ActivityEntry._(DateTime.now(), kind, _number(value), _reason(reason)),
    );
    if (_entries.length > limit) _entries.removeLast();
    notifyListeners();
  }

  void setEnabled(bool enabled) {
    if (_enabled == enabled) return;
    _enabled = enabled;
    if (enabled) {
      add(ActivityKind.loggingEnabled);
    } else {
      notifyListeners();
    }
  }

  void clear() {
    _entries.clear();
    notifyListeners();
  }

  Map<String, Object> snapshot() => {
    'enabled': _enabled,
    'entries': [for (final e in _entries) e.toJson()],
  };
  void restore(Object? saved) {
    if (saved is! Map) return;
    _enabled = saved['enabled'] != false;
    _entries.clear();
    final items = saved['entries'];
    if (items is List) {
      for (final row in items.take(limit)) {
        if (row is! Map) continue;
        final kind = ActivityKind.values
            .where((e) => e.name == row['k'])
            .firstOrNull;
        final ms = row['t'];
        if (kind == null || ms is! int || ms <= 0 || ms > 253402300799999)
          continue;
        _entries.add(
          ActivityEntry._(
            DateTime.fromMillisecondsSinceEpoch(ms),
            kind,
            _number(row['v']),
            _reason(row['r']),
          ),
        );
      }
    }
    notifyListeners();
  }
}
