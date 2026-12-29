import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

/// Each active operation has its own cancellable connection. Idle TLS
/// connections may be reused by this origin only. Responses are never cached.
final class PublicDocumentReader {
  final _idle = <(String, String, String), PublicHttp>{};
  final _busy = <PublicHttp>{};
  bool _closed = false;
  int _epoch = 0;

  void dropIdleConnections() {
    ++_epoch;
    for (final client in _idle.values) {
      client.close();
    }
    _idle.clear();
  }

  void close() {
    _closed = true;
    dropIdleConnections();
    for (final client in _busy) {
      client.close();
    }
    _busy.clear();
  }

  Future<JsonMap> read(PageRequest request) async {
    final m = request.manifest;
    final uri = request.url;
    if (m.type != 'web' ||
        request.rules.documentPlayback == null ||
        uri.origin != m.baseUrl.origin ||
        !m.allowsNavigation(uri)) {
      throw const SourceException('POLICY_DENIED');
    }
    if (_closed || request.isCancelled)
      throw const SourceException('CANCELLED');
    final epoch = _epoch;
    for (int pass = 0; ; pass++) {
      if (_closed || request.isCancelled || epoch != _epoch)
        throw const SourceException('CANCELLED');
      try {
        return await _request(request, Duration(seconds: pass == 0 ? 7 : 6));
      } catch (e) {
        if (_closed || request.isCancelled || epoch != _epoch) {
          throw const SourceException('CANCELLED');
        }
        PublicHttp.mark(
          'document-error-${request.operation}',
          e is TransferFailure ? e.status : null,
        );
        final temporary =
            e is SocketException ||
            e is HttpException ||
            e is TimeoutException ||
            (e is TransferFailure &&
                (const {408, 500, 502, 503, 504}.contains(e.status) ||
                    e.code == 'TIMEOUT'));
        if (pass == 0 && temporary) {
          PublicHttp.mark('retry-document');
          await Future.any<void>([
            request.cancelled,
            Future<void>.delayed(const Duration(milliseconds: 180)),
          ]);
          continue;
        }
        if (e is TransferFailure) throw SourceException(e.code);
        if (e is TimeoutException) throw const SourceException('TIMEOUT');
        if (e is FormatException)
          throw const SourceException('INVALID_RESPONSE');
        if (e is IOException) throw const SourceException('UNAVAILABLE');
        rethrow;
      }
    }
  }

  Future<JsonMap> _request(PageRequest request, Duration budget) async {
    final m = request.manifest;
    final uri = request.url;
    final key = (m.id, m.version, uri.origin);
    final epoch = _epoch;
    final client = _idle.remove(key) ?? PublicHttp(builtIn: true);
    _busy.add(client);
    bool live = true, reusable = false;
    unawaited(
      request.cancelled.then((_) {
        if (live) client.close();
      }),
    );
    try {
      PublicHttp.mark('page-${request.operation}');
      final bytes = await client
          .bytes(
            uri,
            m.siteHosts,
            headers: const {'accept': 'text/html,application/xhtml+xml'},
            redirects: 0,
          )
          .timeout(budget);
      if (_closed || request.isCancelled)
        throw const SourceException('CANCELLED');
      final result = parsePublicDocument(request, utf8.decode(bytes));
      reusable = true;
      PublicHttp.mark('page-ready-${request.operation}');
      return result;
    } finally {
      live = false;
      _busy.remove(client);
      if (reusable && !_closed && !request.isCancelled && epoch == _epoch) {
        _idle.remove(key)?.close();
        if (_idle.length >= 8) _idle.remove(_idle.keys.first)?.close();
        _idle[key] = client;
      } else {
        client.close();
      }
    }
  }
}
