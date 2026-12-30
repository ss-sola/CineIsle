import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';

import 'receive_rate.dart';

part 'dash.dart';
part 'local_vod.dart';
part 'download_view.dart';
part 'segment_window.dart';
part 'segment_recovery.dart';
part 'vod_index.dart';
part 'vod_views.dart';

enum ResourceType { mp4, playlist, segment, key, subtitle, dash }

typedef Resource = ({Uri uri, ResourceType type});
typedef MediaFetch = Future<MediaResponse> Function(
  Uri uri,
  List<String> hosts,
  String? range,
);

final class MediaResponse {
  const MediaResponse(
    this.url,
    this.status,
    this.body, {
    this.length = -1,
    this.contentRange,
    this.mimeType,
    this.etag,
    this.retryAfter = false,
    this.canReuse = true,
    this.fromMemory = false,
  });
  final Uri url;
  final int status;
  final Stream<List<int>> body;
  final int length;
  final String? contentRange;
  final String? mimeType, etag;
  final bool retryAfter, canReuse, fromMemory;
}

/// A single HTTP byte range. An omitted start denotes a suffix.
final class _ByteRange {
  const _ByteRange(this.start, this.end);
  final int? start, end;
  static _ByteRange? parse(String text) {
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(text);
    if (m == null) return null;
    final from = int.tryParse(m[1]!);
    final to = int.tryParse(m[2]!);
    if (m[1]!.isNotEmpty && from == null || m[2]!.isNotEmpty && to == null)
      return null;
    if (from == null && (to == null || to == 0)) return null;
    if (from != null && to != null && to < from) return null;
    return _ByteRange(from, to);
  }

  bool get isShortProbe => start == 0 && end != null && end! < 11;
}

/// Never forward a misaligned or contradictory 206 to the decoder.
({int start, int total})? _checkedPartial(
  MediaResponse reply,
  _ByteRange? sent,
) {
  if (sent == null) return null;
  final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
      .firstMatch(reply.contentRange ?? '');
  if (match == null) return null;
  final start = int.tryParse(match[1]!);
  final end = int.tryParse(match[2]!);
  final total = int.tryParse(match[3]!);
  if (start == null ||
      end == null ||
      total == null ||
      start > end ||
      end >= total ||
      reply.length >= 0 && reply.length != end - start + 1)
    return null;
  if (start != (sent.start ?? max(0, total - sent.end!))) return null;
  if (sent.start == null && end != total - 1) return null;
  if (sent.start != null &&
      sent.end != null &&
      end != min(sent.end!, total - 1))
    return null;
  return (start: start, total: total);
}

/// A server may ignore the range and return a whole movie. Do not buffer it.
Future<Uint8List> _prefix12(Stream<List<int>> body) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in body) {
    final n = 12 - bytes.length;
    bytes.add(chunk.length > n ? chunk.sublist(0, n) : chunk);
    if (bytes.length == 12) break;
  }
  return bytes.takeBytes();
}

Never _denied() => throw const SourceException('POLICY_DENIED');
Never _invalid() => throw const SourceException('UNSUPPORTED_MEDIA');

/// Parse the small, finite HLS VOD subset the player supports. Never pass an
/// upstream playlist unchanged to the native player. Every supported network
/// reference is mapped to an unguessable loopback URL owned by this session.
String rewritePlaylist(
  String source,
  Uri base,
  Uri Function(Resource) register, {
  Set<String> segmentOrigins = const {},
}) {
  if (source.length > 2 * 1024 * 1024 || source.contains('\x00')) _invalid();
  final lines = const LineSplitter().convert(source);
  if (lines.isEmpty || lines.first.trim() != '#EXTM3U') _invalid();
  final result = StringBuffer('#EXTM3U\n');
  final attribute = RegExp(r'(?<=[,:])URI="([^"\r\n]+)"(?=,|$)');
  bool nested = false;
  var resources = 0;
  Uri map(String raw, ResourceType type) {
    if (raw.length > 8192 ||
        raw.contains(r'{$') ||
        raw.contains('\\') ||
        raw.contains('"') ||
        raw.contains(RegExp(r'[\x00-\x20\x7f]'))) {
      PublicHttp.trace('hls-invalid-reference', base);
      _denied();
    }
    final resolved = base.resolve(raw);
    if (resolved.scheme != 'https' ||
        resolved.userInfo.isNotEmpty ||
        !resolved.hasAuthority ||
        resolved.hasFragment ||
        resolved.port != 443 &&
            !(type == ResourceType.segment &&
                resolved.port == 65 &&
                segmentOrigins.isNotEmpty)) {
      PublicHttp.trace('rejected-${type.name}-port-${resolved.port}', resolved);
      _denied();
    }
    resources++;
    return register((uri: resolved, type: type));
  }

  for (final raw in lines.skip(1)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (!line.startsWith('#')) {
      final kind = nested ? ResourceType.playlist : ResourceType.segment;
      result.writeln(map(line, kind));
      nested = false;
      continue;
    }
    if (!line.startsWith('#EXT')) continue;
    final tag = line.split(':').first;
    if (tag == '#EXT-X-STREAM-INF') nested = true;
    if (tag == '#EXT-X-DEFINE' || tag == '#EXT-X-CONTENT-STEERING') _denied();
    if (!line.toUpperCase().contains('URI')) {
      result.writeln(line);
      continue;
    }
    final references = attribute.allMatches(line).toList();
    if (references.length != 1) {
      if (RegExp(r'URI\s*=', caseSensitive: false).hasMatch(line)) _denied();
      result.writeln(line);
      continue;
    }
    final match = references.single;
    if (RegExp(
      r'URI\s*=',
      caseSensitive: false,
    ).hasMatch(line.replaceRange(match.start, match.end, '')))
      _denied();
    final type = switch (tag) {
      '#EXT-X-MEDIA' ||
      '#EXT-X-I-FRAME-STREAM-INF' ||
      '#EXT-X-RENDITION-REPORT' ||
      '#EXT-X-IMAGE-STREAM-INF' => ResourceType.playlist,
      '#EXT-X-MAP' ||
      '#EXT-X-PART' ||
      '#EXT-X-PRELOAD-HINT' => ResourceType.segment,
      '#EXT-X-KEY' || '#EXT-X-SESSION-KEY' => ResourceType.key,
      _ => _denied(),
    };
    if (type == ResourceType.key &&
        (!line.contains('METHOD=AES-128') ||
            (line.contains('KEYFORMAT=') &&
                !line.contains('KEYFORMAT="identity"')))) {
      _invalid();
    }
    final local = map(match.group(1)!, type);
    result.writeln(line.replaceRange(match.start, match.end, 'URI="$local"'));
  }
  if (nested || resources == 0) _invalid();
  return result.toString();
}

bool _mp4Header(List<int> bytes) {
  if (bytes.length < 12) return false;
  return const {
    'ftyp',
    'moov',
    'free',
    'wide',
    'mdat',
  }.contains(String.fromCharCodes(bytes.sublist(4, 8)));
}

/// Only a path selected by the host (never a plugin) is eligible for local play.
Future<Uri> verifyLocalMovie(Uri uri) async {
  if (!uri.isScheme('file') ||
      uri.host.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      !uri.path.startsWith('/'))
    _denied();
  final file = File.fromUri(uri);
  if (!await file.exists()) throw const SourceException('NOT_FOUND');
  final handle = await file.open();
  try {
    if (!_mp4Header(await handle.read(16))) _invalid();
  } finally {
    await handle.close();
  }
  return uri;
}

/// The player may probe one HLS URI twice while selecting its demuxer.
/// Only validated, rewritten lists from this one playback are reusable.
final class _PlaylistReply {
  const _PlaylistReply.success(this.body, {required this.reusable})
    : error = null,
      status = 200;
  const _PlaylistReply.failed(this.status, this.error)
    : body = null,
      reusable = false;
  final int status;
  final String? error;
  final List<int>? body;
  final bool reusable;
}

/// One outstanding response on the selected VOD, not a file or byte cache.
/// An unclaimed body stays paused at the transport and is cancelled on exit.
final class _SegmentRead {
  _SegmentRead(
    this.resource,
    this.range,
    Future<MediaResponse> operation, [
    this.token,
  ]) {
    ready = operation.then<void>(
      (result) {
        if (_discarded) {
          unawaited(_cancel(result));
        } else {
          _response = result;
        }
      },
      onError: (Object error) {
        _error = error;
      },
    );
  }
  final Resource resource;
  final String? range;
  late final Future<void> ready;
  final PublicRequestCancellation? token;
  final _aborted = Completer<void>();
  MediaResponse? _response;
  Object? _error;
  bool _discarded = false;

  Future<MediaResponse> take() async {
    await Future.any([ready, _aborted.future]);
    if (_discarded) throw const _SupersededRead();
    if (_error != null) throw _error!;
    if (_discarded || _response == null)
      throw const SourceException('CANCELLED');
    final response = _response!;
    _response = null;
    return response;
  }

  static Future<void> _cancel(MediaResponse response) async {
    try {
      await response.body.listen(null, onError: (Object _) {}).cancel();
    } catch (_) {}
  }

  void discard() {
    if (_discarded) return;
    _discarded = true;
    _aborted.complete();
    token?.cancel();
    if (_response != null) unawaited(_cancel(_response!));
  }
}

final class MediaGateway {
  MediaGateway._(
    this.manifest,
    this._server,
    this._customFetch,
    this._client,
    this._onFailure,
    this._replicaFor,
    this._segmentOrigins,
    this._skipAds,
  ) {
    _server.listen(_serve, onError: (Object _) {});
  }

  final SourceManifest manifest;
  final HttpServer _server;
  final MediaFetch? _customFetch;
  final Set<String> _segmentOrigins;
  final bool _skipAds;
  final _subtitleUrls = <Uri>{};
  bool _allowed(Uri uri, ResourceType type) => type == ResourceType.subtitle
      ? manifest.allowsSubtitle(uri)
      : manifest.allowsMedia(
          uri,
          allowSegmentPort:
              type == ResourceType.segment && _segmentOrigins.isNotEmpty,
        );
  final Uri? Function(Uri)? _replicaFor;
  final _usingReplica = <Uri, Uri>{};
  final PublicHttp? _client;
  final void Function(String code)? _onFailure;
  final _resources = <String, Resource>{};
  final _assigned = <Resource, Uri>{};
  final _nonce = _randomToken();
  var _closed = false;
  late final _window = _SegmentWindow(this);
  final _rate = ReceiveRate();
  final _cache = _RecentSegments();
  RuntimeTrace? _diagnostics;
  final _sampledResponses = <ResourceType>{};
  bool _reportedLocalRead = false, _reportedFallback = false;
  DownloadPlayback? _download;
  Uri? _downloadEntry;
  void Function()? _onDownloadRead;
  int get bytesPerSecond => _closed
      ? 0
      : _rate.bytesPerSecond + (currentDownload?.bytesPerSecond ?? 0);
  DownloadItem? get currentDownload {
    final entry = _downloadEntry;
    final source = _download;
    if (_closed || entry == null || source == null || !source.matches(entry))
      return null;
    final job = source.item;
    return job?.state == DownloadState.downloading ? job : null;
  }

  void beginViewing(bool Function() allowAhead) {
    _window.allowAhead = allowAhead;
  }

  void seekPresented() {
    _window._burst = 0;
  }

  void suspendReads() {
    _window.pause();
  }

  void seekTo(Duration target, Duration from) {
    if (!_closed) _window.seek(target.inMilliseconds, from.inMilliseconds);
  }

  static Future<MediaGateway> open(
    SourceManifest manifest, {
    MediaFetch? fetch,
    bool skipAds = true,
    bool builtIn = false,
    List<String> segmentOrigins = const [],
    Uri? Function(Uri)? replicaFor,
    void Function(String)? onFailure,
  }) async {
    final extra = Set<String>.unmodifiable(
      builtIn && manifest.type == 'web' ? segmentOrigins : const <String>[],
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final client = fetch == null
        ? PublicHttp(
            builtIn: builtIn || manifest.type == 'web',
            segmentOrigins: extra,
            playbackProxy: (uri) =>
                manifest.type == 'web' &&
                PublicHttp.localProxyHosts.contains(manifest.baseUrl.host) &&
                manifest.allowsMedia(uri, allowSegmentPort: extra.isNotEmpty),
          )
        : null;
    return MediaGateway._(
      manifest,
      server,
      fetch,
      client,
      onFailure,
      builtIn ? replicaFor : null,
      extra,
      skipAds,
    );
  }

  static String _randomToken() {
    final rng = Random.secure();
    return base64Url.encode(List.generate(24, (_) => rng.nextInt(256)));
  }

  Uri expose(
    MediaTarget target, {
    bool startNow = false,
    bool parallelStart = false,
    DownloadPlayback? download,
    RuntimeTrace? diagnostics,
    void Function()? onDownloadRead,
  }) {
    target.validateFor(manifest);
    _download = download;
    _diagnostics = diagnostics;
    _downloadEntry = download == null ? null : target.url;
    _onDownloadRead = onDownloadRead;
    _subtitleUrls
      ..clear()
      ..addAll(target.subtitles.map((s) => s.url));
    // A decoder taking over an in-flight root request chooses its own
    // variants. Requests already started are shared by _playlist.
    _checkingNext = false;
    final local = _register((
      uri: target.url,
      type: switch (target.type) {
        'mp4' => ResourceType.mp4,
        'dash' => ResourceType.dash,
        'hls' => ResourceType.playlist,
        _ => _invalid(),
      },
    ));
    _parallelStart = parallelStart && target.type == 'hls';
    if (startNow && target.type == 'hls') {
      _selectedPlaylist = target.url;
      final r = _resources[local.path]!;
      // Start the user's selected manifest while the player attaches its
      // texture. Transport failures stay on this one request until consumed.
      _starts.putIfAbsent(r, () => _playlist(r));
    }
    return local;
  }

  bool _readingResume = false;
  HlsAdEdit? _resumeEdit;

  /// Reuse the decoder's startup requests. Only an existing bookmark needs
  /// the index before open. Never fetch a video part here or retain raw URLs.
  Future<Duration> resumeAt(Duration saved, Duration savedDuration) async {
    final selected = _selectedPlaylist;
    if (_closed ||
        selected == null ||
        saved <= Duration.zero ||
        savedDuration <= Duration.zero ||
        _readingResume)
      return saved;
    final root = (uri: selected, type: ResourceType.playlist);
    final loading = _starts[root];
    if (loading == null) return saved;
    _readingResume = true;
    try {
      final first = await loading;
      if (_closed || !first.reusable || _multipleVariants) return saved;
      final child = _indexChild;
      if (child != null && child != root) {
        final list = await _starts.putIfAbsent(child, () => _playlist(child));
        if (_closed || !list.reusable || _multipleVariants) return saved;
      }
      final updated =
          _resumeEdit?.resumeAt(saved, savedDuration, skipAds: _skipAds) ??
          saved;
      if (updated != saved) PublicHttp.mark('vod-resume-adjusted');
      return updated;
    } finally {
      _readingResume = false;
      _indexChild = null;
      _resumeEdit = null;
    }
  }

  Resource? _indexChild;
  bool _checkingNext = false;
  bool get preparedRefusal => _refusal != null || _childRefusal != null;
  (Resource, _PlaylistReply)? _childRefusal;

  /// Used during an opted-in post-roll countdown or the final five seconds
  /// of a slow line's startup budget. Never request a key, initialization map,
  /// subtitle or segment. The decoder remains the only segment consumer.
  Future<bool> prepareVodIndex(MediaTarget target) async {
    if (_closed ||
        _selectedPlaylist != null ||
        target.type != 'hls' ||
        !target.url.path.toLowerCase().endsWith('.m3u8') ||
        target.isExpired(margin: const Duration(seconds: 12)))
      return false;
    target.validateFor(manifest);
    final r = (uri: target.url, type: ResourceType.playlist);
    _register(r);
    _selectedPlaylist = target.url;
    _parallelStart = true;
    _checkingNext = true;
    try {
      PublicHttp.mark('prepare-next-index');
      final root = await _playlist(r);
      if (_closed || !root.reusable || !_recentLists.containsKey(r))
        return false;
      final child = _indexChild;
      if (_checkingNext && child != null && child != r) {
        PublicHttp.mark('prepare-next-variant');
        final list = await _playlist(child);
        if (_closed || !list.reusable || !_recentLists.containsKey(child))
          return false;
      }
      PublicHttp.mark('prepared-next-index');
      return true;
    } finally {
      _checkingNext = false;
      _indexChild = null;
    }
  }

  Uri subtitle(Uri url) {
    if (!_subtitleUrls.contains(url)) _denied();
    return _register((uri: url, type: ResourceType.subtitle));
  }

  Uri _register(Resource r) {
    if (_closed) throw const SourceException('CANCELLED');
    PublicHttp.trace('resource-${r.type.name}', r.uri);
    if (!_allowed(r.uri, r.type)) {
      PublicHttp.trace('unlisted-${r.type.name}', r.uri);
      _denied();
    }
    return _assigned.putIfAbsent(r, () {
      if (_assigned.length >= 20000) _invalid();
      final suffix = switch (r.type) {
        ResourceType.mp4 => 'mp4',
        ResourceType.playlist || ResourceType.dash => 'm3u8',
        ResourceType.subtitle => 'vtt',
        ResourceType.key => 'key',
        ResourceType.segment => switch (r.uri.path
            .split('.')
            .last
            .toLowerCase()) {
          'm4s' => 'm4s',
          'mp4' => 'mp4',
          'vtt' => 'vtt',
          'aac' => 'aac',
          _ => 'ts',
        },
      };
      final path = '/$_nonce/${_resources.length}.$suffix';
      _resources[path] = r;
      return Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: _server.port,
        path: path,
      );
    });
  }

  // Generated, nonce-protected local playlists contain only registered
  // resources, never upstream XML or redirect instructions.
  final _localLists = <String, List<int>>{};
  final _views = <String>[];
  bool _multipleVariants = false;
  int _viewId = 0;
  Uri _storeList(String text) {
    if (_localLists.length >= 8) _invalid();
    final path = '/$_nonce/list-${_localLists.length}.m3u8';
    _localLists[path] = utf8.encode(text);
    return Uri.http('127.0.0.1:${_server.port}', path);
  }

  Future<MediaResponse> _fetch(
    Uri uri,
    ResourceType type,
    String? range, {
    PublicRequestCancellation? cancellation,
    String? ifRange,
    bool allowDownload = true,
  }) async {
    if (!_allowed(uri, type)) _denied();
    final source = _download;
    final entry = _downloadEntry;
    if (allowDownload &&
        ifRange == null &&
        source != null &&
        entry != null &&
        type != ResourceType.key &&
        type != ResourceType.subtitle &&
        source.matches(entry)) {
      final shared = await _fromDownload(
        source,
        entry,
        uri,
        type,
        range,
        cancellation,
      );
      if (_closed || cancellation?.cancelled == true)
        throw const _SupersededRead();
      if (shared != null) {
        if (!_reportedLocalRead &&
            (type == ResourceType.segment || type == ResourceType.mp4)) {
          _reportedLocalRead = true;
          _diagnostics?.record(RuntimeStage.downloadHit, bytes: shared.length);
        }
        _onDownloadRead?.call();
        return shared;
      }
      if (!_reportedFallback &&
          (type == ResourceType.segment || type == ResourceType.mp4)) {
        _reportedFallback = true;
        _diagnostics?.record(
          RuntimeStage.onlineFallback,
          level: LogLevel.warning,
        );
      }
    }
    final hosts = [uri.host];
    final at = _clock.elapsedMilliseconds;
    final stage = switch (type) {
      ResourceType.segment => RuntimeStage.mediaSegment,
      ResourceType.playlist || ResourceType.dash => RuntimeStage.playlist,
      ResourceType.mp4 => RuntimeStage.mediaFile,
      ResourceType.key => RuntimeStage.keyRequest,
      ResourceType.subtitle => RuntimeStage.subtitleRequest,
    };
    final MediaResponse raw;
    try {
      raw = _customFetch != null
          ? await _customFetch(uri, hosts, range)
          : await _remote(uri, type, range, hosts, cancellation, ifRange);
    } catch (e, stack) {
      if (!_closed && cancellation?.cancelled != true) {
        _diagnostics?.record(
          stage,
          level: LogLevel.error,
          ms: _clock.elapsedMilliseconds - at,
          code: e is TimeoutException
              ? 'TIMEOUT'
              : e is TransferFailure
              ? e.code
              : 'NETWORK_ERROR',
          status: e is TransferFailure ? e.status : null,
          error: e,
          stack: stack,
        );
      }
      rethrow;
    }
    final elapsed = _clock.elapsedMilliseconds - at;
    final failed = raw.status >= 400;
    if (_diagnostics != null &&
        !_closed &&
        (failed || elapsed >= 1500 || _sampledResponses.add(type))) {
      _diagnostics!.record(
        stage,
        status: raw.status,
        level: failed
            ? LogLevel.error
            : elapsed >= 1500
            ? LogLevel.warning
            : LogLevel.debug,
        ms: elapsed,
        bytes: raw.length,
        code: failed
            ? switch (raw.status) {
                401 || 403 => 'ACCESS_DENIED',
                404 => 'NOT_FOUND',
                429 => 'RATE_LIMITED',
                _ => 'UNAVAILABLE',
              }
            : null,
      );
    }
    if (type == ResourceType.segment)
      _window.observed(_clock.elapsedMilliseconds - at);
    return MediaResponse(
      raw.url,
      raw.status,
      raw.body.map((bytes) {
        if (!_closed) _rate.add(bytes.length);
        return bytes;
      }),
      length: raw.length,
      contentRange: raw.contentRange,
      mimeType: raw.mimeType,
      etag: raw.etag,
      retryAfter: raw.retryAfter,
      canReuse: raw.canReuse,
    );
  }

  Future<MediaResponse> _remote(
    Uri uri,
    ResourceType type,
    String? range,
    List<String> hosts,
    PublicRequestCancellation? cancellation,
    String? ifRange,
  ) async {
    Uri effective = uri;
    final response = await _client!.request(
      uri,
      hosts,
      redirects: 3,
      playbackUrl: type == ResourceType.subtitle
          ? null
          : (next) => _allowed(next, type),
      cancellation: cancellation,
      headers: {
        if (range != null) 'range': range,
        if (ifRange != null) 'if-range': ifRange,
      },
      onFinalUri: (destination) => effective = destination,
    );
    return MediaResponse(
      effective,
      response.statusCode,
      response,
      length: response.contentLength,
      contentRange: response.headers.value(HttpHeaders.contentRangeHeader),
      mimeType: response.headers.contentType?.mimeType,
      etag: response.headers.value('etag'),
      retryAfter: response.headers['retry-after'] != null,
      canReuse: !(response.headers['cache-control'] ?? const <String>[]).any(
        (v) => v.toLowerCase().contains('no-store'),
      ),
    );
  }

  /// Only byte-identical public files with a reviewed second host can
  /// fail over. Never forward credentials, signed queries or access denials.
  Future<MediaResponse> _openResource(Resource r, String? range) async {
    final original = r.uri;
    final selected = _usingReplica[original];
    if (selected != null) return _fetch(selected, r.type, range);
    final alt = r.type == ResourceType.mp4 && !original.hasQuery
        ? _replicaFor?.call(original)
        : null;
    if (alt == null) return _fetch(original, r.type, range);
    if (alt == original ||
        !manifest.allowsMedia(alt) ||
        original.replace(host: alt.host) != alt)
      _denied();
    try {
      final reply = await _fetch(original, r.type, range);
      if (!const {502, 503, 504}.contains(reply.status) ||
          !manifest.allowsMedia(reply.url))
        return reply;
      await reply.body.listen(null).cancel();
    } on SocketException {
      // A failed connection has not supplied any playback bytes.
    } on TimeoutException {
      // One alternate is permitted within the original playback deadline.
    } on HttpException {
      // Connection closed before a response.
    }
    if (_closed) throw const SourceException('CANCELLED');
    _usingReplica[original] = alt;
    return _fetch(alt, r.type, range);
  }

  // Remember only the refusal status for this entrypoint. A fresh user
  // request creates a fresh gateway, never a persistent deny list.
  Uri? _selectedPlaylist;
  _PlaylistReply? _refusal;
  Uri? get deniedEntry =>
      _refusal?.error == 'ACCESS_DENIED' ? _selectedPlaylist : null;

  final _timeline = <Resource, _VodSpan>{};
  bool _parallelStart = false;
  Resource? _firstPart, _secondPart;
  _SegmentRead? _ahead;
  Timer? _aheadLimit;

  void endStartup() {
    _parallelStart = false;
    _aheadLimit?.cancel();
    _ahead?.discard();
    _ahead = null;
    _firstPart = null;
    _secondPart = null;
  }

  Future<MediaResponse> _requestSegment(
    Resource r,
    String? range,
    PublicRequestCancellation token,
  ) async {
    final watch = Stopwatch()..start();
    for (int pass = 0; ; pass++) {
      if (_closed || token.cancelled) throw const _SupersededRead();
      final retry = pass == 0 && !r.uri.hasQuery;
      try {
        final res = await _fetch(r.uri, r.type, range, cancellation: token);
        if (!retry ||
            watch.elapsedMilliseconds > 3500 ||
            res.retryAfter ||
            !const {502, 503, 504}.contains(res.status) ||
            !_allowed(res.url, r.type))
          return res;
        await _SegmentRead._cancel(res);
      } catch (e) {
        if (!retry ||
            watch.elapsedMilliseconds > 3500 ||
            !(e is SocketException ||
                e is HttpException ||
                e is TimeoutException))
          rethrow;
      }
      if (_closed || token.cancelled) throw const _SupersededRead();
      PublicHttp.mark('segment-retry');
      _diagnostics?.record(
        RuntimeStage.segmentRetry,
        level: LogLevel.warning,
        ms: watch.elapsedMilliseconds,
        retry: 1,
      );
      await Future<void>.delayed(const Duration(milliseconds: 110));
    }
  }

  Future<MediaResponse> _segment(Resource r, String? range) {
    final span = _timeline[r];
    if (span != null) {
      PublicHttp.mark('part-start-ms', span.startMs);
      if (span.eligible && (range == null || range == 'bytes=0-')) {
        if (_window.enabled) {
          final buffered = _cache.read(r, range, _clock.elapsed);
          if (buffered != null) {
            _window._remember(span, range);
            _window._pending.remove(r)?.discard();
            return Future.value(buffered);
          }
          final finishing = _cache.pending(r, range);
          if (finishing != null) {
            PublicHttp.mark('join-part', span.startMs);
            _window._remember(span, range);
            return Future.value(finishing);
          }
          return _window.load(span, range);
        }
        _window._remember(span, range);
      }
    }
    final pending = _ahead;
    if (pending != null) {
      _ahead = null;
      _aheadLimit?.cancel();
      if (r == pending.resource && range == pending.range) {
        PublicHttp.mark('segment-hit');
        return pending.take();
      }
      pending.discard();
    }
    final direct = _openResource(r, range);
    if (_parallelStart &&
        r == _firstPart &&
        _secondPart != null &&
        (range == null || range == 'bytes=0-') &&
        _yield == null) {
      _parallelStart = false;
      final next = _secondPart!;
      PublicHttp.mark('start-next-segment');
      _ahead = _SegmentRead(next, range, _openResource(next, range));
      _aheadLimit = Timer(const Duration(seconds: 10), endStartup);
    }
    return direct;
  }

  final _starts = <Resource, Future<_PlaylistReply>>{};
  final _inFlight = <Resource, Future<_PlaylistReply>>{};
  final _recentLists = <Resource, ({Duration at, _PlaylistReply reply})>{};
  final _clock = Stopwatch()..start();

  // Pausing mpv alone can still download several old HLS fragments while a
  // replacement is opening. Hold new reads briefly, without cancelling the
  // old connection or breaking immediate fallback if the switch fails.
  Completer<void>? _yield;
  Timer? _yieldLimit;
  void giveWay() {
    if (_closed || _yield != null) return;
    endStartup();
    _window.pause();
    _yield = Completer<void>();
    // Leave headroom for the paused decoder's loopback read timeout.
    _yieldLimit = Timer(const Duration(seconds: 8), resumeReads);
  }

  void resumeReads() {
    _yieldLimit?.cancel();
    _yieldLimit = null;
    _yield?.complete();
    _yield = null;
  }

  int _listBytes = 0;

  Future<_PlaylistReply> _playlist(Resource r) {
    if (r.uri == _selectedPlaylist && _refusal != null)
      return Future.value(_refusal);
    final rejected = _childRefusal;
    if (rejected != null && rejected.$1 == r) return Future.value(rejected.$2);
    final active = _inFlight[r];
    if (active != null) return active;
    final cached = _recentLists[r];
    if (cached != null) {
      if (_clock.elapsed - cached.at < const Duration(seconds: 15)) {
        PublicHttp.mark('playlist-hit');
        return Future.value(cached.reply);
      }
      _recentLists.remove(r);
      _listBytes -= cached.reply.body!.length;
    }
    return _inFlight.putIfAbsent(
      r,
      () => _loadPlaylist(r).then((result) {
        _inFlight.remove(r);
        if (!_closed && const {401, 403, 429}.contains(result.status)) {
          if (r.uri == _selectedPlaylist) {
            _refusal = result;
          } else if (r == _indexChild) {
            // Hold a single denial until the foreground decoder asks.
            _childRefusal = (r, result);
          }
        }
        if (!_closed &&
            result.reusable &&
            _recentLists.length < 8 &&
            _listBytes + result.body!.length <= 4194304) {
          _recentLists[r] = (at: _clock.elapsed, reply: result);
          _listBytes += result.body!.length;
        }
        return result;
      }),
    );
  }

  String _startupPair(String text, Resource first, Resource second) {
    if (first == second || first.uri.origin != second.uri.origin)
      return 'different-origin';
    if (text.contains('#EXT-X-MAP') ||
        text.contains('#EXT-X-BYTERANGE') ||
        text.contains('#EXT-X-PART') ||
        text.contains('#EXT-X-STREAM-INF') ||
        text.contains('#EXT-X-PRELOAD-HINT') ||
        text.contains('#EXT-X-START') ||
        text.contains('#EXT-X-I-FRAMES-ONLY'))
      return 'complex';
    int seen = 0;
    double? duration;
    for (final raw in LineSplitter.split(text)) {
      final tag = raw.trim();
      if (tag.isEmpty) continue;
      if (tag.startsWith('#EXTINF:')) {
        duration = double.tryParse(tag.substring(8).split(',').first.trim());
        if (const bool.fromEnvironment('CINEISLE_MUTED_TEST') &&
            duration != null &&
            duration.isFinite &&
            duration > 0 &&
            duration < 10000) {
          PublicHttp.mark('vod-part-ms', (duration * 1000).round());
        }
      } else if (tag == '#EXT-X-DISCONTINUITY') {
        // A leading marker starts the first timeline. A marker between
        // parts makes the pair unsuitable for a shared startup read.
        if (seen != 0 || duration != null) return 'discontinuous';
      } else if (tag.startsWith('#EXT-X-GAP')) {
        return 'gap';
      } else if (!tag.startsWith('#')) {
        if (duration == null ||
            !duration.isFinite ||
            duration <= 0 ||
            duration > 6)
          return 'length';
        duration = null;
        seen++;
        if (seen == 2) break;
      }
    }
    if (seen != 2) return 'incomplete';
    if (!first.uri.path.toLowerCase().endsWith('.ts') ||
        !second.uri.path.toLowerCase().endsWith('.ts'))
      return 'container';
    return 'eligible';
  }

  Future<_PlaylistReply> _loadPlaylist(Resource r) async {
    try {
      PublicHttp.mark('request-playlist');
      final source = await _openResource(r, null);
      PublicHttp.mark('headers-playlist', source.status);
      if (_closed ||
          !_allowed(source.url, ResourceType.playlist) ||
          source.status != 200 ||
          source.contentRange != null ||
          source.length > 2097152 ||
          const {'text/html', 'application/json'}.contains(source.mimeType)) {
        await source.body.listen(null).cancel();
        if (_closed) return const _PlaylistReply.failed(410, 'CANCELLED');
        if (!_allowed(source.url, ResourceType.playlist)) _denied();
        if (source.status == 200) _invalid();
        return _PlaylistReply.failed(
          source.status >= 400 && source.status <= 599 ? source.status : 502,
          switch (source.status) {
            401 || 403 => 'ACCESS_DENIED',
            429 => 'RATE_LIMITED',
            404 => 'NOT_FOUND',
            206 => 'INVALID_RESPONSE',
            _ => 'UNAVAILABLE',
          },
        );
      }
      final bytes = await _readBounded(
        source.body.timeout(const Duration(seconds: 20)),
        2097152,
      );
      if (_closed) return const _PlaylistReply.failed(410, 'CANCELLED');
      final raw = utf8.decode(bytes);
      // Apply the edit before allocating loopback routes, building the seek
      // index or prefetching. All consumers see exactly the same timeline.
      final edit = (_skipAds || _readingResume) && !_multipleVariants
          ? filterHlsAds(raw, source.url)
          : null;
      if (_readingResume && edit != null) _resumeEdit = edit;
      final text = _skipAds ? edit?.text ?? raw : raw;
      if (_skipAds && edit != null) {
        PublicHttp.mark('vod-ad-parts', edit.removedParts);
        PublicHttp.mark('vod-ad-ms', edit.removed.inMilliseconds);
      }
      final parts = <Resource>[];
      final variants = <Resource>[];
      Uri register(Resource resource) {
        if ((_checkingNext || _readingResume) &&
            r.uri == _selectedPlaylist &&
            resource.type == ResourceType.playlist &&
            variants.length < 2)
          variants.add(resource);
        if (resource.type == ResourceType.segment) parts.add(resource);
        return _register(resource);
      }

      final encoded = utf8.encode(
        rewritePlaylist(
          text,
          source.url,
          register,
          segmentOrigins: _segmentOrigins,
        ),
      );
      // Do not cache live/event media playlists. Keep the master or a
      // finished VOD list for the initial open only. No keys or video data.
      final finished = RegExp(
        r'^#EXT-X-ENDLIST\s*$',
        multiLine: true,
      ).hasMatch(text);
      final master =
          !text.contains('#EXTINF:') && text.contains('#EXT-X-STREAM-INF:');
      if (master &&
          (text.contains('#EXT-X-MEDIA:') ||
              '#EXT-X-STREAM-INF:'.allMatches(text).length != 1))
        _multipleVariants = true;
      if (master &&
          variants.length == 1 &&
          !text.contains('#EXT-X-MEDIA:') &&
          !text.contains('#EXT-X-I-FRAME-STREAM-INF') &&
          variants.single.uri.path.toLowerCase().endsWith('.m3u8')) {
        _indexChild = variants.single;
      }
      if (finished && !master && _timeline.length + parts.length <= 16000) {
        final track = _VodTimeline.parse(text, parts);
        if (track != null) {
          for (final span in track.spans) {
            _timeline[span.resource] = span;
          }
        }
      }
      // Only the first two segments matter to startup. A splice later in
      // this VOD does not change whether this pair is consecutive.
      if (_parallelStart &&
          finished &&
          parts.length >= 2 &&
          _firstPart == null) {
        final reason = _startupPair(text, parts.first, parts[1]);
        PublicHttp.mark('vod-$reason');
        if (reason == 'eligible') {
          _firstPart = parts.first;
          _secondPart = parts[1];
        }
      } else if (!master) {
        PublicHttp.mark(_parallelStart ? 'vod-open-ended' : 'vod-sequential');
      }
      PublicHttp.mark('playlist-ready');
      return _PlaylistReply.success(encoded, reusable: finished || master);
    } on SourceException catch (e) {
      return _PlaylistReply.failed(
        e.code == 'POLICY_DENIED' ? 403 : 415,
        e.code,
      );
    } on TransferFailure catch (e) {
      return _PlaylistReply.failed(403, e.code);
    } on TimeoutException {
      return const _PlaylistReply.failed(504, 'TIMEOUT');
    } on FormatException {
      return const _PlaylistReply.failed(415, 'UNSUPPORTED_MEDIA');
    } catch (_) {
      return const _PlaylistReply.failed(502, 'UNAVAILABLE');
    }
  }

  Future<void> _serve(HttpRequest request) async {
    final response = request.response;
    // An exiting player may close a pending loopback request before the
    // upstream responds. Observe this future immediately, not only in finally.
    unawaited(response.done.then<void>((_) {}, onError: (Object _) {}));
    var started = false;
    try {
      final r = _resources[request.uri.path];
      if (_closed ||
          (r == null && !_localLists.containsKey(request.uri.path)) ||
          request.uri.hasQuery ||
          request.headers.value(HttpHeaders.hostHeader) !=
              '127.0.0.1:${_server.port}' ||
          request.headers.value('origin') != null ||
          !const {'GET', 'HEAD'}.contains(request.method)) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final cached = _localLists[request.uri.path];
      if (cached != null) {
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl',
        );
        response.contentLength = cached.length;
        if (request.method == 'GET') response.add(cached);
        return;
      }
      if (r == null) _denied();
      if (r.type == ResourceType.playlist) {
        final result = await (_starts.remove(r) ?? _playlist(r));
        if (_closed) return;
        if (result.error != null) {
          response.statusCode = result.status;
          _report(result.error!);
          return;
        }
        final body = result.body!;
        response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl',
        );
        response.contentLength = body.length;
        if (request.method == 'GET') response.add(body);
        return;
      }
      final range = r.type == ResourceType.mp4 || r.type == ResourceType.segment
          ? request.headers.value(HttpHeaders.rangeHeader)
          : null;
      if (r.type == ResourceType.segment && _yield != null) {
        await _yield!.future;
        if (_closed) return;
      }
      final requested = range == null ? null : _ByteRange.parse(range);
      if (range != null && requested == null) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return;
      }
      // Mobile decoders often start with a two-byte probe. Widen to the
      // minimum verifiable signature but only return the bytes requested.
      final probe =
          r.type == ResourceType.mp4 && requested?.isShortProbe == true;
      final sent = probe ? const _ByteRange(0, 11) : requested;
      PublicHttp.mark('request-${r.type.name}');
      final source = r.type == ResourceType.segment && request.method == 'GET'
          ? await _segment(r, range)
          : await _openResource(r, probe ? 'bytes=0-11' : range);
      PublicHttp.mark('headers-${r.type.name}', source.status);
      final body = source.body.timeout(const Duration(seconds: 20));
      if (_closed) {
        await body.listen(null).cancel();
        return;
      }
      if (!_allowed(source.url, r.type) ||
          r.type == ResourceType.subtitle &&
              source.url.origin != r.uri.origin) {
        await body.listen(null).cancel();
        _denied();
      }
      if (!const {200, 206}.contains(source.status)) {
        await body.listen(null).cancel();
        response.statusCode = source.status >= 400 && source.status <= 599
            ? source.status
            : 502;
        _report(switch (source.status) {
          401 || 403 => 'ACCESS_DENIED',
          404 => 'NOT_FOUND',
          429 => 'RATE_LIMITED',
          _ => 'UNAVAILABLE',
        });
        return;
      }
      if (source.mimeType == 'text/html' ||
          source.mimeType == 'application/json') {
        await body.listen(null).cancel();
        _invalid();
      }
      final partial = _checkedPartial(source, sent);
      if (source.status == 206 && partial == null ||
          source.status == 200 && source.contentRange != null) {
        await body.listen(null).cancel();
        response.statusCode = HttpStatus.badGateway;
        PublicHttp.mark(sent == null ? 'unexpected-partial' : 'invalid-range');
        _report('INVALID_RESPONSE');
        return;
      }
      response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      if (probe) {
        final bytes = partial == null
            ? await _prefix12(body)
            : await _readBounded(body, 12);
        if (!_mp4Header(bytes)) _invalid();
        final end = requested!.end!;
        final total = partial?.total ?? source.length;
        if (total >= 0 && total < 12) _invalid();
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-$end/${total < 0 ? "*" : total}',
        );
        response.contentLength = end + 1;
        if (request.method != 'HEAD') response.add(bytes.sublist(0, end + 1));
        return;
      }
      if (r.type == ResourceType.dash) {
        final bytes = await _readBounded(body, 65536);
        final manifestText = rewriteStaticDash(
          utf8.decode(bytes),
          source.url,
          _register,
          _storeList,
        );
        final encoded = utf8.encode(manifestText);
        _localLists[request.uri.path] = encoded;
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/vnd.apple.mpegurl',
        );
        response.contentLength = encoded.length;
        if (request.method != 'HEAD') response.add(encoded);
        return;
      }
      if (r.type == ResourceType.subtitle || r.type == ResourceType.key) {
        final bytes = await _readBounded(
          body,
          r.type == ResourceType.key ? 16 : 2097152,
        );
        if (r.type == ResourceType.key && bytes.length != 16) _invalid();
        if (r.type == ResourceType.subtitle &&
            !utf8.decode(bytes).trimLeft().startsWith('WEBVTT'))
          _invalid();
        response.headers.set(
          HttpHeaders.contentTypeHeader,
          r.type == ResourceType.key ? 'application/octet-stream' : 'text/vtt',
        );
        response.contentLength = bytes.length;
        if (request.method != 'HEAD') response.add(bytes);
        return;
      }
      final fromZero = partial == null || partial.start == 0;
      if (request.method == 'HEAD') {
        await body.listen(null).cancel();
        _setMediaHeaders(response, source, r.type);
        return;
      }
      final checked = _verifyStream(
        body,
        mp4: r.type == ResourceType.mp4 && fromZero,
      );
      final repair =
          r.type == ResourceType.segment &&
          _window.enabled &&
          _timeline[r]?.eligible == true &&
          (range == null || range == 'bytes=0-') &&
          (partial == null ||
              partial.start == 0 && partial.total == source.length);
      final replay = repair && _views.isNotEmpty
          ? _cache.startProbe(r, range, source)
          : null;
      final stream = repair
          ? _streamFragment(r, source, range, checked, store: replay == null)
          : checked;
      final epoch = _window._serial;
      final iterator = StreamIterator(
        replay != null
            ? _cache.finishProbe(
                r,
                range,
                replay,
                stream,
                () => !_closed && _yield == null && epoch == _window._serial,
                () => _clock.elapsed,
              )
            : stream,
      );
      try {
        if (!await iterator.moveNext()) _invalid();
        _setMediaHeaders(response, source, r.type);
        started = true;
        PublicHttp.mark('first-byte-${r.type.name}');
        response.add(iterator.current);
        await response.flush();
        while (await iterator.moveNext()) {
          response.add(iterator.current);
          await response.flush();
        }
      } finally {
        await iterator.cancel();
      }
    } on _SupersededRead {
      if (!started) response.statusCode = HttpStatus.noContent;
    } on SourceException catch (e, stack) {
      if (!_closed && e.code != 'CANCELLED')
        _diagnostics?.record(
          RuntimeStage.gatewayFailure,
          level: LogLevel.error,
          code: e.code,
          error: e,
          stack: stack,
        );
      if (!started) response.statusCode = e.code == 'POLICY_DENIED' ? 403 : 415;
      PublicHttp.trace('gateway-${e.code}', manifest.baseUrl);
      _report(e.code);
    } on TransferFailure catch (e, stack) {
      if (!_closed && e.code != 'CANCELLED')
        _diagnostics?.record(
          RuntimeStage.gatewayFailure,
          level: LogLevel.error,
          status: e.status,
          code: e.code,
          error: e,
          stack: stack,
        );
      if (!started) response.statusCode = 403;
      _report(e.code);
    } catch (error, stack) {
      if (!_closed && (!started || error is TimeoutException))
        _diagnostics?.record(
          RuntimeStage.gatewayFailure,
          level: LogLevel.error,
          code: error is TimeoutException ? 'TIMEOUT' : 'NETWORK_ERROR',
          error: error,
          stack: stack,
        );
      if (!started) {
        response.statusCode = 502;
        _report('UNAVAILABLE');
      }
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }

  void _setMediaHeaders(
    HttpResponse out,
    MediaResponse upstream,
    ResourceType type,
  ) {
    // A second read can start while the first fragment is still arriving.
    // Flush the verified prefix directly to the reopened decoder.
    if (type == ResourceType.segment && _views.isNotEmpty) {
      out.bufferOutput = false;
    }
    out.statusCode = upstream.status;
    out.headers.set(
      HttpHeaders.contentTypeHeader,
      type == ResourceType.mp4 ? 'video/mp4' : 'application/octet-stream',
    );
    out.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    if (upstream.length >= 0) out.contentLength = upstream.length;
    if (upstream.contentRange != null)
      out.headers.set(HttpHeaders.contentRangeHeader, upstream.contentRange!);
  }

  void _report(String code) {
    if (!_closed) _onFailure?.call(code);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _diagnostics = null;
    _download = null;
    _downloadEntry = null;
    _onDownloadRead = null;
    resumeReads();
    _window.dispose();
    _cache.clear();
    endStartup();
    _refusal = null;
    _childRefusal = null;
    _selectedPlaylist = null;
    _starts.clear();
    _inFlight.clear();
    _recentLists.clear();
    _listBytes = 0;
    _resources.clear();
    _subtitleUrls.clear();
    _timeline.clear();
    _localLists.clear();
    _usingReplica.clear();
    _assigned.clear();
    _client?.close();
    await _server.close(force: true);
  }
}

Future<Uint8List> _readBounded(Stream<List<int>> input, int max) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in input) {
    if (bytes.length + chunk.length > max) _invalid();
    bytes.add(chunk);
  }
  return bytes.takeBytes();
}

Stream<List<int>> _verifyStream(
  Stream<List<int>> body, {
  required bool mp4,
}) async* {
  final prefix = BytesBuilder(copy: false);
  bool valid = false;
  await for (final chunk in body) {
    if (valid) {
      yield chunk;
      continue;
    }
    prefix.add(chunk);
    if (prefix.length < 12) continue;
    final data = prefix.takeBytes();
    if (mp4 && !_mp4Header(data)) _invalid();
    final start = String.fromCharCodes(data.take(128)).trimLeft().toLowerCase();
    // A non-zero MP4 range or an encrypted segment may start with any
    // individual byte. Only reject recognizable text/playlist signatures.
    if (const [
      '#extm3u',
      '<html',
      '<!doctype',
      '<?xml',
      '<mpd',
      '<asx',
      '[playlist]',
    ].any(start.startsWith))
      _invalid();
    valid = true;
    yield data;
  }
  if (!valid && prefix.isNotEmpty) {
    if (mp4) _invalid();
    yield prefix.takeBytes();
  }
}
