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
  late final String id = sha256
      .convert(
        utf8.encode(
          jsonEncode([sourceId, videoId, lineId, episodeId, quality]),
        ),
      )
      .toString();
  DownloadState _state = DownloadState.queued;
  int _bytes = 0;
  int _parts = 0, _done = 0, _workers = 0;
  bool _joining = false;
  String _extension = 'mp4';
  bool get encrypted => _extension == 'hlsenc';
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
      if (!item.encrypted ||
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
        !const {'ts', 'mp4', 'media', 'hlsenc'}.contains(item._extension) ||
        item._mapHash != null && !_shaText.hasMatch(item._mapHash!))
      throw const FormatException('Invalid part checkpoint');
    item._validator = json['validator'] as String?;
    item._failure = json['errorCode'] as String?;
    item._total = json['total'] as int?;
    item._bytes = json['bytes'] as int;
    item._digest = json['sha256'] as String?;
    item._verifiedModified = json['verifiedModified'] as int?;
    item._state = DownloadState.values.byName(json['status'] as String);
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

/// One writer at a time. Change state before interrupting I/O, then wait for
/// the old writer to close the partial file before another worker may start.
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
    this.transportFactory = HttpsTransport.new,
  });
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
  final Transport Function() transportFactory;
  final Map<String, DownloadItem> _jobs = {};
  List<DownloadItem> get items => List.unmodifiable(_jobs.values);
  bool _blocked = false, _closed = false, _started = false;
  DownloadItem? _active;
  Transport? _transport;
  List<_PartWorker> _lanes = const [];
  int _generation = 0;
  Future<void>? _worker;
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
    try {
      await _checkpoint(item);
    } catch (_) {
      _jobs.remove(item.id);
      rethrow;
    }
    _pump();
    return true;
  }

  Future<void> pause(String id) async {
    final j = _jobs[id];
    if (j == null || j.state == DownloadState.completed) return;
    j._state = DownloadState.paused;
    if (j == _active) {
      _interrupt();
      await _worker;
    }
    if (_jobs[id] == j) await _checkpoint(j);
  }

  Future<void> resume(String id) async {
    final j = _jobs[id];
    if (j == null ||
        ![DownloadState.failed, DownloadState.paused].contains(j.state)) return;
    if (!enabled(j.sourceId)) throw const TransferFailure('DOWNLOAD_DENIED');
    j._state = DownloadState.queued;
    j._failure = null;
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
            ? const {
                DownloadState.queued,
                DownloadState.resolving,
                DownloadState.downloading
              }.contains(j.state)
            : j.state == toResume && enabled(j.sourceId))
        .toList();
    if (selected.isEmpty) return 0;
    _batchBusy = true;
    try {
      for (final j in selected) {
        j._state = pausing ? DownloadState.paused : DownloadState.queued;
        if (!pausing) j._failure = null;
        j._speed = 0;
      }
      _notify();
      if (pausing && selected.contains(_active)) {
        _interrupt();
        await _worker;
      }
      var changed = 0;
      var failure = false;
      for (final j in selected) {
        if (_closed || _jobs[j.id] != j) continue;
        if (!pausing && !enabled(j.sourceId)) j._state = DownloadState.paused;
        try {
          await save(j.id, j.toJson());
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

  Future<void> _forgetEncrypted(DownloadItem j) async {
    final file = File('${root.path}/${j.id}.hlsenc');
    final index = File('${file.path}.ci-index');
    if (!j.encrypted && !await _regular(file) && !await _regular(index)) return;
    try {
      await hlsVault?.remove(j.id);
    } catch (_) {
      throw const TransferFailure('OFFLINE_KEY_STORAGE');
    }
    if (await _regular(file)) await file.delete();
    if (await _regular(index)) await index.delete();
  }

  Future<void> remove(String id) async {
    final j = _jobs[id];
    if (j == null) return;
    await pause(id);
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
          j.state == DownloadState.completed &&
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
            d.state == DownloadState.completed)
        .toList();
    all.sort((a, b) {
      final x = (a.episodeOrder ?? 0x7fffffff)
          .compareTo(b.episodeOrder ?? 0x7fffffff);
      return x == 0 ? a.created.compareTo(b.created) : x;
    });
    final ids = <String>{};
    return all.where((j) => ids.add(j.episodeId)).toList(growable: false);
  }

  Future<Uri?> local(String id, {bool verify = false}) async {
    final j = _jobs[id];
    if (j == null || j.state != DownloadState.completed) return null;
    final file = _path(j, false);
    try {
      if (!await _regular(file)) throw const TransferFailure('FILE_MISSING');
      if (j._mapHash != null) {
        final index = File('${file.path}.ci-index');
        if (!await _regular(index) ||
            await index.length() > 2097152 ||
            sha256.convert(await index.readAsBytes()).toString() !=
                j._mapHash) {
          throw const TransferFailure('FILE_DAMAGED');
        }
      }
      if (j._extension == 'hlsenc') {
        if (j._mapHash == null) throw const TransferFailure('FILE_DAMAGED');
        final keys = await OfflineHlsKeys.load(hlsVault, j.id, j._mapHash!);
        j._offlineUntil = keys.validUntil.millisecondsSinceEpoch;
        keys.close();
        if (j._failure == 'OFFLINE_KEY_STORAGE') j._failure = null;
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
      if (changed) {
        j._verifiedModified = modified;
        await _checkpoint(j);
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

  void prioritizePlayback(bool busy) {
    if (_blocked == busy) return;
    _blocked = busy;
    if (busy && _active != null) {
      final j = _active!;
      if (j.state == DownloadState.resolving ||
          j.state == DownloadState.downloading) {
        j._state = DownloadState.queued;
        _interrupt();
        _notify();
      }
    } else if (!busy) {
      _pump();
    }
  }

  void _notify() {
    if (!_closed) onChange?.call();
  }

  Future<void> _checkpoint(DownloadItem j) async {
    await save(j.id, j.toJson());
    _notify();
  }

  void Function()? _interruptCurrent;
  void _interrupt() {
    _generation++;
    cancelResolution?.call();
    for (final lane in _lanes) {
      lane.cancel();
    }
    _transport?.cancel();
    _interruptCurrent?.call();
  }

  void _pump() {
    if (_closed || _blocked || _batchBusy || _worker != null) return;
    for (final j in _jobs.values) {
      if (j.state != DownloadState.queued || !enabled(j.sourceId)) continue;
      _active = j;
      _worker = _run(j, ++_generation).whenComplete(() {
        _active = null;
        _transport = null;
        _worker = null;
        _interruptCurrent = null;
        _pump();
      });
      return;
    }
  }

  bool _valid(DownloadItem j, int version) =>
      version == _generation && !_closed && !_blocked && enabled(j.sourceId);
  Future<T> _wait<T>(Future<T> f) async {
    final interrupt = Completer<T>();
    void cancel() {
      if (!interrupt.isCompleted)
        interrupt.completeError(const TransferFailure('CANCELLED'));
    }

    _interruptCurrent = cancel;
    try {
      return await Future.any([f, interrupt.future]);
    } finally {
      _interruptCurrent = null;
    }
  }

  Future<void> _run(DownloadItem j, int version) async {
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
            resolve(j).timeout(const Duration(seconds: 60)),
          );
          if (!_valid(j, version)) return;
          grant.validate();
          final client = transportFactory();
          _transport = client;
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
            _transport = null;
          }
          if (j.state == DownloadState.completed && !j.encrypted) {
            // A signed URL may refresh to a clear rendition. Reclaim the old
            // encrypted file only after its replacement has completed.
            try {
              await _forgetEncrypted(j);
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
            singleStream = true;
            continue;
          }
          if (!['EXPIRED', 'STALE_RANGE', 'OFFLINE_KEY_EXPIRED']
              .contains(e.code)) rethrow;
          if (e.code == 'STALE_RANGE') {
            j._validator = null;
            j._total = null;
          }
        }
      }
    } catch (e) {
      if (_valid(j, version)) {
        j._state = DownloadState.failed;
        j._failure = e is TransferFailure
            ? e.code
            : e is FileSystemException
                ? 'FILE_IO'
                : e is TimeoutException
                    ? 'TIMEOUT'
                    : 'UNAVAILABLE';
      }
    } finally {
      if (j.state == DownloadState.downloading ||
          j.state == DownloadState.resolving) j._state = DownloadState.paused;
      try {
        await _checkpoint(j);
      } catch (_) {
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
        await _wait<TransferResponse>(client.open(grant, offset, j._validator));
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
      int sampled = j._bytes;
      await _checkpoint(j);
      final sw = Stopwatch()..start();
      final pending = StreamIterator(
        r.stream.timeout(const Duration(seconds: 25)),
      );
      try {
        while (_valid(j, version) && await _wait(pending.moveNext())) {
          if (!_valid(j, version)) return;
          final chunk = pending.current;
          if (j.total != null && j.bytes + chunk.length > j.total!)
            throw const TransferFailure('LENGTH_MISMATCH');
          await output.writeFrom(chunk);
          j._bytes += chunk.length;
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
  }

  Future<void> close() async {
    _closed = true;
    _interrupt();
    await _worker;
  }
}
