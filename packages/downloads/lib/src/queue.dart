import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cineisle_core/cineisle_core.dart';

import 'package:crypto/crypto.dart';

import 'public_http.dart';
import 'offline_hls.dart';
import 'transfer.dart';
import 'static_dash.dart';

part 'playback.dart';
part 'segment_plan.dart';
part 'hls_encryption.dart';
part 'part_worker.dart';
part 'segmented.dart';

enum DownloadState { queued, resolving, downloading, paused, completed, failed }

class DownloadItem {
  DownloadItem({
    required this.sourceId,
    required this.videoId,
    required this.lineId,
    required this.episodeId,
    required this.title,
    required this.sourceName,
    required this.episodeLabel,
    this.quality = 'auto',
    this.episodeOrder,
    this.episodeNumber,
    int? created,
  }) : created = created ?? DateTime.now().millisecondsSinceEpoch;
  final String sourceId,
      videoId,
      lineId,
      episodeId,
      title,
      sourceName,
      episodeLabel,
      quality;
  final int created;
  final int? episodeOrder, episodeNumber;
  late final String id = _id(sourceId, videoId, lineId, episodeId, quality);

  static String _id(String source, String video, String line, String episode,
          String quality) =>
      sha256
          .convert(
              utf8.encode(jsonEncode([source, video, line, episode, quality])))
          .toString();
  DownloadState _state = DownloadState.queued;
  int _bytes = 0;
  int _parts = 0, _done = 0, _workers = 0;
  bool _joining = false;
  bool _resumeOnWifi = false;
  int _retries = 0;
  bool get waitingForWifi =>
      _resumeOnWifi &&
      (_state == DownloadState.paused || _state == DownloadState.failed);
  String _extension = 'mp4';
  bool get encrypted => _extension == 'hlsenc' || _extension == 'mediaenc';
  bool get storedOnly =>
      encrypted && _state == DownloadState.completed && _offlineUntil == null;
  bool get canPlayOffline => _state == DownloadState.completed && !storedOnly;
  int? _offlineUntil;
  DateTime? get offlineUntil => !encrypted || _offlineUntil == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(_offlineUntil!);
  String? _mapHash;
  int get partCount => _parts;
  int get partsDone => _done;
  int get workers => _workers;
  bool get joining => _joining;
  int _speed = 0;
  int get bytesPerSecond => _state == DownloadState.downloading ? _speed : 0;
  int? get secondsLeft =>
      bytesPerSecond > 0 && _total != null && _total! > _bytes
          ? ((_total! - _bytes) / bytesPerSecond).ceil()
          : null;
  int? _total, _verifiedModified;
  String? _validator, _failure, _digest;
  DownloadState get state => _state;
  int get bytes => _bytes;
  int? get total => _total;
  String? get failure => _failure;
  String? get digest => _digest;
  Map<String, dynamic> toJson() => {
        'id': id,
        'sourceId': sourceId,
        'videoId': videoId,
        'lineId': lineId,
        'episodeId': episodeId,
        'quality': quality,
        'title': title,
        'sourceName': sourceName,
        'episodeLabel': episodeLabel,
        'episodeOrder': episodeOrder,
        'episodeNumber': episodeNumber,
        'created': created,
        'status': state.name,
        if (_resumeOnWifi && !_liveStates.contains(state)) 'resumeOnWifi': 1,
        'bytes': bytes,
        'total': total,
        'validator': _validator,
        'errorCode': _failure,
        'sha256': _digest,
        'verifiedModified': _verifiedModified,
        if (_parts != 0) ...{
          'partCount': _parts,
          'partsDone': _done,
          'container': _extension
        },
        if (_mapHash != null) 'indexDigest': _mapHash,
        if (encrypted && _offlineUntil != null) 'offlineUntil': _offlineUntil,
      };
  factory DownloadItem.fromJson(Map<String, dynamic> json) {
    final item = DownloadItem(
      sourceId: json['sourceId'] as String,
      videoId: json['videoId'] as String,
      lineId: json['lineId'] as String,
      episodeId: json['episodeId'] as String,
      quality: json['quality'] as String,
      title: json['title'] as String,
      sourceName: json['sourceName'] as String,
      episodeLabel: json['episodeLabel'] as String,
      episodeOrder: json['episodeOrder'] as int?,
      episodeNumber: json['episodeNumber'] as int?,
      created: json['created'] as int,
    );
    if (item.id != json['id']) throw const FormatException('Mismatched job id');
    item._parts = json['partCount'] as int? ?? 0;
    item._done = json['partsDone'] as int? ?? 0;
    item._extension = json['container'] as String? ?? 'mp4';
    item._mapHash = json['indexDigest'] as String?;
    final until = json['offlineUntil'];
    if (until != null) {
      if (item._extension != 'hlsenc' ||
          until is! int ||
          until <= 0 ||
          until > 8640000000000000) {
        throw const FormatException('Invalid offline date');
      }
      item._offlineUntil = until;
    }
    if (item._parts < 0 ||
        item._parts > _limitParts ||
        item._done < 0 ||
        item._done > item._parts ||
        !const {'ts', 'mp4', 'media', 'hlsenc', 'mediaenc'}
            .contains(item._extension) ||
        item._mapHash != null && !_shaText.hasMatch(item._mapHash!))
      throw const FormatException('Invalid part checkpoint');
    item._validator = json['validator'] as String?;
    item._failure = json['errorCode'] as String?;
    item._total = json['total'] as int?;
    item._bytes = json['bytes'] as int;
    item._digest = json['sha256'] as String?;
    item._verifiedModified = json['verifiedModified'] as int?;
    item._state = DownloadState.values.byName(json['status'] as String);
    if (item.storedOnly) {
      if (item._extension == 'mediaenc') {
        item._failure = 'OFFLINE_ENCRYPTED_ONLY';
      } else {
        item._failure ??= 'OFFLINE_KEY_MISSING';
      }
    }
    item._resumeOnWifi = _liveStates.contains(item.state) ||
        json['resumeOnWifi'] == 1 &&
            (item.state == DownloadState.paused ||
                item.state == DownloadState.failed &&
                    _wifiFailures.contains(item.failure));
    if (item._bytes < 0 ||
        item._total != null && item._total! <= 0 ||
        item._digest != null &&
            !RegExp(r'^[0-9a-f]{64}$').hasMatch(item._digest!) ||
        item._validator != null &&
            !RegExp(r'^"[a-zA-Z0-9._:-]{1,128}"$').hasMatch(item._validator!)) {
      throw const FormatException('Invalid checkpoint');
    }
    return item;
  }
}

typedef GrantResolver = Future<TransferGrant> Function(DownloadItem item);
typedef SaveCheckpoint = Future<void> Function(
  String id,
  Map<String, dynamic> data,
);

const _liveStates = {
  DownloadState.queued,
  DownloadState.resolving,
  DownloadState.downloading
};
const _wifiFailures = {'TIMEOUT', 'UNAVAILABLE', 'INCOMPLETE', 'NETWORK_ERROR'};

/// Each job owns its sockets, isolates and pending wait. Never reuse a slot
/// until its previous writer has closed all file handles.
final class _TransferRun {
  _TransferRun(this.generation, this.trace);
  final RuntimeTrace? trace;
  final int generation;
  bool interrupted = false;
  Transport? transport;
  final resolved = Completer<void>();
  _SharedDownload? data;
  void detach() {
    if (!resolved.isCompleted) resolved.complete();
    data?.end();
    data = null;
  }

  List<_PartWorker> lanes = const [];
  void Function()? abortWait;
  late final Future<void> done;
}

class DownloadQueue {
  DownloadQueue({
    required this.root,
    this.legacyRoot,
    this.hlsVault,
    required this.resolve,
    required this.save,
    required this.delete,
    required this.enabled,
    this.onChange,
    this.cancelResolution,
    this.cancelItemResolution,
    this.traceFor,
    this.transportFactory = HttpsTransport.new,
  });
  final RuntimeTrace? Function(DownloadItem item)? traceFor;
  final Directory root;
  final Directory? legacyRoot;
  final OfflineHlsVault? hlsVault;
  final _legacyCompleted = <String>{};
  final GrantResolver resolve;
  final SaveCheckpoint save;
  final Future<void> Function(String id) delete;
  final bool Function(String sourceId) enabled;
  final void Function()? onChange;
  final void Function()? cancelResolution;
  final void Function(DownloadItem item)? cancelItemResolution;
  final Transport Function() transportFactory;
  final Map<String, DownloadItem> _jobs = {};
  List<DownloadItem> get items => List.unmodifiable(_jobs.values);
  bool _blocked = false, _closed = false, _started = false;
  static const maxConcurrent = 3;
  final _running = <DownloadItem, _TransferRun>{};
  final _registering = <DownloadItem>{};
  final _saving = <DownloadItem, Future<void>>{};
  final _retryTimers = <DownloadItem, Timer>{};
  bool _wifi = false, _disconnected = false, _autoResume = true;
  int _generation = 0;
  int get runningCount => _running.length;
  bool get autoResumeOnWifi => _autoResume;
  void updateNetwork(
      {required bool wifi,
      required bool disconnected,
      bool autoResume = true,
      bool mobile = false}) {
    if (_closed) return;
    final entered = wifi && (!_wifi || !_autoResume && autoResume);
    final lostWifi = _wifi && !wifi && mobile;
    _wifi = wifi && !disconnected;
    _disconnected = disconnected;
    _autoResume = autoResume;
    if (!_wifi || !autoResume) {
      for (final t in _retryTimers.values) {
        t.cancel();
      }
      _retryTimers.clear();
    }
    if (disconnected || (lostWifi && autoResume)) {
      for (final job in items) {
        if (!_liveStates.contains(job.state)) continue;
        _running[job]?.trace?.record(RuntimeStage.waitingWifi,
            level: LogLevel.warning, bytes: job.bytes);
        _holdForWifi(job);
        _interrupt(job);
        _saveNetworkChange(job);
      }
    }
    if (entered && _wifi && _autoResume) {
      for (final job in items) {
        job._retries = 0;
        _resumeWifiJob(job);
      }
    }
    _notify();
    _pump();
  }

  void _holdForWifi(DownloadItem job) {
    job
      .._state = DownloadState.paused
      .._resumeOnWifi = true
      .._speed = 0;
  }

  void _saveNetworkChange(DownloadItem job) {
    unawaited(_checkpoint(job).catchError((Object _) {
      if (!_closed && _jobs[job.id] == job && !_running.containsKey(job)) {
        job
          .._failure = 'CHECKPOINT_FAILED'
          .._state = DownloadState.failed
          .._resumeOnWifi = false;
        _notify();
      }
    }));
  }

  void _resumeWifiJob(DownloadItem job) {
    if (!_wifi ||
        !_autoResume ||
        !job.waitingForWifi ||
        !enabled(job.sourceId) ||
        _closed ||
        _jobs[job.id] != job) return;
    _retryTimers.remove(job)?.cancel();
    job
      .._state = DownloadState.queued
      .._resumeOnWifi = false
      .._failure = null;
    _saveNetworkChange(job);
  }

  void _scheduleWifiRetry(DownloadItem job) {
    if (_closed ||
        !_autoResume ||
        !_wifi ||
        !job.waitingForWifi ||
        job._retries >= 2 ||
        !enabled(job.sourceId)) return;
    final seconds = job._retries++ == 0 ? 5 : 20;
    _retryTimers.remove(job)?.cancel();
    _retryTimers[job] = Timer(Duration(seconds: seconds), () {
      _retryTimers.remove(job);
      _resumeWifiJob(job);
      _pump();
    });
  }

  void _manual(DownloadItem j) {
    _retryTimers.remove(j)?.cancel();
    j
      .._resumeOnWifi = false
      .._retries = 0;
  }

  File _path(DownloadItem item, bool partial) => File(
      '${!partial && _legacyCompleted.contains(item.id) ? legacyRoot!.path : root.path}/${item.id}.${partial ? 'part' : item._extension}');
  File _old(DownloadItem item, bool partial) =>
      File('${legacyRoot!.path}/${item.id}.${partial ? 'part' : 'mp4'}');

  // A portable directory or one of its files can be replaced between
  // sessions. Never follow a link when resuming, playing, or removing it.
  static Future<bool> _regular(File file, {bool writing = false}) async {
    if (await FileSystemEntity.type(file.parent.path, followLinks: false) ==
        FileSystemEntityType.directory) {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type == FileSystemEntityType.file) return true;
      if (type == FileSystemEntityType.notFound) return false;
    }
    if (writing) throw const TransferFailure('FILE_IO');
    return false;
  }

  Future<void> _prepare() async {
    try {
      await root.create(recursive: true);
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const TransferFailure('DOWNLOAD_FOLDER_UNWRITABLE');
      }
    } on FileSystemException {
      throw const TransferFailure('DOWNLOAD_FOLDER_UNWRITABLE');
    }
  }

  bool _batchBusy = false;
  int _unreadableRows = 0;
  int get unreadableRows => _unreadableRows;
  bool get batchBusy => _batchBusy;
  bool get playbackPriority => _blocked;
  Future<void> initialize(Iterable<Map<String, dynamic>> rows) async {
    if (_started) throw StateError('Already started');
    // A portable player may have been extracted into a read-only folder.
    // Fail individual transfers rather than preventing the app from opening.
    try {
      await _prepare();
    } on TransferFailure {/* handled on enqueue */}
    for (final row in rows) {
      final DownloadItem j;
      try {
        j = DownloadItem.fromJson(row);
        if (_jobs.containsKey(j.id)) throw const FormatException();
      } catch (_) {
        _unreadableRows++;
        continue;
      }
      try {
        if (j.state == DownloadState.completed) {
          if (legacyRoot != null &&
              !await _regular(_path(j, false)) &&
              await _regular(_old(j, false))) {
            _legacyCompleted.add(j.id);
          }
          final f = _path(j, false);
          if (!await _regular(f) || j.total != await f.length()) {
            j._state = DownloadState.failed;
            j._failure = 'FILE_MISSING';
          }
        } else {
          if (j.state != DownloadState.failed) j._state = DownloadState.paused;
          final f = _path(j, true);
          if (j._parts == 0)
            j._bytes = await _regular(f)
                ? await f.length()
                : legacyRoot != null && await _regular(_old(j, true))
                    ? await _old(j, true).length()
                    : 0;
        }
      } on FileSystemException {
        j._state = DownloadState.failed;
        j._failure = 'FILE_IO';
      }
      _jobs[j.id] = j;
      await _checkpoint(j);
    }
    _started = true;
  }

  Future<bool> enqueue(DownloadItem item) async {
    if (!_started || _closed) throw StateError('Not running');
    if (!enabled(item.sourceId)) throw const TransferFailure('DOWNLOAD_DENIED');
    if (_jobs.containsKey(item.id)) return false;
    _jobs[item.id] = item;
    _registering.add(item);
    if (_disconnected) _holdForWifi(item);
    try {
      await _checkpoint(item);
    } catch (_) {
      _jobs.remove(item.id);
      rethrow;
    } finally {
      _registering.remove(item);
    }
    _pump();
    return true;
  }

  Future<void> pause(String id) async {
    final j = _jobs[id];
    if (j == null || j.state == DownloadState.completed) return;
    _manual(j);
    j
      .._state = DownloadState.paused
      .._speed = 0;
    final running = _running[j];
    if (running != null) {
      _interrupt(j);
      await running.done;
    }
    if (_jobs[id] == j) await _checkpoint(j);
  }

  Future<void> resume(String id) async {
    final j = _jobs[id];
    if (j == null ||
        (j.storedOnly && j.failure == 'OFFLINE_ENCRYPTED_ONLY') ||
        !j.storedOnly &&
            ![DownloadState.failed, DownloadState.paused].contains(j.state))
      return;
    if (!enabled(j.sourceId)) throw const TransferFailure('DOWNLOAD_DENIED');
    _manual(j);
    j._state = DownloadState.queued;
    j._failure = null;
    if (_disconnected) _holdForWifi(j);
    await _checkpoint(j);
    _pump();
  }

  /// Change the whole selection before cancelling the writer so it cannot
  /// pick another queued job while the first file is still closing.
  Future<int> pauseAll() => _changeQueue(null);
  Future<int> resumePaused() => _changeQueue(DownloadState.paused);
  Future<int> retryFailed() => _changeQueue(DownloadState.failed);

  Future<int> _changeQueue(DownloadState? toResume) async {
    if (!_started || _closed || _batchBusy)
      throw const TransferFailure('QUEUE_BUSY');
    final pausing = toResume == null;
    final selected = items
        .where((j) => pausing
            ? _liveStates.contains(j.state) || j.waitingForWifi
            : j.state == toResume && enabled(j.sourceId))
        .toList();
    if (selected.isEmpty) return 0;
    _batchBusy = true;
    try {
      for (final j in selected) {
        _manual(j);
        j._state = pausing ? DownloadState.paused : DownloadState.queued;
        if (!pausing && _disconnected) _holdForWifi(j);
        if (!pausing) j._failure = null;
        j._speed = 0;
      }
      _notify();
      if (pausing) {
        final pending = <Future<void>>[];
        for (final j in selected) {
          final run = _running[j];
          if (run == null) continue;
          _interrupt(j);
          pending.add(run.done);
        }
        await Future.wait(pending);
      }
      var changed = 0;
      var failure = false;
      for (final j in selected) {
        if (_closed || _jobs[j.id] != j) continue;
        if (!pausing && !enabled(j.sourceId)) j._state = DownloadState.paused;
        try {
          await _checkpoint(j);
          if (pausing || j.state == DownloadState.queued) changed++;
        } catch (_) {
          j._state = DownloadState.failed;
          j._failure = 'CHECKPOINT_FAILED';
          failure = true;
        }
      }
      if (failure) throw const TransferFailure('CHECKPOINT_FAILED');
      return changed;
    } finally {
      _batchBusy = false;
      _notify();
      _pump();
    }
  }

  Future<void> pauseSource(String sourceId) async {
    for (final j in items.where(
      (j) => j.sourceId == sourceId && j.state != DownloadState.completed,
    )) {
      await pause(j.id);
    }
  }

  Future<void> _forgetEncrypted(DownloadItem j,
      {bool keepCurrent = false}) async {
    for (final ext in const ['hlsenc', 'mediaenc']) {
      if (keepCurrent && j._extension == ext) continue;
      final file = File('${root.path}/${j.id}.$ext');
      final index = File('${file.path}.ci-index');
      if (j._extension != ext &&
          !await _regular(file) &&
          !await _regular(index)) continue;
      if (ext == 'hlsenc') {
        try {
          await hlsVault?.remove(j.id);
        } catch (_) {
          throw const TransferFailure('OFFLINE_KEY_STORAGE');
        }
      }
      if (await _regular(file)) await file.delete();
      if (await _regular(index)) await index.delete();
    }
  }

  Future<void> remove(String id) async {
    final j = _jobs[id];
    if (j == null) return;
    await pause(id);
    // A published job can still be clearing its old rendition and saving
    // its last checkpoint. Do not race file deletion with either operation.
    await _running[j]?.done;
    if (_jobs[id] != j) return;
    await _forgetEncrypted(j);
    for (final partial in [true, false]) {
      final f = _path(j, partial);
      if (await _regular(f)) await f.delete();
    }
    if (j._parts > 0) {
      final map = File('${_path(j, false).path}.ci-index');
      if (await _regular(map)) await map.delete();
      await _forgetPieces(_partsFolder(root, j));
    }
    await delete(id);
    _jobs.remove(id);
    _legacyCompleted.remove(id);
    _notify();
  }

  bool hasCompleted(String source, String video, String line, String episode) =>
      _jobs.values.any((j) =>
          j.canPlayOffline &&
          j.sourceId == source &&
          j.videoId == video &&
          j.lineId == line &&
          j.episodeId == episode);

  List<DownloadItem> completedLine(
      String sourceId, String videoId, String lineId) {
    final all = items
        .where((d) =>
            d.sourceId == sourceId &&
            d.videoId == videoId &&
            d.lineId == lineId &&
            d.canPlayOffline)
        .toList();
    all.sort((a, b) {
      final x = (a.episodeOrder ?? 0x7fffffff)
          .compareTo(b.episodeOrder ?? 0x7fffffff);
      return x == 0 ? a.created.compareTo(b.created) : x;
    });
    final ids = <String>{};
    return all.where((j) => ids.add(j.episodeId)).toList(growable: false);
  }

  // Byte integrity is independent of a playback key. This operation does not
  // obtain a license, access the network or hand a file URI to the decoder.
  Future<void> verifySaved(String id) async {
    final j = _jobs[id];
    if (j == null || j.state != DownloadState.completed) {
      throw const TransferFailure('FILE_MISSING');
    }
    try {
      await _verifyBytes(j, _path(j, false), verify: true);
    } on FileSystemException {
      throw const TransferFailure('FILE_IO');
    }
  }

  Future<void> _verifyBytes(DownloadItem j, File file,
      {required bool verify}) async {
    if (j.encrypted && j._mapHash == null) {
      throw const TransferFailure('FILE_DAMAGED');
    }
    if (!await _regular(file)) throw const TransferFailure('FILE_MISSING');
    if (j._mapHash != null) {
      final index = File('${file.path}.ci-index');
      if (!await _regular(index) ||
          await index.length() > 2097152 ||
          sha256.convert(await index.readAsBytes()).toString() != j._mapHash) {
        throw const TransferFailure('FILE_DAMAGED');
      }
    }
    final meta = await file.stat();
    final modified = meta.modified.microsecondsSinceEpoch;
    final changed = modified != j._verifiedModified;
    if (meta.type != FileSystemEntityType.file ||
        meta.size != j.total ||
        j.digest == null ||
        ((verify || changed) &&
            (await sha256.bind(file.openRead()).first).toString() !=
                j.digest)) {
      throw const TransferFailure('FILE_DAMAGED');
    }
    if (changed && _jobs[j.id] == j && j.state == DownloadState.completed) {
      j._verifiedModified = modified;
      await _checkpoint(j);
    }
  }

  Future<Uri?> local(String id, {bool verify = false}) async {
    final j = _jobs[id];
    if (j == null || !j.canPlayOffline) return null;
    final file = _path(j, false);
    try {
      await _verifyBytes(j, file, verify: verify);
      if (j._extension == 'hlsenc') {
        if (j._mapHash == null) throw const TransferFailure('FILE_DAMAGED');
        final keys = await OfflineHlsKeys.load(hlsVault, j.id, j._mapHash!);
        j._offlineUntil = keys.validUntil.millisecondsSinceEpoch;
        keys.close();
        if (j._failure == 'OFFLINE_KEY_STORAGE') j._failure = null;
      }
    } on Object catch (e) {
      if (e is! FileSystemException && e is! TransferFailure) rethrow;
      // A locked keychain must not require a network renewal. A later play
      // can open the same completed item once the device is unlocked.
      if (e is TransferFailure && e.code == 'OFFLINE_KEY_STORAGE') {
        j._failure = e.code;
        _notify();
        return null;
      }
      j._state = DownloadState.failed;
      j._failure = e is TransferFailure ? e.code : 'FILE_IO';
      await _checkpoint(j);
      return null;
    }
    return file.absolute.uri;
  }

  /// A playing episode can share its transfer. Other transfers continue to
  /// yield during startup, seeks, speed tests and a low-buffer recovery.
  String? _foreground;
  DownloadPlayback playbackFor(
          String source, String video, String line, String episode,
          {String quality = 'auto'}) =>
      DownloadPlayback._(
          this, DownloadItem._id(source, video, line, episode, quality));

  void prioritizePlayback(bool busy, {DownloadPlayback? playing}) {
    final id = busy && playing?._queue == this ? playing?.id : null;
    if (_blocked == busy && _foreground == id) return;
    _blocked = busy;
    _foreground = id;
    if (busy) {
      for (final j in _running.keys.toList()) {
        if (!_liveStates.contains(j.state) || j.id == _foreground) continue;
        j
          .._state = DownloadState.queued
          .._speed = 0;
        _interrupt(j);
      }
      _notify();
    }
    _pump();
  }

  void _notify() {
    if (!_closed) onChange?.call();
  }

  // Network changes, manual actions and individual workers can race. Save
  // snapshots in order for a given ID, without serializing different jobs.
  Future<void> _checkpoint(DownloadItem j) async {
    final data = j.toJson();
    final previous = _saving[j];
    final write = _saving[j] = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {/* Reported to the earlier caller. */}
      }
      if (_jobs[j.id] == j) await save(j.id, data);
    }();
    try {
      await write;
      _notify();
    } finally {
      if (identical(_saving[j], write)) _saving.remove(j);
    }
  }

  void _interrupt(DownloadItem j) {
    final run = _running[j];
    if (run == null || run.interrupted) return;
    run.interrupted = true;
    run.detach();
    if (cancelItemResolution != null) {
      cancelItemResolution!(j);
    } else if (_running.length == 1 || _blocked || _closed || _batchBusy) {
      cancelResolution?.call();
    }
    for (final lane in run.lanes) {
      lane.cancel();
    }
    run.transport?.cancel();
    run.abortWait?.call();
  }

  void _pump() {
    if (_closed ||
        _batchBusy ||
        _disconnected ||
        _blocked && _foreground == null) return;
    for (final j in _jobs.values) {
      if (_running.length >= maxConcurrent) break;
      if (_blocked && _foreground != j.id ||
          j.state != DownloadState.queued ||
          _running.containsKey(j) ||
          _registering.contains(j) ||
          !enabled(j.sourceId)) continue;
      final run = _running[j] = _TransferRun(++_generation, traceFor?.call(j));
      run.done = _run(j, run.generation).whenComplete(() {
        run.detach();
        _running.remove(j);
        if (j.state == DownloadState.failed) _scheduleWifiRetry(j);
        _pump();
      });
    }
  }

  bool _valid(DownloadItem j, int version) {
    final run = _running[j];
    return run != null &&
        run.generation == version &&
        !run.interrupted &&
        !_closed &&
        (!_blocked || _foreground == j.id) &&
        !_disconnected &&
        enabled(j.sourceId);
  }

  Future<T> _wait<T>(DownloadItem job, Future<T> f) async {
    final run = _running[job]!;
    final interrupt = Completer<T>();
    void cancel() {
      if (!interrupt.isCompleted) {
        interrupt.completeError(const TransferFailure('CANCELLED'));
      }
    }

    run.abortWait = cancel;
    if (run.interrupted) cancel();
    try {
      return await Future.any([f, interrupt.future]);
    } finally {
      run.abortWait = null;
    }
  }

  Future<void> _run(DownloadItem j, int version) async {
    final trace = _running[j]!.trace;
    final timer = trace == null ? null : (Stopwatch()..start());
    try {
      j._state = DownloadState.resolving;
      await _prepare();
      if (!_valid(j, version)) return;
      final partial = _path(j, true);
      if (legacyRoot != null &&
          j._validator != null &&
          !await _regular(partial, writing: true) &&
          await _regular(_old(j, true))) {
        await _old(j, true).copy(partial.path);
      }
      if (!_valid(j, version)) return;
      await _checkpoint(j);
      var singleStream = false;
      for (var attempt = 0; attempt < 2; attempt++) {
        if (!_valid(j, version)) return;
        try {
          final grant = await _wait(
            j,
            (trace == null ? resolve(j) : trace.run(() => resolve(j)))
                .timeout(const Duration(seconds: 60)),
          );
          if (!_valid(j, version)) return;
          grant.validate();
          final run = _running[j]!;
          run.data?.end();
          run.data = grant.fromPlayer ? _SharedDownload(j, grant) : null;
          if (!run.resolved.isCompleted) run.resolved.complete();
          final client = transportFactory();
          _running[j]!.transport = client;
          try {
            if (singleStream && grant.format == 'mp4') {
              await _forgetPieces(_partsFolder(root, j));
              j
                .._validator = null
                .._extension = 'mp4'
                .._mapHash = null
                .._parts = 0
                .._done = 0
                .._total = null
                .._bytes = 0;
              await _receive(j, version, grant, client);
            } else if (grant.fromPlayer &&
                client is SegmentTransport &&
                (grant.format != 'mp4' || j._validator == null)) {
              await _segmented(j, version, grant, client);
            } else if (grant.format == 'mp4') {
              await _receive(j, version, grant, client);
            } else {
              throw const TransferFailure('UNSUPPORTED_MEDIA');
            }
          } finally {
            client.cancel();
            _running[j]!.transport = null;
          }
          if (j.state == DownloadState.completed) {
            trace?.record(
                j.storedOnly ? RuntimeStage.stored : RuntimeStage.downloaded,
                level: j.storedOnly ? LogLevel.warning : LogLevel.info,
                code: j.failure,
                bytes: j.bytes,
                total: j.partCount > 0 ? j.partCount : null,
                ms: timer?.elapsedMilliseconds);
            // Only reclaim a previous rendition after publishing its replacement.
            try {
              await _forgetEncrypted(j, keepCurrent: true);
            } on TransferFailure {
              // A temporarily locked vault can be cleaned on explicit removal.
            } on FileSystemException {
              // Keep the successfully published file available.
            }
          }
          return;
        } on TransferFailure catch (e) {
          if (attempt == 1) rethrow;
          if (e.code == 'RANGE_UNSUPPORTED' || e.status == 416) {
            trace?.record(RuntimeStage.downloadRefresh,
                level: LogLevel.warning,
                code: e.code,
                status: e.status,
                ms: timer?.elapsedMilliseconds,
                retry: 1);
            singleStream = true;
            continue;
          }
          if (!['EXPIRED', 'STALE_RANGE', 'OFFLINE_KEY_EXPIRED']
              .contains(e.code)) rethrow;
          trace?.record(RuntimeStage.downloadRefresh,
              level: LogLevel.warning,
              code: e.code,
              status: e.status,
              ms: timer?.elapsedMilliseconds,
              retry: 1);
          if (e.code == 'STALE_RANGE') {
            j._validator = null;
            j._total = null;
          }
        }
      }
    } catch (e, stack) {
      if (_valid(j, version)) {
        j._state = DownloadState.failed;
        j._failure = e is TransferFailure
            ? e.code
            : e is FileSystemException
                ? 'FILE_IO'
                : e is TimeoutException
                    ? 'TIMEOUT'
                    : 'UNAVAILABLE';
        j._resumeOnWifi = _wifiFailures.contains(j.failure);
        trace?.record(RuntimeStage.downloadFailed,
            level: LogLevel.error,
            code: j.failure,
            status: e is TransferFailure ? e.status : null,
            ms: timer?.elapsedMilliseconds,
            bytes: j.bytes,
            total: j.partCount > 0 ? j.partCount : null,
            error: e,
            stack: stack);
      }
    } finally {
      if (j.state == DownloadState.downloading ||
          j.state == DownloadState.resolving) j._state = DownloadState.paused;
      try {
        await _checkpoint(j);
      } catch (e, stack) {
        trace?.record(RuntimeStage.checkpointFailed,
            level: LogLevel.error,
            code: 'CHECKPOINT_FAILED',
            error: e,
            stack: stack);
        j._state = DownloadState.failed;
        j._failure = 'CHECKPOINT_FAILED';
        _notify();
      }
    }
  }

  Future<void> _receive(
      DownloadItem j, int version, TransferGrant grant, Transport client,
      {TransferResponse? whole}) async {
    final file = _path(j, true);
    final hasFile = await _regular(file, writing: true);
    if (!_valid(j, version)) return;
    final offset = hasFile && j._validator != null ? await file.length() : 0;
    final r = whole ??
        await _wait<TransferResponse>(
            j, client.open(grant, offset, j._validator));
    if (!_valid(j, version)) return;
    bool append = false;
    if (r.status == 206) {
      final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(r.range ?? '');
      if (offset == 0 ||
          m == null ||
          int.parse(m[1]!) != offset ||
          int.parse(m[2]!) != int.parse(m[3]!) - 1 ||
          int.parse(m[3]!) != j.total ||
          r.length != j.total! - offset ||
          r.etag != j._validator) {
        throw const TransferFailure('STALE_RANGE');
      }
      append = true;
    } else if (r.status == 200 &&
        (r.length > 0 || grant.fromPlayer && r.length < 0)) {
      j._total = r.length > 0 ? r.length : null;
      final tag = r.etag;
      j._validator =
          tag != null && RegExp(r'^"[a-zA-Z0-9._:-]{1,128}"$').hasMatch(tag)
              ? tag
              : null;
      j._bytes = 0;
    } else {
      throw const TransferFailure('INVALID_RESPONSE');
    }
    if (append) j._bytes = offset;
    final stillPresent = await _regular(file, writing: true);
    if (append && (!stillPresent || await file.length() != offset)) {
      throw const TransferFailure('STALE_RANGE');
    }
    if (!_valid(j, version)) return;
    final output = await file.open(
      mode: append ? FileMode.append : FileMode.write,
    );
    try {
      if (!_valid(j, version)) return;
      j._state = DownloadState.downloading;
      j._speed = 0;
      final data = _running[j]!.data;
      data?.beginSingle();
      int sampled = j._bytes;
      await _checkpoint(j);
      final sw = Stopwatch()..start();
      final pending = StreamIterator(
        r.stream.timeout(const Duration(seconds: 25)),
      );
      try {
        while (_valid(j, version) && await _wait(j, pending.moveNext())) {
          if (!_valid(j, version)) return;
          final chunk = pending.current;
          if (j.total != null && j.bytes + chunk.length > j.total!)
            throw const TransferFailure('LENGTH_MISMATCH');
          await output.writeFrom(chunk);
          j._bytes += chunk.length;
          data?.notify();
          if (sw.elapsedMilliseconds >= 650) {
            final rate =
                ((j._bytes - sampled) * 1000 / sw.elapsedMilliseconds).round();
            j._speed =
                j._speed == 0 ? rate : ((j._speed + rate * 2) / 3).round();
            sampled = j._bytes;
            sw.reset();
            await _checkpoint(j);
          }
        }
      } finally {
        await pending.cancel();
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (!_valid(j, version)) return;
    j._total ??= j.bytes;
    if (j.bytes != j.total || j.bytes < 12)
      throw const TransferFailure('INCOMPLETE');
    if (!await _regular(file)) throw const TransferFailure('FILE_IO');
    final signature =
        await file.openRead(4, 8).fold<List<int>>([], (a, b) => a..addAll(b));
    if (ascii.decode(signature, allowInvalid: true) != 'ftyp') {
      j._validator = null;
      throw const TransferFailure('INVALID_MP4');
    }
    j._digest = (await sha256.bind(file.openRead()).first).toString();
    if (!_valid(j, version)) return;
    _legacyCompleted.remove(j.id);
    final destination = _path(j, false);
    await _regular(destination, writing: true);
    if (!_valid(j, version)) return;
    final finalFile = await file.rename(destination.path);
    j._verifiedModified =
        (await finalFile.lastModified()).microsecondsSinceEpoch;
    j._state = DownloadState.completed;
    j._failure = null;
    j._validator = null;
    _running[j]?.data?.published();
  }

  Future<void> close() async {
    _closed = true;
    for (final timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    final pending = <Future<void>>[];
    for (final j in _running.keys.toList()) {
      if (_liveStates.contains(j.state)) _holdForWifi(j);
      _interrupt(j);
      pending.add(_running[j]!.done);
    }
    await Future.wait(pending);
    await Future.wait(
        _saving.values.toList().map((f) => f.catchError((Object _) {})));
  }
}
