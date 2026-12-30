part of 'queue.dart';

/// A bounded contiguous region in the *original* resource's byte space.
/// No path, grant or key material is returned to the native player.
typedef DownloadBlock = ({
  int start,
  int total,
  Uint8List bytes,
  String? validator,
});

/// A decoder can request a distant piece while workers are writing earlier
/// ones. Ownership is assigned synchronously, exactly once per missing index.
final class _PartSchedule {
  _PartSchedule(List<_SavedPart?> saved)
      : _pending = [for (final part in saved) part == null],
        count = saved.where((part) => part == null).length;
  final List<bool> _pending;
  final int count;
  final _urgent = <int>[];
  int _cursor = 0;

  void prefer(int index) {
    if (!_pending[index]) return;
    _urgent.remove(index);
    _urgent.add(index);
    if (_urgent.length > 8) _urgent.removeAt(0);
  }

  int? next() {
    while (_urgent.isNotEmpty) {
      final index = _urgent.removeLast();
      if (_pending[index]) {
        _pending[index] = false;
        return index;
      }
    }
    while (_cursor < _pending.length && !_pending[_cursor]) {
      _cursor++;
    }
    if (_cursor == _pending.length) return null;
    _pending[_cursor] = false;
    return _cursor++;
  }
}

/// This object belongs to one resolution attempt. It is never serialized.
/// Workers publish only fully verified, atomically renamed pieces. The
/// read-only view never sees a worker's temporary file or any offline key.
final class _SharedDownload {
  _SharedDownload(this.job, this.grant);
  final DownloadItem job;
  final TransferGrant grant;
  final lists = <Uri, ({Uri effective, Uint8List bytes})>{};
  int _listBytes = 0;
  List<_Part>? parts;
  List<_SavedPart?>? saved;
  _PartSchedule? schedule;
  final indices = <Uri, List<int>>{};
  bool single = false, closed = false, opaque = false;
  String? singleValidator;
  String? publishedDigest;

  void published() {
    publishedDigest = job.digest;
    notify();
  }

  Completer<void>? _change;
  Future<void> get changed => (_change ??= Completer<void>()).future;
  void notify() {
    _change?.complete();
    _change = null;
  }

  void end() {
    closed = true;
    schedule = null;
    lists.clear();
    notify();
  }

  void manifest(Uri uri, Uri effective, Uint8List data) {
    if (closed || _listBytes + data.length > 2097152) return;
    lists[uri] = (effective: effective, bytes: data);
    _listBytes += data.length;
    notify();
  }

  void beginSingle() {
    if (closed) return;
    single = true;
    singleValidator = job._validator;
    notify();
  }

  void beginParts(
      _SegmentPlan plan, List<_SavedPart?> rows, _PartSchedule todo) {
    if (closed) return;
    opaque = plan.extension == 'mediaenc';
    if (!opaque) {
      parts = plan.parts;
      saved = rows;
      schedule = todo;
      if (grant.format != 'mp4') {
        for (final (i, part) in plan.parts.indexed) {
          (indices[part.url] ??= []).add(i);
        }
      }
    }
    notify();
  }

  // After assembly the piece directory can disappear between any two reads.
  // An existing viewer switches to the equivalent slice of the final file.
  List<int>? _offsets;
  int offset(int index) {
    final offsets = _offsets ??= [0];
    while (offsets.length <= index) {
      offsets.add(offsets.last + saved![offsets.length - 1]!.length);
    }
    return offsets[index];
  }
}

/// An episode-specific, read-only view for an existing player. Access to a
/// single job also requires matching the complete resolved URI (including
/// its query). Readers never initiate a download or resume a paused one.
final class DownloadPlayback {
  DownloadPlayback._(this._queue, this.id);
  final DownloadQueue _queue;
  final String id;
  _SharedDownload? _last;

  DownloadItem? get item => _queue._closed ? null : _queue._jobs[id];
  _SharedDownload? get _current {
    final j = item;
    if (j == null || !_queue.enabled(j.sourceId)) return null;
    if (j.state == DownloadState.completed) {
      final last = _last;
      if (!j.canPlayOffline ||
          last == null ||
          last.job != j ||
          last.publishedDigest == null ||
          last.publishedDigest != j.digest) return null;
      return last;
    }
    final run = _queue._running[j];
    if (!_liveStates.contains(j.state) || run == null || run.interrupted)
      return null;
    final current = run.data;
    if (current == null || current.closed) return null;
    return _last = current;
  }

  /// Join an already resolving task briefly. Normal online playback remains
  /// available if the downloader is queued, slow, stale or paused.
  Future<MediaTarget?> target() async {
    final run = _queue._running[item];
    if (run == null || run.interrupted) return null;
    if (!run.resolved.isCompleted) {
      await run.resolved.future
          .timeout(const Duration(milliseconds: 550), onTimeout: () {});
    }
    final grant = _current?.grant;
    final media = grant?.media;
    if (grant == null ||
        media == null ||
        grant.url != media.url ||
        grant.format != media.type ||
        media.isExpired(margin: const Duration(seconds: 10))) return null;
    return media;
  }

  bool matches(Uri entry) => _current?.grant.url == entry;

  Future<TransferResponse?> playlist(Uri entry, Uri uri) async {
    final d = _current;
    if (d == null || d.grant.url != entry || d.grant.format == 'mp4')
      return null;
    if (uri == entry &&
        !d.lists.containsKey(uri) &&
        !d.closed &&
        d.parts == null) {
      await d.changed
          .timeout(const Duration(milliseconds: 400), onTimeout: () {});
    }
    final value = d.lists[uri];
    if (value == null || d != _current || d.opaque) return null;
    return TransferResponse(200, value.bytes.length, Stream.value(value.bytes),
        effective: value.effective);
  }

  /// A read waits only briefly for this task's writer. A miss means the
  /// existing online gateway should use its normal validated network path.
  Future<DownloadBlock?> read(
    Uri entry,
    Uri resource, {
    int? start = 0,
    int? end,
    bool Function()? cancelled,
    Duration wait = const Duration(milliseconds: 900),
  }) async {
    final d = _current;
    if (d == null ||
        d.grant.url != entry ||
        d.opaque ||
        start == null && (end == null || end <= 0) ||
        start != null && start < 0) return null;
    final mp4 = d.grant.format == 'mp4';
    if (mp4 && resource != entry) return null;
    final clock = Stopwatch()..start();
    bool valid() => !d.opaque && d == _current && cancelled?.call() != true;
    Future<bool> waitForChange() async {
      final budget = wait - clock.elapsed;
      if (budget <= Duration.zero || d.closed || !valid()) return false;
      try {
        await d.changed.timeout(budget);
        return valid();
      } on TimeoutException {
        return false;
      }
    }

    while (d.parts == null && !d.single) {
      if (!await waitForChange()) return null;
    }
    final job = d.job;
    int? index;
    int? total = mp4 ? job.total : null;
    int base = 0;
    if (mp4) {
      if (total == null || total < 12) return null;
      final pos = start ?? max(0, total - end!);
      if (pos >= total) return null;
      if (!d.single) {
        final parts = d.parts!;
        index = pos ~/ parts.first.expected!;
        if (index >= parts.length) return null;
        base = parts[index].from!;
      }
    } else {
      final parts = d.parts!;
      final ids = d.indices[resource];
      if (ids == null) return null;
      for (final i in ids) {
        final p = parts[i];
        if (p.from == null ||
            start != null &&
                start >= p.from! &&
                start <= p.to! &&
                end != null &&
                end <= p.to!) {
          index = i;
          base = p.from ?? 0;
          break;
        }
      }
      if (index == null) return null;
    }

    final int length;
    _SavedPart? saved;
    if (index != null) {
      while ((saved = d.saved![index]) == null) {
        d.schedule?.prefer(index);
        if (!await waitForChange()) return null;
      }
      final part = d.parts![index];
      if (!mp4) total = part.from == null ? saved!.length : saved!.resourceSize;
      if (total == null) return null;
      length = saved!.length;
    } else {
      final pos = start ?? max(0, total! - end!);
      while (job.bytes < min(total!, pos + 12)) {
        if (!await waitForChange()) return null;
      }
      length = job.bytes;
    }
    if (!valid()) return null;
    final pos = start ?? max(0, total - end!);
    final stop = min(
        min(total, base + length),
        min(pos + 512 * 1024,
            (end == null || start == null || end >= total) ? total : end + 1));
    if (pos < base || pos >= stop) return null;

    for (int pass = 0; pass < 2; pass++) {
      final complete = job.state == DownloadState.completed;
      final file = complete
          ? _queue._path(job, false)
          : saved != null
              ? File(saved.file)
              : _queue._path(job, true);
      final offset = complete && index != null ? d.offset(index) : 0;
      try {
        if (saved != null && !complete) await _checkFolder(file.parent);
        if (!await DownloadQueue._regular(file))
          throw const FileSystemException('unavailable');
        final actual = await file.length();
        if (complete
            ? actual != job.total
            : saved != null
                ? actual != saved.length
                : actual < stop) return null;
        final reader = await file.open();
        try {
          if (d.single && !complete && pos != 0) {
            final header = await reader.read(12);
            if (!_isMp4Header(header)) return null;
          }
          await reader.setPosition(offset + pos - base);
          final bytes = await reader.read(stop - pos);
          if (!valid() || bytes.length != stop - pos) return null;
          return (
            start: pos,
            total: total,
            bytes: bytes,
            validator:
                mp4 ? d.parts?.first.validator ?? d.singleValidator : null
          );
        } finally {
          await reader.close();
        }
      } on FileSystemException {
        if (complete || !valid()) return null;
      } on TransferFailure {
        return null;
      }
    }
    return null;
  }
}
