import 'dart:async';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';

import 'public_http.dart';

class TransferGrant {
  final Uri url;
  final List<String> allowedHosts;
  final bool pluginAllowsDownload, itemAllowsDownload;
  final bool builtIn, skipAds;
  final String format;
  final SourceManifest? manifest;
  final DateTime? expiresAt;
  // The player can queue ordinary media without a plugin download API.
  // A media declaration never confers a right to retain protected keys.
  final bool allowOfflineKeys;
  final MediaTarget? media;
  final Set<String> segmentOrigins;

  /// A user-selected episode resolved by the player. No file URL, request
  /// header or destination path is supplied by the plugin.
  TransferGrant.playback({
    this.skipAds = true,
    this.expiresAt,
    this.allowOfflineKeys = true,
    this.media,
    required this.url,
    required this.format,
    required SourceManifest manifest,
    List<String> segmentOrigins = const [],
  })  : manifest = manifest,
        allowedHosts = [url.host],
        builtIn = manifest.type == 'web',
        segmentOrigins = manifest.type == 'web'
            ? Set.unmodifiable(segmentOrigins)
            : const {},
        pluginAllowsDownload = false,
        itemAllowsDownload = false;
  bool get fromPlayer => manifest != null;
  bool accepts(Uri target, {bool fragment = false}) =>
      manifest?.allowsMedia(target,
          allowSegmentPort: fragment && segmentOrigins.isNotEmpty) ??
      allowedHosts.contains(target.host);
  void check(Uri target, {bool fragment = false}) {
    PublicHttp.check(target, allowedHosts,
        segmentOrigins: fragment ? segmentOrigins : const {},
        playbackUrl:
            fromPlayer ? (next) => accepts(next, fragment: fragment) : null);
  }

  const TransferGrant({
    required this.url,
    this.builtIn = false,
    required this.allowedHosts,
    required this.pluginAllowsDownload,
    required this.itemAllowsDownload,
    required this.format,
  })  : media = null,
        manifest = null,
        expiresAt = null,
        allowOfflineKeys = false,
        skipAds = false,
        segmentOrigins = const {};
  void validate() {
    if (fromPlayer) {
      if (!manifest!.supportsPlayback)
        throw const TransferFailure('DOWNLOAD_DENIED');
      try {
        MediaTarget(url: url, type: format).validateFor(manifest!);
      } on SourceException catch (e) {
        throw TransferFailure(e.code);
      }
      check(url);
      return;
    }
    if (!(pluginAllowsDownload && itemAllowsDownload))
      throw const TransferFailure('DOWNLOAD_DENIED');
    if (format != 'mp4') throw const TransferFailure('UNSUPPORTED_MEDIA');
    PublicHttp.check(url, allowedHosts);
  }
}

class TransferResponse {
  final int status;
  final int length;
  final String? etag, range, mimeType;
  final Uri? effective;
  final String? cacheControl, expires, date, age;
  bool get forbidsStorage =>
      cacheControl
          ?.split(',')
          .any((s) => s.split('=').first.trim().toLowerCase() == 'no-store') ??
      false;
  final Stream<List<int>> stream;
  const TransferResponse(
    this.status,
    this.length,
    this.stream, {
    this.etag,
    this.range,
    this.mimeType,
    this.effective,
    this.cacheControl,
    this.expires,
    this.date,
    this.age,
  });
}

abstract interface class Transport {
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  );
  void cancel();
}

/// Production transports have an independent HTTP pool per worker isolate.
/// In-memory clients can return null to drive the scheduler deterministically.
abstract interface class SegmentTransport implements Transport {
  SegmentTransport? fork();
  Future<TransferResponse> fetch(TransferGrant grant, Uri uri,
      {int? start, int? end, String? validator, bool fragment = false});
}

class HttpsTransport implements SegmentTransport {
  PublicHttp? _http;
  bool _cancelled = false;
  @override
  HttpsTransport fork() => HttpsTransport();
  @override
  Future<TransferResponse> fetch(TransferGrant grant, Uri uri,
      {int? start, int? end, String? validator, bool fragment = false}) async {
    if (_cancelled) throw const TransferFailure('CANCELLED');
    grant.check(uri, fragment: fragment);
    _http ??= PublicHttp(
        builtIn: grant.builtIn,
        segmentOrigins: grant.segmentOrigins,
        playbackProxy: grant.fromPlayer
            ? (url) =>
                PublicHttp.localProxyHosts
                    .contains(grant.manifest!.baseUrl.host) &&
                grant.accepts(url, fragment: true)
            : null);
    Uri effective = uri;
    final response = await _http!.request(uri, grant.allowedHosts,
        redirects: 3,
        onFinalUri: (to) => effective = to,
        playbackUrl: grant.fromPlayer
            ? (to) => grant.accepts(to, fragment: fragment)
            : null,
        headers: {
          if (start != null) 'range': 'bytes=$start-${end ?? ''}',
          if (start != null && validator != null) 'if-range': validator,
        });
    final status = response.statusCode;
    if (status != 200 && status != 206) {
      await response.listen(null, onError: (Object _) {}).cancel();
      throw TransferFailure(
          switch (status) {
            401 || 403 => 'EXPIRED',
            416 => 'STALE_RANGE',
            404 => 'NOT_FOUND',
            429 => 'RATE_LIMITED',
            _ => 'UNAVAILABLE',
          },
          status: status);
    }
    final mime = response.headers.contentType?.mimeType;
    if (mime == 'text/html' || mime == 'application/json') {
      await response.listen(null, onError: (Object _) {}).cancel();
      throw const TransferFailure('INVALID_RESPONSE');
    }
    return TransferResponse(status, response.contentLength, response,
        effective: effective,
        cacheControl:
            response.headers[HttpHeaders.cacheControlHeader]?.join(','),
        expires: response.headers[HttpHeaders.expiresHeader]?.first,
        date: response.headers[HttpHeaders.dateHeader]?.first,
        age: response.headers['age']?.first,
        mimeType: mime,
        range: response.headers.value(HttpHeaders.contentRangeHeader),
        etag: response.headers.value(HttpHeaders.etagHeader));
  }

  @override
  Future<TransferResponse> open(
    TransferGrant grant,
    int offset,
    String? validator,
  ) async {
    grant.validate();
    final response = await fetch(grant, grant.url,
        start: offset > 0 && validator != null ? offset : null,
        validator: validator);
    final mime = response.mimeType;
    if (mime != null &&
        !const {
          'video/mp4',
          'application/octet-stream',
          'application/mp4',
          'binary/octet-stream'
        }.contains(mime)) {
      await response.stream.listen(null, onError: (Object _) {}).cancel();
      throw const TransferFailure('UNSUPPORTED_MEDIA');
    }
    return response;
  }

  @override
  void cancel() {
    _cancelled = true;
    _http?.close();
  }
}
