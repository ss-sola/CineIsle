part of 'queue.dart';

typedef _PartResult = ({
  int length,
  String hash,
  bool rawOnly,
  int? resourceSize
});
typedef _WriteRequest = ({int number, _Part part, String path, bool opaque});
typedef _WorkerConfig = ({
  SendPort output,
  TransferGrant grant,
  SegmentTransport client,
  Set<String> proxy
});

bool _validFragment(List<int> b, _Part part) {
  if (part.total != null) return part.from != 0 || _isMp4Header(b);
  if (part.init) return _isMp4Header(b);
  if (b.length >= 8 &&
      const {'styp', 'moof', 'sidx', 'emsg', 'ftyp', 'prft', 'free'}
          .contains(String.fromCharCodes(b.sublist(4, 8)))) return true;
  if (part.audio && b.length >= 8 && b[0] == 255 && (b[1] & 0xf6) == 0xf0)
    return true;
  // MPEG-TS can be prefixed with timed ID3 metadata. Require three actual
  // packet starts, rather than trusting the CDN extension or MIME type.
  for (int i = 0; i + 376 < b.length; i++) {
    if (b[i] == 0x47 && b[i + 188] == 0x47 && b[i + 376] == 0x47) return true;
  }
  return false;
}

bool _looksLikeErrorPage(List<int> bytes) {
  final start = ascii
      .decode(bytes.take(96).toList(), allowInvalid: true)
      .trimLeft()
      .toLowerCase();
  return start.startsWith('<html') ||
      start.startsWith('<!doctype') ||
      start.startsWith('<?xml') ||
      start.startsWith('#extm3u');
}

Future<void> _checkFolder(Directory folder) async {
  for (final path in [folder.parent.path, folder.path]) {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.directory) throw const TransferFailure('FILE_IO');
  }
}

Future<_PartResult> _writePart(SegmentTransport transport, TransferGrant grant,
    _WriteRequest request, void Function(int) received) async {
  final part = request.part;
  final target = File(request.path);
  await _checkFolder(target.parent);
  grant.check(part.url, fragment: part.total == null);
  final reply = await transport
      .fetch(grant, part.url,
          start: part.from ?? 0,
          end: part.to,
          validator: part.validator,
          fragment: part.total == null)
      .timeout(const Duration(seconds: 30));
  final range = _rangeOf(reply);
  final finalUrl = reply.effective ?? part.url;
  try {
    grant.check(finalUrl, fragment: part.total == null);
    if (reply.status == 401 || reply.status == 403)
      throw TransferFailure('EXPIRED', status: reply.status);
    if (reply.status == 429)
      throw const TransferFailure('RATE_LIMITED', status: 429);
    if (part.total != null &&
        (reply.status == 416 || reply.status == 200 && reply.range == null)) {
      throw const TransferFailure('RANGE_UNSUPPORTED');
    }
    if (reply.status == 416) throw const TransferFailure('STALE_RANGE');
    if (reply.status != 200 && reply.status != 206)
      throw TransferFailure('UNAVAILABLE', status: reply.status);
    if (part.from != null) {
      if (reply.status != 206 ||
          range == null ||
          range.from != part.from ||
          range.to != part.to ||
          (part.total != null && range.total != part.total) ||
          (part.validator != null && part.validator != reply.etag)) {
        throw const TransferFailure('STALE_RANGE');
      }
    } else if (reply.status == 206
        ? (range == null || range.from != 0 || range.to != range.total - 1)
        : reply.range != null) {
      throw const TransferFailure('INVALID_RESPONSE');
    }
    if (reply.length > 134217728) throw const TransferFailure('TOO_LARGE');
    if (const {
      'text/html',
      'application/json',
      'application/vnd.apple.mpegurl'
    }.contains(reply.mimeType)) throw const TransferFailure('INVALID_RESPONSE');
    await _checkFolder(target.parent);
    await target.create(exclusive: true);
  } catch (_) {
    await _drop(reply);
    rethrow;
  }
  RandomAccessFile? out;
  var ok = false;
  try {
    out = await target.open(mode: FileMode.write);
    final prefix = BytesBuilder(copy: false);
    int size = 0;
    String? hash;
    final digest =
        sha256.startChunkedConversion(_DigestSink((d) => hash = d.toString()));
    int previous = 0;
    final watch = Stopwatch()..start();
    await for (final bytes
        in reply.stream.timeout(const Duration(seconds: 18))) {
      if (bytes.isEmpty) continue;
      size += bytes.length;
      if (size > 134217728 ||
          (reply.length >= 0 && size > reply.length) ||
          (part.expected != null && size > part.expected!))
        throw const TransferFailure('LENGTH_MISMATCH');
      if (prefix.length < 4096)
        prefix.add(bytes.sublist(0, min(4096 - prefix.length, bytes.length)));
      digest.add(bytes);
      await out.writeFrom(bytes);
      if (watch.elapsedMilliseconds >= 200) {
        received(size - previous);
        previous = size;
        watch.reset();
      }
    }
    digest.close();
    received(size - previous);
    if (size == 0 ||
        size != part.expected && part.expected != null ||
        reply.length >= 0 && size != reply.length ||
        range != null && size != range.to - range.from + 1)
      throw const TransferFailure('INCOMPLETE');
    final first = prefix.takeBytes();
    if (request.opaque) {
      // Sample encryption leaves container headers in place. Other full
      // segment formats do not. Never accept a manifest or an error page.
      if (_looksLikeErrorPage(first) ||
          (!_validFragment(first, part) && (size < 16 || size % 16 != 0))) {
        throw const TransferFailure('INVALID_FRAGMENT');
      }
    } else if (part.cipher != null) {
      // The trusted HLS backend handles decryption at playback. The worker
      // writes only ciphertext and must not classify it as clear MPEG-TS.
      if (size % 16 != 0 || _looksLikeErrorPage(first)) {
        throw const TransferFailure('INVALID_FRAGMENT');
      }
    } else if (!_validFragment(first, part)) {
      throw const TransferFailure('INVALID_FRAGMENT');
    }
    await out.flush();
    await out.close();
    out = null;
    ok = true;
    return (
      length: size,
      hash: hash!,
      resourceSize: range?.total,
      rawOnly: part.cipher != null && reply.forbidsStorage
    );
  } finally {
    if (out != null) await out.close();
    if (!ok && await DownloadQueue._regular(target)) await target.delete();
  }
}

String _failureCode(Object e) => switch (e) {
      TransferFailure t => t.code,
      FileSystemException _ => 'FILE_IO',
      TimeoutException _ => 'TIMEOUT',
      _ => 'UNAVAILABLE',
    };

/// A production lane has its own event loop, socket pool, and file writer.
/// The main isolate only sees bounded progress updates and validated digests.
void _runPartWorker(_WorkerConfig config) {
  final incoming = ReceivePort();
  final output = config.output;
  PublicHttp.localProxyHosts = config.proxy;
  bool closed = false;
  var busy = false;
  output.send(incoming.sendPort);
  incoming.listen((message) async {
    if (message == null) {
      closed = true;
      config.client.cancel();
      incoming.close();
      if (!busy) output.send('stopped');
      return;
    }
    if (message is! _WriteRequest || closed || busy) return;
    busy = true;
    try {
      final result = await _writePart(
          config.client, config.grant, message, (n) => output.send(n));
      output.send(result);
    } catch (e) {
      output.send((
        error: _failureCode(e),
        retry: _transient(e),
        status: e is TransferFailure ? e.status : null
      ));
    } finally {
      busy = false;
      if (closed) output.send('stopped');
    }
  });
}

final class _PartWorker {
  _PartWorker(this.client, this.grant, this.onBytes);
  final SegmentTransport client;
  final TransferGrant grant;
  final void Function(int) onBytes;
  final _ready = Completer<void>(), _stopped = Completer<void>();
  Completer<_PartResult>? _task;
  ReceivePort? _events;
  Isolate? _isolate;
  SendPort? _in;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  Future<void> start(int index) async {
    final transport = client.fork();
    if (transport == null) return;
    final events = _events = ReceivePort();
    events.listen((event) {
      if (event is SendPort) {
        _in = event;
        if (_cancelled) event.send(null);
        if (!_ready.isCompleted) _ready.complete();
      } else if (event is int) {
        if (!_cancelled) onBytes(event);
      } else if (event is _PartResult) {
        final task = _task;
        if (task != null && !task.isCompleted) task.complete(event);
      } else if (event is ({String error, bool retry, int? status})) {
        final task = _task;
        if (task != null && !task.isCompleted)
          task.completeError(TransferFailure(event.error,
              status: event.status, retryable: event.retry));
      } else {
        _cancelled = true;
        if (!_ready.isCompleted) _ready.complete();
        final task = _task;
        if (task != null && !task.isCompleted)
          task.completeError(const TransferFailure('CANCELLED'));
        if (!_stopped.isCompleted) _stopped.complete();
      }
    });
    _isolate = await Isolate.spawn<_WorkerConfig>(
        _runPartWorker,
        (
          output: events.sendPort,
          grant: grant,
          client: transport,
          proxy: Set.of(PublicHttp.localProxyHosts)
        ),
        debugName: 'CineIsle-transfer-$index',
        onExit: events.sendPort,
        onError: events.sendPort);
    await _ready.future.timeout(const Duration(seconds: 8));
    if (_cancelled) throw const TransferFailure('CANCELLED');
  }

  Future<_PartResult> write(_WriteRequest request) async {
    if (_cancelled) throw const TransferFailure('CANCELLED');
    if (_in == null) return _writePart(client, grant, request, onBytes);
    final done = _task = Completer<_PartResult>();
    _in!.send(request);
    try {
      return await done.future;
    } finally {
      _task = null;
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _in?.send(null);
  }

  Future<void> close() async {
    cancel();
    if (_isolate != null) {
      try {
        await _stopped.future.timeout(const Duration(seconds: 3));
      } on TimeoutException {
        _isolate?.kill(priority: Isolate.immediate);
      }
    }
    _events?.close();
  }
}
