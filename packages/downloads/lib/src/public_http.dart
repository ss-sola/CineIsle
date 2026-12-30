import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cineisle_core/cineisle_core.dart'
    show LogLevel, RuntimeStage, RuntimeTrace;

class TransferFailure implements Exception {
  const TransferFailure(this.code, {this.status, this.retryable = false});
  final bool retryable;
  final int? status;
  final String code;
  @override
  String toString() => code;
}

/// Stops a single pending GET without closing unrelated connections in
/// the shared pool. After headers, the body subscription owns cancellation.
final class PublicRequestCancellation {
  HttpClientRequest? _pending;
  bool _stopped = false;
  bool get cancelled => _stopped;
  void _check() {
    if (_stopped) throw const TransferFailure('CANCELLED');
  }

  void _attach(HttpClientRequest request) {
    if (_stopped) {
      request.done.ignore();
      request.abort(const TransferFailure('CANCELLED'));
      throw const TransferFailure('CANCELLED');
    }
    _pending = request;
  }

  void _detach(HttpClientRequest request) {
    if (identical(_pending, request)) _pending = null;
  }

  void cancel() {
    _stopped = true;
    _pending?.abort(const TransferFailure('CANCELLED'));
    _pending = null;
  }
}

/// Resolve once and connect to the approved address, keeping the original host
/// for TLS. Never trust cookies or headers from a plugin. Redirects are explicit.
class PublicHttp {
  // The separate Windows test target receives names only; credentials,
  // queries, paths, bodies and headers never enter its reports.
  static void Function(String, String)? diagnostics;

  // Timing observer in isolated integration targets only. No URLs or bodies.
  static void Function(String, int?)? timing;
  static void mark(String stage, [int? elapsedMs]) {
    if (const bool.fromEnvironment('CINEISLE_MUTED_TEST')) {
      timing?.call(stage, elapsedMs);
    }
  }

  static void trace(String event, Uri uri) {
    if (const bool.fromEnvironment('CINEISLE_MUTED_TEST') &&
        RegExp(r'^[a-z0-9.-]{1,120}$').hasMatch(uri.host))
      diagnostics?.call(event, uri.host);
  }

  static bool isGlobal(InternetAddress address) {
    final bytes = address.rawAddress;
    if (address.isLinkLocal || address.isLoopback || address.isMulticast)
      return false;
    if (bytes.length == 16) {
      // Only global IPv6 unicast. Exclude transition and documentation ranges.
      if ((bytes.first & 224) != 32) return false;
      if (bytes[0] == 32 &&
          (bytes[1] == 2 ||
              (bytes[1] == 1 &&
                  (bytes[2] == 0 || (bytes[2] == 13 && bytes[3] == 184)))))
        return false;
      return true;
    }
    final a = bytes[0], b = bytes[1];
    if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
    if (a == 100 && b >= 64 && b <= 127) return false;
    if (a == 169 && b == 254 || a == 172 && b >= 16 && b <= 31) return false;
    if (a == 192 &&
        (b == 168 ||
            b == 0 && (bytes[2] == 0 || bytes[2] == 2) ||
            b == 88 && bytes[2] == 99)) return false;
    if (a == 198 && (b == 18 || b == 19 || b == 51 && bytes[2] == 100) ||
        a == 203 && b == 0 && bytes[2] == 113) return false;
    return true;
  }

  /// The normal transfer path keeps its exact grants. Only the playback
  /// gateway supplies a URL validator, scoped to the current resource type.
  static void check(
    Uri uri,
    Iterable<String> hosts, {
    Set<String> segmentOrigins = const {},
    bool Function(Uri)? playbackUrl,
  }) {
    if (uri.scheme != 'https' ||
        !uri.hasAuthority ||
        (uri.port != 443 &&
            !(uri.port == 65 &&
                (playbackUrl != null
                    ? segmentOrigins.isNotEmpty
                    : segmentOrigins.contains(uri.origin)))) ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !uri.host.contains('.') ||
        InternetAddress.tryParse(uri.host) != null ||
        uri.host.endsWith('.local') ||
        uri.host.endsWith('.localhost') ||
        (playbackUrl == null ? !hosts.contains(uri.host) : !playbackUrl(uri))) {
      trace('transport-denied', uri);
      throw const TransferFailure('POLICY_DENIED');
    }
  }

  // A local proxy, if selected by the host, is still fixed to loopback.
  static Set<String> localProxyHosts = const {};
  final HttpClient _client;
  final bool builtIn;
  final Set<String> segmentOrigins;
  final bool Function(Uri)? _playbackProxy;
  bool useLocalProxy(Uri url) =>
      builtIn &&
      url.scheme == 'https' &&
      url.hasAuthority &&
      url.userInfo.isEmpty &&
      !url.hasFragment &&
      (url.port == 443 || (url.port == 65 && segmentOrigins.isNotEmpty)) &&
      ((localProxyHosts.contains(url.host) &&
              (url.port == 443 || segmentOrigins.contains(url.origin))) ||
          _playbackProxy?.call(url) == true);

  // Clash may return both benchmark networks for one hostname. Only a
  // confirmed loopback proxy receives these hostnames. Direct sockets never
  // connect to the benchmark addresses, nor to private or mixed answers.
  static bool isProxyAddress(InternetAddress address) {
    final b = address.rawAddress;
    if (b.length == 4) return b[0] == 198 && (b[1] == 18 || b[1] == 19);
    return b.length == 16 &&
        b[0] == 0x20 &&
        b[1] == 0x01 &&
        b[2] == 0 &&
        b[3] == 0x02 &&
        b[4] == 0 &&
        b[5] == 0;
  }

  static bool canConnect(Iterable<InternetAddress> addresses,
          {bool viaLocalProxy = false}) =>
      addresses.isNotEmpty &&
      (addresses.every(isGlobal) ||
          (viaLocalProxy && addresses.every(isProxyAddress)));

  PublicHttp(
      {this.builtIn = false,
      this.segmentOrigins = const {},
      bool Function(Uri)? playbackProxy})
      : _playbackProxy = playbackProxy,
        _client = HttpClient() {
    _client
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 12)
      ..idleTimeout = const Duration(seconds: 12)
      ..findProxy =
          ((uri) => useLocalProxy(uri) ? 'PROXY 127.0.0.1:7897' : 'DIRECT')
      ..connectionFactory = (url, proxyHost, proxyPort) async {
        if (proxyHost != null) {
          if (!useLocalProxy(url) ||
              proxyHost != '127.0.0.1' ||
              proxyPort != 7897) {
            throw const TransferFailure('POLICY_DENIED');
          }
          // CDN names learned at runtime are not added to the global proxy
          // list. Reject private/mixed DNS answers even on the proxy path.
          if (_playbackProxy != null) {
            final records = await InternetAddress.lookup(url.host)
                .timeout(const Duration(seconds: 10));
            if (!canConnect(records, viaLocalProxy: true)) {
              throw const TransferFailure('POLICY_DENIED');
            }
          }
          // HttpClient establishes CONNECT and performs end-to-end TLS with
          // the original host. The local proxy itself speaks plain HTTP.
          return Socket.startConnect(InternetAddress.loopbackIPv4, 7897);
        }
        final choices = await InternetAddress.lookup(url.host)
            .timeout(const Duration(seconds: 10));
        if (builtIn && choices.any(isProxyAddress)) {
          throw const TransferFailure('DNS_FILTERED');
        }
        if (!canConnect(choices)) throw const TransferFailure('POLICY_DENIED');
        final address = choices.firstWhere(
          (a) => a.type == InternetAddressType.IPv4,
          orElse: () => choices.first,
        );
        final tcp = await Socket.startConnect(address, url.port);
        Socket? active;
        var aborted = false;
        final tls = tcp.socket.then<Socket>((s) async {
          active = s;
          if (aborted) {
            s.destroy();
            throw const TransferFailure('CANCELLED');
          }
          try {
            final secure = await SecureSocket.secure(s, host: url.host);
            active = secure;
            if (aborted) {
              secure.destroy();
              throw const TransferFailure('CANCELLED');
            }
            return secure;
          } catch (_) {
            s.destroy();
            rethrow;
          }
        });
        return ConnectionTask.fromSocket(tls, () {
          aborted = true;
          if (active != null) {
            active!.destroy();
          } else {
            tcp.cancel();
          }
        });
      };
  }
  Future<HttpClientResponse> request(
    Uri uri,
    List<String> allowed, {
    Map<String, String> headers = const {},
    List<int>? body,
    int redirects = 0,
    void Function(Uri)? onFinalUri,
    bool Function(Uri)? playbackUrl,
    PublicRequestCancellation? cancellation,
  }) async {
    // Only the host's source-operation zone is active here. Report the
    // response envelope and timing, never its URL, headers or body.
    final observer = RuntimeTrace.current;
    final timer = observer == null ? null : (Stopwatch()..start());
    try {
      final response = await _request(uri, allowed,
          headers: headers,
          body: body,
          redirects: redirects,
          onFinalUri: onFinalUri,
          playbackUrl: playbackUrl,
          cancellation: cancellation);
      final status = response.statusCode;
      observer?.record(RuntimeStage.sourceHttp,
          level: status >= 400 ? LogLevel.warning : LogLevel.debug,
          ms: timer?.elapsedMilliseconds,
          status: status,
          bytes: response.contentLength);
      return response;
    } catch (error, stack) {
      if (cancellation?.cancelled != true) {
        observer?.record(RuntimeStage.sourceHttp,
            level: LogLevel.error,
            ms: timer?.elapsedMilliseconds,
            code: error is TransferFailure
                ? error.code
                : error is TimeoutException
                    ? 'TIMEOUT'
                    : 'NETWORK_ERROR',
            error: error,
            stack: stack);
      }
      rethrow;
    }
  }

  Future<HttpClientResponse> _request(
    Uri uri,
    List<String> allowed, {
    Map<String, String> headers = const {},
    List<int>? body,
    int redirects = 0,
    void Function(Uri)? onFinalUri,
    bool Function(Uri)? playbackUrl,
    PublicRequestCancellation? cancellation,
  }) async {
    if (body != null && playbackUrl != null)
      throw const TransferFailure('POLICY_DENIED');
    // Each redirect is checked afresh. Only the playback gateway may
    // authorize a different CDN on an approved segment port.
    final allowedOrigin = builtIn &&
            body == null &&
            uri.hasAuthority &&
            uri.scheme == 'https' &&
            segmentOrigins.contains(uri.origin)
        ? <String>{uri.origin}
        : const <String>{};
    for (var hop = 0;; hop++) {
      cancellation?._check();
      check(uri, allowed,
          playbackUrl: playbackUrl,
          segmentOrigins: playbackUrl == null ? allowedOrigin : segmentOrigins);
      final req = await _client
          .openUrl(body == null ? 'GET' : 'POST', uri)
          .timeout(const Duration(seconds: 15));
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      for (final entry in headers.entries) {
        if (!{
          'range',
          'if-range',
          'content-type',
          'accept',
        }.contains(entry.key.toLowerCase())) {
          req.abort();
          throw const TransferFailure('POLICY_DENIED');
        }
        req.headers.set(entry.key, entry.value);
      }
      if (body != null) {
        req.contentLength = body.length;
        req.add(body);
      }
      cancellation?._attach(req);
      final HttpClientResponse response;
      try {
        response = await req.close().timeout(const Duration(seconds: 20),
            onTimeout: () {
          req.abort(const TransferFailure('TIMEOUT'));
          throw TimeoutException('Response headers');
        });
      } finally {
        cancellation?._detach(req);
      }
      if (cancellation?.cancelled == true) {
        await response.listen(null, onError: (Object _) {}).cancel();
        throw const TransferFailure('CANCELLED');
      }
      trace('http-${response.statusCode}', uri);
      if (!response.isRedirect) {
        onFinalUri?.call(uri);
        return response;
      }
      final next = response.headers.value(HttpHeaders.locationHeader);
      await response.listen(null).cancel();
      if (next == null || hop >= redirects || body != null)
        throw const TransferFailure('POLICY_DENIED');
      if (next.length > 16384 || RegExp(r'[\s\\]').hasMatch(next)) {
        throw const TransferFailure('POLICY_DENIED');
      }
      uri = uri.resolve(next);
    }
  }

  Future<Uint8List> bytes(
    Uri uri,
    List<String> allowed, {
    int max = 2097152,
    List<int>? body,
    Map<String, String> headers = const {},
    int redirects = 0,
    void Function(Uri)? onFinalUri,
  }) async {
    final response = await request(
      uri,
      allowed,
      body: body,
      headers: headers,
      redirects: redirects,
      onFinalUri: onFinalUri,
    );
    if (response.statusCode != 200 || response.contentLength > max) {
      await response.listen(null).cancel();
      throw TransferFailure(
          switch (response.statusCode) {
            401 || 403 => 'ACCESS_DENIED',
            404 => 'NOT_FOUND',
            429 => 'RATE_LIMITED',
            200 => 'INVALID_RESPONSE',
            _ => 'UNAVAILABLE',
          },
          status: response.statusCode);
    }
    final result = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 15))) {
      if (result.length + chunk.length > max)
        throw const TransferFailure('INVALID_RESPONSE');
      result.add(chunk);
    }
    return result.takeBytes();
  }

  void close() => _client.close(force: true);
}
