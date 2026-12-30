part of 'queue.dart';

typedef _SavedPart = ({
  String file,
  String hash,
  int length,
  bool rawOnly,
  int? resourceSize
});
final _partName =
    RegExp(r'^([a-f0-9]{64})-([0-9]{1,5})-([a-f0-9]{64})(-raw)?\.chunk$');
final _pendingName = RegExp(r'^write-[0-9]{1,5}\.tmp$');
final _shaText = RegExp(r'^[a-f0-9]{64}$');

/// The only durable metadata for a partial transfer is inside the private
/// per-job directory. A name binds a validated payload to its plan and order.
Directory _partsFolder(Directory root, DownloadItem j) =>
    Directory('${root.path}/.${j.id}.parts');

Future<void> _forgetPieces(Directory folder) async {
  if (await FileSystemEntity.type(folder.path, followLinks: false) ==
      FileSystemEntityType.notFound) return;
  await _checkFolder(folder);
  bool unknown = false;
  await for (final entry in folder.list(followLinks: false)) {
    final name = entry.uri.pathSegments.last;
    if (entry is File &&
        (_partName.hasMatch(name) || _pendingName.hasMatch(name))) {
      if (await DownloadQueue._regular(entry)) await entry.delete();
    } else {
      unknown = true;
    }
  }
  if (!unknown) await folder.delete();
}

Future<List<_SavedPart?>> _recoverParts(Directory folder, _SegmentPlan plan,
    {bool inspectOnly = false}) async {
  final rows = List<_SavedPart?>.filled(plan.parts.length, null);
  if (inspectOnly) {
    if (!await folder.exists()) return rows;
  } else {
    await folder.create();
  }
  await _checkFolder(folder);
  await for (final item in folder.list(followLinks: false)) {
    if (item is! File) continue;
    final name = item.uri.pathSegments.last;
    final m = _partName.firstMatch(name);
    if (m == null && !_pendingName.hasMatch(name)) continue;
    if (!await DownloadQueue._regular(item)) continue;
    if (m == null) {
      if (!inspectOnly) await item.delete();
      continue;
    }
    final previous = int.parse(m[2]!);
    final exact = m[1] == plan.identity;
    final related = plan.related;
    final n = exact
        ? previous
        : (m[1] == related?.identity ? related?.index[previous] : null);
    // A changed site response must not destroy pieces from a good transfer.
    // Unknown plans and omitted inserts can only be cleaned after a verified
    // final file, or when the user explicitly removes the job.
    if (n == null || n < 0 || n >= rows.length || rows[n] != null) continue;
    final length = await item.length();
    final expected = plan.parts[n].expected;
    if (length > 0 &&
        length <= 134217728 &&
        (expected == null || length == expected) &&
        (await sha256.bind(item.openRead()).first).toString() == m[3]) {
      rows[n] = (
        file: item.path,
        length: length,
        hash: m[3]!,
        resourceSize: null,
        rawOnly: m[4] != null
      );
      continue;
    }
    if (!inspectOnly && exact) await item.delete();
  }
  return rows;
}

extension _SegmentedJob on DownloadQueue {
  Future<void> _segmented(DownloadItem job, int generation, TransferGrant grant,
      SegmentTransport client) async {
    final planner = _Planner(client, grant,
        resuming: job._parts > 0,
        hasVault: hlsVault != null,
        data: _running[job]!.data,
        trace: _running[job]!.trace);
    try {
      await _transferPlan(job, generation, grant, client, planner);
    } finally {
      planner.close();
    }
  }

  // Revalidate the original ciphertext before renewing a time-limited grant.
  // A changed key, IV, section or playlist requires a different plan.
  Future<bool> _renew(
      DownloadItem job, int generation, _SegmentPlan plan) async {
    final keys = plan.keys;
    final indexHash = job._mapHash;
    if ((keys == null && plan.offlineIssue == null) ||
        indexHash == null ||
        job._extension != 'hlsenc' ||
        job._digest == null ||
        job._done != plan.parts.length) return false;
    final file = _path(job, false);
    final index = File('${file.path}.ci-index');
    if (!await DownloadQueue._regular(file) ||
        !await DownloadQueue._regular(index) ||
        await index.length() > 2097152 ||
        await file.length() != job.total) return false;
    final bytes = await index.readAsBytes();
    if (OfflineHlsKeys.indexDigest(bytes) != indexHash) return false;
    final raw = jsonDecode(utf8.decode(bytes));
    if (raw is! Map ||
        raw['version'] != 2 ||
        raw['rawOnly'] == true ||
        raw['plan'] != plan.identity ||
        raw['sha256'] != job.digest) return false;
    String? digest;
    final check = sha256
        .startChunkedConversion(_DigestSink((d) => digest = d.toString()));
    try {
      await for (final block in file.openRead()) {
        if (!_valid(job, generation)) return true;
        check.add(block);
      }
    } finally {
      check.close();
    }
    if (digest != job.digest) return false;
    if (!_valid(job, generation)) return true;
    if (keys != null) await keys.persist(hlsVault!, job.id, indexHash);
    if (_valid(job, generation)) {
      job
        .._offlineUntil = keys?.validUntil.millisecondsSinceEpoch
        .._failure = plan.offlineIssue
        .._state = DownloadState.completed;
    }
    return true;
  }

  Future<void> _transferPlan(DownloadItem job, int generation,
      TransferGrant grant, SegmentTransport client, _Planner planner) async {
    final (plan, whole) = await _wait(job, planner.build());
    if (!_valid(job, generation)) {
      if (whole != null) await _drop(whole);
      return;
    }
    if (plan != null && await _renew(job, generation, plan)) return;
    if (!_valid(job, generation)) {
      if (whole != null) await _drop(whole);
      return;
    }
    final folder = _partsFolder(root, job);
    if (plan == null) {
      if (job._parts > 0) await _forgetPieces(folder);
      job._parts = job._done = 0;
      job._extension = 'mp4';
      job._mapHash = null;
      return _receive(job, generation, grant, client, whole: whole);
    }
    final saved = await _recoverParts(folder, plan);
    if (!_valid(job, generation)) return;
    final todo = _PartSchedule(saved);
    final concurrency = min(4, todo.count);
    job
      .._extension = plan.extension
      .._offlineUntil = plan.keys?.validUntil.millisecondsSinceEpoch
      .._mapHash = null
      .._validator = null
      .._done = saved.length - todo.count
      .._parts = plan.parts.length
      .._bytes =
          saved.whereType<_SavedPart>().fold<int>(0, (n, p) => n + p.length)
      .._total = plan.total
      .._workers = concurrency
      .._speed = 0
      .._state = DownloadState.downloading;
    final data = _running[job]!.data;
    final trace = _running[job]!.trace;
    trace?.record(RuntimeStage.downloadPlan,
        format:
            MediaFormat.values.where((v) => v.name == grant.format).firstOrNull,
        total: job._parts,
        value: job._done,
        bytes: job._bytes);
    data?.beginParts(plan, saved, todo);
    await _checkpoint(job);
    if (!_valid(job, generation)) return;
    var bytes = 0;
    final speed = Stopwatch()..start(), checkpoint = Stopwatch()..start();
    void report(int n) {
      if (!_valid(job, generation)) return;
      bytes += n;
      if (speed.elapsedMilliseconds < 480) return;
      final sample = (bytes * 1000 / speed.elapsedMilliseconds).round();
      job._speed =
          job._speed > 0 ? ((job._speed + sample * 2) / 3).round() : sample;
      bytes = 0;
      speed.reset();
      _notify();
    }

    final team = [
      for (int i = 0; i < concurrency; i++) _PartWorker(client, grant, report)
    ];
    _running[job]!.lanes = team;
    Object? error;
    void abort(Object e) {
      error ??= e;
      for (final worker in team) {
        worker.cancel();
      }
      client.cancel();
    }

    Future<void> run(_PartWorker worker, int number) async {
      try {
        if (worker.cancelled || !_valid(job, generation)) return;
        await worker.start(number);
        while (_valid(job, generation) && error == null) {
          final i = todo.next();
          if (i == null) return;
          final file = File('${folder.path}/write-$i.tmp');
          final request = (
            number: i,
            part: plan.parts[i],
            path: file.path,
            opaque: plan.extension == 'mediaenc'
          );
          _PartResult result;
          for (int attempt = 0;; attempt++) {
            if (!_valid(job, generation) || error != null) return;
            final started = trace == null ? null : (Stopwatch()..start());
            try {
              result = await worker.write(request);
              break;
            } catch (e, stack) {
              if (!_valid(job, generation) || error != null) return;
              final retry = attempt < 2 && _transient(e);
              trace?.record(
                  retry
                      ? RuntimeStage.fragmentRetry
                      : RuntimeStage.segmentFailed,
                  level: retry ? LogLevel.warning : LogLevel.error,
                  code: _failureCode(e),
                  status: e is TransferFailure ? e.status : null,
                  ms: started?.elapsedMilliseconds,
                  part: i + 1,
                  total: job._parts,
                  retry: retry ? attempt + 1 : null,
                  error: e,
                  stack: retry ? null : stack);
              if (!retry) rethrow;
              await Future<void>.delayed(
                  Duration(milliseconds: 220 * (1 << attempt)));
            }
          }
          final suffix = result.rawOnly ? '-raw' : '';
          final name = '${plan.identity}-$i-${result.hash}$suffix.chunk';
          final finalFile = File('${folder.path}/$name');
          await _checkFolder(folder);
          if (!await DownloadQueue._regular(file) ||
              await FileSystemEntity.type(finalFile.path, followLinks: false) !=
                  FileSystemEntityType.notFound)
            throw const TransferFailure('FILE_IO');
          await file.rename(finalFile.path);
          saved[i] = (
            file: finalFile.path,
            length: result.length,
            hash: result.hash,
            resourceSize: result.resourceSize,
            rawOnly: result.rawOnly
          );
          job._bytes += result.length;
          job._done++;
          data?.notify();
          if (checkpoint.elapsedMilliseconds >= 650 ||
              job._done == job._parts) {
            checkpoint.reset();
            await _checkpoint(job);
          } else if (job._done == 1 || job._done % 4 == 0) {
            _notify();
          }
        }
      } catch (e) {
        abort(e);
      }
    }

    try {
      await Future.wait(
          [for (final (index, worker) in team.indexed) run(worker, index)]);
    } finally {
      await Future.wait(team.map((w) => w.close()));
      _running[job]!.lanes = const [];
      job._workers = 0;
      job._speed = 0;
    }
    if (!_valid(job, generation)) return;
    if (error != null) throw error!;
    if (saved.any((v) => v == null)) throw const TransferFailure('INCOMPLETE');
    await _wait(job, planner.verifyPrefix(plan));
    if (!_valid(job, generation)) return;
    job._joining = true;
    trace?.record(RuntimeStage.assembling,
        level: LogLevel.debug, total: job._parts, bytes: job._bytes);
    _notify();
    try {
      await _assemble(job, generation, plan, saved.cast<_SavedPart>());
      if (job.state == DownloadState.completed) {
        await _checkpoint(job);
        try {
          await _forgetPieces(folder);
        } on FileSystemException {/* recoverable residue */}
      }
    } finally {
      job._joining = false;
    }
  }

  Future<void> _assemble(DownloadItem job, int version, _SegmentPlan plan,
      List<_SavedPart> saved) async {
    final file = _path(job, true);
    await DownloadQueue._regular(file, writing: true);
    final handle = await file.open(mode: FileMode.write);
    final layout = <List<Object>>[];
    String? hash;
    final digest =
        sha256.startChunkedConversion(_DigestSink((d) => hash = d.toString()));
    int size = 0;
    try {
      for (final (i, part) in saved.indexed) {
        if (!_valid(job, version)) return;
        final input = File(part.file);
        await _checkFolder(input.parent);
        if (!await DownloadQueue._regular(input))
          throw const TransferFailure('FILE_MISSING');
        String? chunkHash;
        final chunk = sha256.startChunkedConversion(
            _DigestSink((d) => chunkHash = d.toString()));
        int length = 0;
        await for (final data in input.openRead()) {
          if (!_valid(job, version)) return;
          length += data.length;
          if (length > part.length)
            throw const TransferFailure('LENGTH_MISMATCH');
          chunk.add(data);
          digest.add(data);
          await handle.writeFrom(data);
        }
        chunk.close();
        if (chunkHash != part.hash || length != part.length)
          throw const TransferFailure('FILE_DAMAGED');
        size += length;
        if (plan.indexed) {
          final spec = plan.parts[i];
          layout.add([
            length,
            spec.durationUs,
            spec.flags,
            if (plan.extension != 'mediaenc')
              if (spec.cipher case final cipher?) ...[cipher.slot, cipher.iv]
          ]);
        }
      }
      digest.close();
      await handle.flush();
    } finally {
      await handle.close();
    }
    if (!_valid(job, version)) return;
    if (size != job._bytes ||
        plan.total != null && size != plan.total ||
        hash == null ||
        !await DownloadQueue._regular(file) ||
        await file.length() != size)
      throw const TransferFailure('LENGTH_MISMATCH');
    _legacyCompleted.remove(job.id);
    final target = _path(job, false);
    await DownloadQueue._regular(target, writing: true);
    final map = File('${target.path}.ci-index');
    final previous = await DownloadQueue._regular(map, writing: true);
    var offlineIssue = plan.offlineIssue;
    if (plan.indexed) {
      final rawOnly =
          job._extension == 'mediaenc' || saved.any((s) => s.rawOnly);
      if (rawOnly) offlineIssue = 'OFFLINE_ENCRYPTED_ONLY';
      final keys = rawOnly ? null : plan.keys;
      final bytes = utf8.encode(jsonEncode({
        'version': job._extension == 'mediaenc'
            ? 3
            : job.encrypted
                ? 2
                : 1,
        if (rawOnly) 'rawOnly': true,
        'size': size,
        'sha256': hash,
        'layout': layout,
        if (job.encrypted) 'plan': plan.identity,
      }));
      if (bytes.length > 2097152) throw const TransferFailure('TOO_LARGE');
      final mapHash = OfflineHlsKeys.indexDigest(bytes);
      if (keys != null) {
        if (!_valid(job, version)) return;
        try {
          await keys.persist(hlsVault!, job.id, mapHash);
        } on TransferFailure catch (e) {
          if (e.code != 'OFFLINE_KEY_STORAGE' &&
              e.code != 'OFFLINE_KEY_EXPIRED') rethrow;
          offlineIssue = e.code;
        }
        if (!_valid(job, version)) return;
      }
      job._mapHash = mapHash;
      await map.writeAsBytes(bytes, flush: true);
    } else if (previous) {
      await map.delete();
    }
    if (!_valid(job, version)) return;
    final output = await file.rename(target.path);
    job._verifiedModified =
        (await output.lastModified()).microsecondsSinceEpoch;
    job
      .._total = size
      .._offlineUntil = offlineIssue == null ? job._offlineUntil : null
      .._digest = hash
      .._state = DownloadState.completed
      .._failure = offlineIssue
      .._validator = null;
    _running[job]?.data?.published();
  }
}
