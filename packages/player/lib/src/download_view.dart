part of 'media_gateway.dart';

/// Serve an in-progress download through the same loopback and validation
/// path as ordinary playback. Neither playlists nor file paths are passed to
/// the decoder without the gateway's normal parsing and origin checks.
extension _DownloadView on MediaGateway {
  Future<MediaResponse?> _fromDownload(
    DownloadPlayback source,
    Uri entry,
    Uri uri,
    ResourceType type,
    String? header,
    PublicRequestCancellation? token,
  ) async {
    if (type == ResourceType.playlist || type == ResourceType.dash) {
      final stored = await source.playlist(entry, uri);
      if (stored == null) return null;
      return MediaResponse(
        stored.effective ?? uri,
        200,
        stored.stream,
        length: stored.length,
        canReuse: false,
        fromMemory: true,
      );
    }
    if (type != ResourceType.segment && type != ResourceType.mp4) return null;
    final range = header == null ? null : _ByteRange.parse(header);
    if (header != null && range == null) return null;
    bool cancelled() => _closed || token?.cancelled == true;
    final first = await source.read(
      entry,
      uri,
      start: range == null ? 0 : range.start,
      end: range?.end,
      cancelled: cancelled,
    );
    if (first == null) return null;
    final end = min(
      first.total - 1,
      range?.start == null ? first.total - 1 : range?.end ?? first.total - 1,
    );
    final start = first.start;
    if (start > end || first.bytes.length > end - start + 1) return null;

    Stream<List<int>> body() async* {
      var block = first;
      while (!cancelled()) {
        yield block.bytes;
        final cursor = block.start + block.bytes.length;
        if (cursor > end || cancelled()) return;
        final next = await source.read(
          entry,
          uri,
          start: cursor,
          end: end,
          cancelled: cancelled,
        );
        if (cancelled()) return;
        if (next != null &&
            next.start == cursor &&
            next.total == first.total &&
            (first.validator == null || first.validator == next.validator)) {
          block = next;
          continue;
        }
        // Downloads can be paused or removed during playback. Only continue
        // with the exact byte range of the same representation.
        if (!_reportedFallback) {
          _reportedFallback = true;
          _diagnostics?.record(
            RuntimeStage.onlineFallback,
            level: LogLevel.warning,
            bytes: cursor,
          );
        }
        final request = _ByteRange(cursor, end);
        final tail = await _fetch(
          uri,
          type,
          'bytes=$cursor-$end',
          ifRange: first.validator,
          cancellation: token,
          allowDownload: false,
        );
        // A non-range server may return the entire file. Consume a prefix
        // only when both its strong ETag and length still match this stream.
        final whole =
            tail.status == 200 &&
            first.validator != null &&
            tail.etag == first.validator &&
            tail.length == first.total &&
            tail.contentRange == null;
        final partial =
            tail.status == 206 &&
            _checkedPartial(tail, request)?.total == first.total;
        if (cancelled() ||
            !_allowed(tail.url, type) ||
            !whole && !partial ||
            first.validator != null && first.validator != tail.etag ||
            const {'text/html', 'application/json'}.contains(tail.mimeType)) {
          await tail.body.listen(null).cancel();
          if (!cancelled()) throw const SourceException('INVALID_RESPONSE');
          return;
        }
        var skip = whole ? cursor : 0;
        var remaining = end - cursor + 1;
        await for (final bytes in tail.body) {
          if (cancelled()) return;
          if (bytes.length <= skip) {
            skip -= bytes.length;
            continue;
          }
          if (!whole && bytes.length > remaining)
            throw const SourceException('INVALID_RESPONSE');
          final take = min(bytes.length - skip, remaining);
          yield skip == 0 && take == bytes.length
              ? bytes
              : bytes.sublist(skip, skip + take);
          skip = 0;
          remaining -= take;
          if (remaining == 0) return;
        }
        if (remaining != 0) throw const SourceException('UNAVAILABLE');
        return;
      }
    }

    return MediaResponse(
      uri,
      range == null ? 200 : 206,
      body(),
      contentRange: range == null ? null : 'bytes $start-$end/${first.total}',
      length: end - start + 1,
      etag: first.validator,
      canReuse: false,
      fromMemory: true,
    );
  }
}
