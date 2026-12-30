part of 'media_gateway.dart';

/// A probe may release its socket while the demuxer reopens the same part.
/// Each reader starts at byte zero and can consume the verified prefix before
/// the network has supplied the tail. The bounded buffer is shared read-only.
final class _FragmentReplay {
  _FragmentReplay(this.source) : bytes = Uint8List(source.length);
  final MediaResponse source;
  final Uint8List bytes;
  int filled = 0, readers = 0;
  bool done = false;
  Object? error;
  Completer<void>? _updated;

  void _wake() {
    _updated?.complete();
    _updated = null;
  }

  void append(List<int> chunk) {
    final next = filled + chunk.length;
    if (next > bytes.length) throw const TransferFailure('LENGTH_MISMATCH');
    bytes.setRange(filled, next, chunk);
    filled = next;
    _wake();
  }

  void finish([Object? failure]) {
    if (done) return;
    error = failure;
    done = true;
    _wake();
  }

  Stream<List<int>> read() async* {
    readers++;
    try {
      var cursor = 0;
      while (true) {
        final end = filled;
        if (end > cursor) {
          yield Uint8List.sublistView(bytes, cursor, end);
          cursor = end;
        } else if (done) {
          if (error != null) throw error!;
          return;
        } else {
          await (_updated ??= Completer<void>()).future;
        }
      }
    } finally {
      readers--;
    }
  }

  MediaResponse join() => MediaResponse(
    source.url,
    source.status,
    read(),
    length: source.length,
    contentRange: source.contentRange,
    mimeType: source.mimeType,
    fromMemory: true,
    canReuse: false,
  );
}

/// Keep a small set of complete, clear VOD fragments in this gateway only.
/// This helps the decoder reopen a timeline after an HLS discontinuity.
/// The input is the verified payload stream, never a key or a byte range.
final class _RecentSegments {
  final _entries =
      <
        Resource,
        ({Duration at, Uint8List body, MediaResponse metadata, String? range})
      >{};
  final _finishing = <(Resource, String?), _FragmentReplay>{};

  _FragmentReplay? startProbe(
    Resource key,
    String? range,
    MediaResponse reply,
  ) {
    final id = (key, range);
    if (reply.fromMemory ||
        !reply.canReuse ||
        reply.length < 188 ||
        reply.length > maxFragment ||
        _finishing.length >= 2 ||
        _finishing.containsKey(id))
      return null;
    return _finishing[id] = _FragmentReplay(reply);
  }

  Stream<List<int>> finishProbe(
    Resource key,
    String? range,
    _FragmentReplay flight,
    Stream<List<int>> input,
    bool Function() active,
    Duration Function() now,
  ) {
    final id = (key, range);
    Future<void> pump() async {
      try {
        await for (final data in input) {
          if (flight.done || (flight.readers == 0 && !active())) {
            throw const _SupersededRead();
          }
          flight.append(data);
        }
        if (!flight.done && flight.filled == flight.bytes.length) {
          add(key, range, flight.source, now(), flight.bytes);
        }
        flight.finish();
      } catch (e) {
        flight.finish(e);
      } finally {
        if (identical(_finishing[id], flight)) _finishing.remove(id);
      }
    }

    unawaited(pump());
    return flight.read();
  }

  MediaResponse? pending(Resource resource, String? range) =>
      _finishing[(resource, range)]?.join();
  int _size = 0;
  static const maxFragment = 4 * 1024 * 1024, limit = 12 * 1024 * 1024;
  void clear() {
    _entries.clear();
    for (final op in _finishing.values) {
      op.finish(const _SupersededRead());
    }
    _finishing.clear();
    _size = 0;
  }

  bool contains(Resource key) => _entries.containsKey(key);
  MediaResponse? read(Resource key, String? range, Duration now) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (now - entry.at >= const Duration(seconds: 75)) {
      _size -= entry.body.length;
      return null;
    }
    _entries[key] = entry;
    if (entry.range != range) return null;
    final m = entry.metadata;
    PublicHttp.mark('part-memory', entry.body.length);
    return MediaResponse(
      m.url,
      m.status,
      Stream.value(entry.body),
      contentRange: m.contentRange,
      length: entry.body.length,
      mimeType: m.mimeType,
      fromMemory: true,
    );
  }

  void add(
    Resource key,
    String? range,
    MediaResponse source,
    Duration now,
    Uint8List data,
  ) {
    final old = _entries.remove(key);
    _size -= old?.body.length ?? 0;
    while (_entries.isNotEmpty &&
        (_entries.length >= 14 || _size + data.length > limit)) {
      _size -= _entries.remove(_entries.keys.first)!.body.length;
    }
    _size += data.length;
    // Do not keep HttpClientResponse, its connection or a subscription alive.
    final m = MediaResponse(
      source.url,
      source.status,
      const Stream.empty(),
      contentRange: source.contentRange,
      length: data.length,
      mimeType: source.mimeType,
    );
    _entries[key] = (at: now, range: range, body: data, metadata: m);
  }
}

extension _Recovery on MediaGateway {
  /// One suffix request is allowed only with a strong validator. Mismatched
  /// versions, rounded ranges and partial 200 responses are never joined.
  Stream<List<int>> _streamFragment(
    Resource part,
    MediaResponse source,
    String? range,
    Stream<List<int>> input, {
    required bool store,
  }) async* {
    final size = source.length;
    final canStore =
        store &&
        source.canReuse &&
        !source.fromMemory &&
        size >= 188 &&
        size <= _RecentSegments.maxFragment;
    final copy = canStore ? BytesBuilder() : null;
    final epoch = _window._serial;
    var seen = 0;
    void append(List<int> bytes) {
      seen += bytes.length;
      if (size >= 0 && seen > size)
        throw const TransferFailure('LENGTH_MISMATCH');
      copy?.add(bytes);
    }

    try {
      await for (final chunk in input) {
        append(chunk);
        yield chunk;
      }
    } catch (e) {
      if (seen == 0 ||
          size <= 0 ||
          seen >= size ||
          !(e is SocketException ||
              e is HttpException ||
              e is TimeoutException))
        rethrow;
    }
    if (size > 0 && seen < size) {
      final tag = source.etag;
      if (_closed ||
          epoch != _window._serial ||
          _yield != null ||
          seen == 0 ||
          tag == null ||
          !RegExp(r'^"[a-zA-Z0-9._:-]{1,128}"$').hasMatch(tag) ||
          source.url != part.uri ||
          source.fromMemory) {
        throw const TransferFailure('INCOMPLETE');
      }
      final requested = _ByteRange(seen, size - 1);
      PublicHttp.mark('fragment-resume', seen);
      _diagnostics?.record(
        RuntimeStage.partialRead,
        level: LogLevel.warning,
        code: 'INCOMPLETE',
        bytes: seen,
      );
      final r = await _fetch(
        part.uri,
        part.type,
        'bytes=$seen-${size - 1}',
        ifRange: tag,
      );
      final check = _checkedPartial(r, requested);
      if (_closed ||
          epoch != _window._serial ||
          r.url != source.url ||
          r.status != 206 ||
          r.etag != tag ||
          check?.total != size ||
          const {'text/html', 'application/json'}.contains(r.mimeType)) {
        await _SegmentRead._cancel(r);
        throw const TransferFailure('INCOMPLETE');
      }
      await for (final chunk in r.body.timeout(const Duration(seconds: 12))) {
        append(chunk);
        yield chunk;
      }
      if (seen != size) throw const TransferFailure('INCOMPLETE');
    }
    if (copy != null && !_closed && size == seen) {
      _cache.add(part, range, source, _clock.elapsed, copy.takeBytes());
    }
  }
}
