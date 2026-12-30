part of 'queue.dart';

const _partBytes = 2 * 1024 * 1024;
const _limitParts = 20000;
const _probeBytes = 65536;
Never _invalidIndex() => throw const TransferFailure('INVALID_PLAYLIST');
Never _unsupported() => throw const TransferFailure('UNSUPPORTED_MEDIA');

final class _Part {
  const _Part(this.url,
      {this.from,
      this.to,
      this.total,
      this.durationUs = 0,
      this.cipher,
      this.init = false,
      this.discontinuity = false,
      this.audio = false,
      this.validator});
  final Uri url;
  final int? from, to, total;
  final int durationUs;
  final _Cipher? cipher;
  final bool init, discontinuity, audio;
  final String? validator;
  int get flags => (init ? 1 : 0) | (discontinuity ? 2 : 0) | (audio ? 4 : 0);
  int? get expected => from == null ? null : to! - from! + 1;
}

/// A plan derived from the exact same verified media list, with the opposite
/// setting for ad removal. The index mapping is never inferred from lengths.
typedef _RelatedPlan = ({String identity, Map<int, int> index});

final class _SegmentPlan {
  _SegmentPlan(this.parts, this.extension,
      {this.total,
      this.prefix,
      this.tag,
      this.related,
      this.keys,
      this.offlineIssue,
      List<String> protectedLists = const [],
      List<Uri> keyRefs = const []}) {
    if (parts.isEmpty || parts.length > _limitParts) _invalidIndex();
    // URLs, signed parameters and validators never enter a checkpoint.
    // Rotating signatures do not invalidate an otherwise identical VOD.
    final digest = sha256
        .startChunkedConversion(_DigestSink((d) => identity = d.toString()));
    digest.add(
        utf8.encode(jsonEncode([extension, total, prefix, tag, parts.length])));
    // A ciphertext-only transfer has no reusable credentials. Bind its
    // partials to the exact references, separately from authorized plans.
    if (offlineIssue != null) {
      digest.add(utf8.encode(jsonEncode(
          ['encrypted-cache', for (final ref in keyRefs) ref.toString()])));
    }
    if (protectedLists.isNotEmpty) {
      digest.add(utf8.encode(jsonEncode(['opaque', ...protectedLists])));
    }
    final material = keys;
    if (material != null) {
      digest.add(utf8.encode("HLS-AES-128/${material.length}"));
      for (var i = 0; i < material.length; i++) {
        digest.add(sha256.convert(material.at(i)).bytes);
      }
    }
    for (final p in parts) {
      digest.add(utf8.encode(jsonEncode([
        p.url.origin,
        p.url.path,
        p.from,
        p.to,
        p.flags,
        p.durationUs,
        if (p.cipher case final cipher?) ...[cipher.slot, cipher.iv]
      ])));
    }
    digest.close();
  }
  late final String identity;
  final List<_Part> parts;
  final _RelatedPlan? related;
  final OfflineHlsKeys? keys;
  final String? offlineIssue;
  final String extension;
  final int? total;
  final String? prefix, tag;
  bool get indexed => prefix == null;
}

class _DigestSink implements Sink<Digest> {
  _DigestSink(this.store);
  final void Function(Digest) store;
  @override
  void add(Digest d) => store(d);
  @override
  void close() {}
}

({int from, int to, int total})? _rangeOf(TransferResponse r) {
  final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(r.range ?? '');
  if (m == null) return null;
  final x = int.tryParse(m[1]!),
      y = int.tryParse(m[2]!),
      z = int.tryParse(m[3]!);
  if (x == null ||
      y == null ||
      z == null ||
      x < 0 ||
      x > y ||
      y >= z ||
      r.length >= 0 && r.length != y - x + 1) return null;
  return (from: x, to: y, total: z);
}

Future<void> _drop(TransferResponse r) async {
  try {
    await r.stream.listen(null, onError: (Object _) {}).cancel();
  } catch (_) {}
}

Future<Uint8List> _bounded(TransferResponse r, int max) async {
  if (r.length > max) {
    await _drop(r);
    _invalidIndex();
  }
  final b = BytesBuilder(copy: false);
  await for (final data in r.stream.timeout(const Duration(seconds: 18))) {
    if (b.length + data.length > max) _invalidIndex();
    b.add(data);
  }
  if (r.length >= 0 && b.length != r.length)
    throw const TransferFailure('INCOMPLETE');
  return b.takeBytes();
}

bool _isMp4Header(List<int> b) =>
    b.length >= 12 &&
    const {'ftyp', 'moov', 'free', 'wide', 'mdat'}
        .contains(String.fromCharCodes(b.sublist(4, 8)));

final class _Planner {
  _Planner(this.client, this.grant,
      {this.resuming = false, this.hasVault = false, this.data, this.trace});
  final RuntimeTrace? trace;
  final _SharedDownload? data;
  final bool hasVault;
  final _keySlots = <Uri, int>{};
  // Only fingerprints of protected manifests enter a resume identity.
  // No credentials, key identifiers or license URLs enter the archive.
  final _protectedLists = <String>[];
  bool _noCache = false, _closed = false;
  OfflineHlsKeys? _keys;
  void close() {
    _closed = true;
    _keys?.close();
  }

  final bool resuming;
  _RelatedPlan? _related;
  final SegmentTransport client;
  final TransferGrant grant;
  final _embedded = <Uri, String>{};
  final _visited = <Uri>{};
  int _lists = 0;
  bool _alternateTracks = false;

  Future<TransferResponse> _get(Uri uri,
      {int? start, int? end, bool key = false}) async {
    final stage = key
        ? RuntimeStage.keyRequest
        : start != null
            ? RuntimeStage.mediaFile
            : RuntimeStage.playlist;
    for (int attempt = 0;; attempt++) {
      final clock = trace == null ? null : (Stopwatch()..start());
      try {
        if (_closed) throw const TransferFailure('CANCELLED');
        grant.check(uri);
        final reply = await client
            .fetch(grant, uri, start: start, end: end)
            .timeout(const Duration(seconds: 32));
        if (!const {200, 206}.contains(reply.status)) {
          await _drop(reply);
          throw TransferFailure('UNAVAILABLE', status: reply.status);
        }
        if (!_closed && !key)
          trace?.record(stage,
              level: LogLevel.debug,
              ms: clock?.elapsedMilliseconds,
              status: reply.status,
              bytes: reply.length);
        return reply;
      } catch (e, stack) {
        final retry = attempt < 1 && _transient(e);
        if (!_closed && _failureCode(e) != 'CANCELLED') {
          trace?.record(stage,
              level: retry || key ? LogLevel.warning : LogLevel.error,
              ms: clock?.elapsedMilliseconds,
              code: _failureCode(e),
              status: e is TransferFailure ? e.status : null,
              retry: retry ? 1 : null,
              error: e,
              stack: retry ? null : stack);
        }
        if (!retry) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 320));
      }
    }
  }

  Future<(_SegmentPlan?, TransferResponse?)> build() async {
    if (grant.format == 'mp4') {
      final probe = await _get(grant.url, start: 0, end: _probeBytes - 1);
      if (probe.status == 200 && probe.range == null) return (null, probe);
      final range = _rangeOf(probe);
      if (probe.status != 206 ||
          range == null ||
          range.from != 0 ||
          range.to != min(_probeBytes, range.total) - 1) {
        await _drop(probe);
        throw const TransferFailure('STALE_RANGE');
      }
      final bytes = await _bounded(probe, _probeBytes);
      if (bytes.length != range.to + 1 || !_isMp4Header(bytes))
        throw const TransferFailure('INVALID_MP4');
      if (bytes.length == range.total) {
        return (
          null,
          TransferResponse(200, bytes.length, Stream.value(bytes),
              etag: probe.etag)
        );
      }
      final tag = _strongTag(probe.etag);
      final size = range.total;
      if (size > _partBytes * _limitParts)
        throw const TransferFailure('TOO_LARGE');
      final slice = max(256 * 1024, min(_partBytes, (size / 4).ceil()));
      final plan = _SegmentPlan([
        for (int start = 0; start < size; start += slice)
          _Part(grant.url,
              from: start,
              to: min(size, start + slice) - 1,
              total: size,
              validator: tag)
      ], 'mp4',
          total: size, prefix: sha256.convert(bytes).toString(), tag: tag);
      return (plan, null);
    }
    if (!const {'hls', 'dash'}.contains(grant.format)) _unsupported();
    final result = <_Part>[];
    await _list(grant.url, result, false, 0);
    if (result.isEmpty || !result.any((s) => !s.audio && !s.init))
      _invalidIndex();
    String? offlineIssue;
    final archive = _protectedLists.isNotEmpty;
    if (archive) {
      offlineIssue = 'OFFLINE_ENCRYPTED_ONLY';
    } else if (_keySlots.isNotEmpty) {
      // A playback key may be unavailable for offline use. Only retain the
      // original encrypted bytes; never grant local playback in this state.
      if (_noCache) {
        offlineIssue = 'OFFLINE_KEY_NOT_CACHEABLE';
      } else if (!hasVault) {
        offlineIssue = 'OFFLINE_KEY_STORAGE';
      } else if (!grant.allowOfflineKeys) {
        offlineIssue = 'OFFLINE_KEY_NOT_GRANTED';
      } else {
        try {
          _keys = await _loadKeys();
        } on TransferFailure catch (e) {
          if (e.code.startsWith('OFFLINE_')) {
            offlineIssue = e.code;
          } else if (const {
            'NOT_FOUND',
            'UNAVAILABLE',
            'EXPIRED',
            'INCOMPLETE',
            'RATE_LIMITED',
            'TIMEOUT'
          }.contains(e.code)) {
            offlineIssue = 'OFFLINE_KEY_MISSING';
          } else {
            rethrow;
          }
        } on SocketException {
          offlineIssue = 'OFFLINE_KEY_MISSING';
        } on TimeoutException {
          offlineIssue = 'OFFLINE_KEY_MISSING';
        } on HttpException {
          offlineIssue = 'OFFLINE_KEY_MISSING';
        }
      }
    }
    if (_closed) {
      _keys?.close();
      throw const TransferFailure('CANCELLED');
    }
    final split = result.any((s) => s.audio);
    final mp4 = result.any((s) => s.init);
    final known = result.every((p) => p.expected != null);
    return (
      _SegmentPlan(
          result,
          archive
              ? 'mediaenc'
              : _keySlots.isNotEmpty
                  ? 'hlsenc'
                  : split
                      ? 'media'
                      : mp4
                          ? 'mp4'
                          : 'ts',
          related: _related,
          keys: _keys,
          offlineIssue: offlineIssue,
          protectedLists: _protectedLists,
          keyRefs: offlineIssue == null ? const [] : _keySlots.keys.toList(),
          total: known ? result.fold<int>(0, (n, p) => n + p.expected!) : null),
      null
    );
  }

  Future<void> verifyPrefix(_SegmentPlan plan) async {
    if (plan.indexed || plan.tag != null) return;
    final r = await _get(grant.url, start: 0, end: _probeBytes - 1);
    final range = _rangeOf(r);
    if (r.status != 206 ||
        range == null ||
        range.from != 0 ||
        range.to != _probeBytes - 1 ||
        range.total != plan.total) {
      await _drop(r);
      throw const TransferFailure('STALE_RANGE');
    }
    final b = await _bounded(r, _probeBytes);
    if (sha256.convert(b).toString() != plan.prefix)
      throw const TransferFailure('STALE_RANGE');
  }

  Future<void> _list(Uri url, List<_Part> output, bool audio, int depth) async {
    if (++_lists > 8 || depth > 3 || !_visited.add(url)) _invalidIndex();
    var text = _embedded[url];
    var base = url;
    if (text == null) {
      final response = await _get(url);
      if (response.status != 200 || response.range != null) {
        await _drop(response);
        _invalidIndex();
      }
      _noCache |= response.forbidsStorage;
      base = response.effective ?? url;
      grant.check(base);
      final bytes = await _bounded(response, 2097152);
      if (!response.forbidsStorage) data?.manifest(url, base, bytes);
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        _invalidIndex();
      }
      if (depth == 0 && grant.format == 'dash') {
        try {
          final manifest = text;
          text = staticDashToHls(manifest, base, (u) {
            grant.check(u, fragment: true);
            return u;
          }, (s) {
            final key =
                Uri(scheme: 'cine-internal', path: '/${_embedded.length}');
            _embedded[key] = s;
            return key;
          }, onProtectedDownload: () {
            _protectedLists
                .add(sha256.convert(utf8.encode(manifest)).toString());
          });
        } on SourceException catch (e) {
          throw TransferFailure(e.code);
        }
      }
    }
    if (text.contains('\x00') ||
        text.contains(r'{$') ||
        !text.trimLeft().startsWith('#EXTM3U')) _invalidIndex();
    if (text.contains('#EXT-X-MEDIA:') ||
        '#EXT-X-STREAM-INF:'.allMatches(text).length > 1) {
      _alternateTracks = true;
    }
    final lines = const LineSplitter()
        .convert(text)
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (lines.isEmpty || lines.first != '#EXTM3U' || lines.length > 100000)
      _invalidIndex();
    Uri resolve(String raw, {bool part = false}) {
      if (raw.isEmpty ||
          raw.length > 8192 ||
          raw.contains('\\') ||
          RegExp(r'[\x00-\x20\x7f"]').hasMatch(raw)) _invalidIndex();
      final resolved = base.resolve(raw);
      if (!part && _embedded.containsKey(resolved)) return resolved;
      grant.check(resolved, fragment: part);
      return resolved;
    }

    if (lines.contains('#EXT-X-ALLOW-CACHE:NO')) _noCache = true;
    final variants = <({int rate, Uri uri, String? audio})>[];
    final tags = <String, _KeyTag?>{};
    BigInt sequence = BigInt.zero;
    bool sawSequence = false, sawMedia = false, protectedList = false;
    final sound = <String, Uri>{};
    String? variant;
    for (final line in lines) {
      if (line.startsWith('#EXT-X-KEY:') ||
          line.startsWith('#EXT-X-SESSION-KEY:')) {
        _KeyTag? tag;
        try {
          tag = _parseEncryption(line, (raw) => resolve(raw));
        } on TransferFailure catch (error) {
          if (error.code != 'PROTECTED_MEDIA') rethrow;
          protectedList = true;
        }
        if (line.startsWith('#EXT-X-KEY:')) tags[line] = tag;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        final value = line.substring('#EXT-X-MEDIA-SEQUENCE:'.length).trim();
        if (sawSequence ||
            sawMedia ||
            !RegExp(r'^[0-9]{1,20}$').hasMatch(value)) _invalidIndex();
        sequence = BigInt.parse(value);
        if (sequence.bitLength > 64) _invalidIndex();
        sawSequence = true;
      } else if (line.startsWith('#EXTINF:')) {
        sawMedia = true;
      } else if (line.startsWith('#EXT-X-MEDIA:') &&
          _attribute(line, 'TYPE') == 'AUDIO') {
        final group = _attribute(line, 'GROUP-ID'),
            path = _attribute(line, 'URI');
        if (group != null &&
            path != null &&
            (sound[group] == null || _attribute(line, 'DEFAULT') == 'YES'))
          sound[group] = resolve(path);
      } else if (line.startsWith('#EXT-X-STREAM-INF:')) {
        if (variant != null) _invalidIndex();
        variant = line;
      } else if (!line.startsWith('#') && variant != null) {
        final bandwidth =
            int.tryParse(_attribute(variant, 'BANDWIDTH') ?? '') ?? 0;
        variants.add((
          rate: bandwidth,
          uri: resolve(line),
          audio: _attribute(variant, 'AUDIO')
        ));
        variant = null;
      }
    }
    if (variant != null) _invalidIndex();
    if (protectedList) {
      _protectedLists.add(sha256.convert(utf8.encode(text)).toString());
    }
    if (variants.isNotEmpty) {
      if (sawMedia || tags.isNotEmpty) _invalidIndex();
      final best = variants.reduce((a, b) => a.rate >= b.rate ? a : b);
      await _list(best.uri, output, audio, depth + 1);
      final other = sound[best.audio];
      if (!audio && other != null) await _list(other, output, true, depth + 1);
      return;
    }
    if (!lines.contains('#EXT-X-ENDLIST'))
      throw const TransferFailure('LIVE_MEDIA');
    if (lines.any((e) =>
        e.startsWith('#EXT-X-GAP') ||
        e.startsWith('#EXT-X-I-FRAMES-ONLY') ||
        e.startsWith('#EXT-X-PART:') ||
        e.startsWith('#EXT-X-PRELOAD-HINT') ||
        e.startsWith('#EXT-X-SKIP:'))) _unsupported();
    _KeyTag? current;
    int? duration;
    String? range;
    bool split = false;
    final before = output.length;
    void add(String raw, {bool init = false, String? byteRange}) {
      final uri = resolve(raw, part: true);
      int? start, end;
      if (byteRange != null) {
        final spec = RegExp(r'^(\d+)(?:@(\d+))?$').firstMatch(byteRange);
        if (spec == null) _invalidIndex();
        final length = int.tryParse(spec[1]!);
        if (length == null || length <= 0 || length > 134217728)
          _invalidIndex();
        if (spec[2] != null) {
          start = int.tryParse(spec[2]!);
        } else if (output.length > before &&
            output.last.url == uri &&
            output.last.to != null) {
          start = output.last.to! + 1;
        }
        if (start == null || start < 0 || start > 1 << 51) _invalidIndex();
        end = start + length - 1;
      }
      if (output.length >= _limitParts) _invalidIndex();
      final tag = current;
      final cipher = tag == null ? null : _cipher(tag, sequence, init);
      if (cipher != null && start != null && (end! - start + 1) % 16 != 0) {
        throw const TransferFailure('INVALID_FRAGMENT');
      }
      output.add(_Part(uri,
          cipher: cipher,
          from: start,
          to: end,
          init: init,
          audio: audio,
          durationUs: init ? 0 : duration!,
          discontinuity: split));
      if (!init) sequence += BigInt.one;
      split = false;
    }

    for (final line in lines.skip(1)) {
      if (line == '#EXT-X-ENDLIST') break;
      if (line == '#EXT-X-DISCONTINUITY') {
        split = true;
        continue;
      }
      if (tags.containsKey(line)) {
        current = tags[line];
      } else if (line.startsWith('#EXT-X-MAP:')) {
        final path = _attribute(line, 'URI');
        if (path == null) _invalidIndex();
        add(path, init: true, byteRange: _attribute(line, 'BYTERANGE'));
      } else if (line.startsWith('#EXTINF:')) {
        if (duration != null) _invalidIndex();
        final seconds =
            double.tryParse(line.substring(8).split(',').first.trim());
        if (seconds == null ||
            !seconds.isFinite ||
            seconds <= 0 ||
            seconds > 43200) _invalidIndex();
        duration = (seconds * 1000000).round();
        if (duration == 0) _invalidIndex();
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        if (range != null) _invalidIndex();
        range = line.split(':').last.trim();
      } else if (!line.startsWith('#')) {
        if (duration == null) _invalidIndex();
        add(line, byteRange: range);
        range = null;
        duration = null;
      }
    }
    if (duration != null ||
        range != null ||
        output.length == before ||
        output.last.init) _invalidIndex();

    // Validate the original list first, including all encryption declarations.
    // Retain the original index only for matching a pre-filter checkpoint.
    if (_keySlots.isNotEmpty ||
        _protectedLists.isNotEmpty ||
        grant.format != 'hls' ||
        audio ||
        before != 0 ||
        _alternateTracks ||
        !grant.skipAds && !resuming) return;
    final edit = filterHlsAds(text, base);
    if (edit == null) return;
    if (edit.kept.length + edit.removedParts != output.length ||
        output.any((p) => p.audio || p.init || p.from != null)) _invalidIndex();
    final clean = <_Part>[
      for (final keep in edit.kept)
        _Part(output[keep.index].url,
            durationUs: output[keep.index].durationUs,
            discontinuity: keep.discontinuity),
    ];
    if (resuming) {
      _related = (
        identity: _SegmentPlan(grant.skipAds ? output : clean, 'ts').identity,
        index: {
          for (final (n, keep) in edit.kept.indexed)
            if (grant.skipAds) keep.index: n else n: keep.index,
        },
      );
    }
    if (grant.skipAds)
      output
        ..clear()
        ..addAll(clean);
  }
}

String? _attribute(String line, String name) {
  final match =
      RegExp(r'(?:^|[,:])\s*' + name + r'=(?:"([^"]*)"|([^,]*))(?=,|$)')
          .firstMatch(line);
  return (match?[1] ?? match?[2])?.trim();
}

String? _strongTag(String? text) =>
    text != null && RegExp(r'^"[a-zA-Z0-9._:-]{1,128}"$').hasMatch(text)
        ? text
        : null;
bool _transient(Object e) =>
    e is SocketException ||
    e is HttpException ||
    e is TimeoutException ||
    e is TransferFailure &&
        (e.retryable ||
            const {502, 503, 504}.contains(e.status) ||
            const {'INCOMPLETE', 'TIMEOUT'}.contains(e.code));

/// Read only the index / MP4 range capability for an explicit diagnostic.
/// No segment is scheduled or stored. No playback URI leaves the transport.
Future<({int parts, String extension})> describeDownload(
    TransferGrant grant) async {
  grant.validate();
  final client = HttpsTransport();
  try {
    final (plan, whole) = await _Planner(client, grant).build();
    if (whole != null) await _drop(whole);
    return (
      parts: plan?.parts.length ?? 1,
      extension: plan?.extension ?? 'mp4'
    );
  } finally {
    client.cancel();
  }
}

/// Read-only compatibility check. Fetch only the HLS index, then verify local
/// payloads. No queue state, local file, or remote segment is modified.
Future<({int total, int verified, int bytes})> inspectHlsResume(
    TransferGrant grant, Directory root, DownloadItem item) async {
  grant.validate();
  if (grant.format != 'hls' || !grant.fromPlayer) _unsupported();
  final client = HttpsTransport();
  try {
    final (plan, _) = await _Planner(client, grant, resuming: true).build();
    if (plan == null || !plan.indexed) _unsupported();
    final checked =
        await _recoverParts(_partsFolder(root, item), plan, inspectOnly: true);
    final saved = checked.whereType<_SavedPart>();
    return (
      total: checked.length,
      verified: saved.length,
      bytes: saved.fold<int>(0, (n, item) => n + item.length)
    );
  } finally {
    client.cancel();
  }
}
