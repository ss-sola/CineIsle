part of 'media_gateway.dart';

typedef _Slice = ({int start, int size, int micros, int flags});

/// The offline index contains only validated byte counts and timestamps.
/// It has no path or host fields. All requests can access only byte ranges
/// inside the one file selected by the download manager.
final class LocalVod {
  LocalVod._(this._file, this._server, this._slices) {
    _base = Uri.http(
      '127.0.0.1:${_server.port}',
      '/${MediaGateway._randomToken()}/',
    );
    _buildLists();
    _server.listen(_serve, onError: (Object _) {});
  }
  final File _file;
  final HttpServer _server;
  final List<_Slice> _slices;
  late final Uri _base;
  final _lists = <String, List<int>>{};
  final _files = <String, _Slice>{};
  Uri get entry => _base.resolve('0.m3u8');

  static Future<LocalVod?> open(Uri local) async {
    if (!local.isScheme('file') ||
        local.host.isNotEmpty ||
        local.hasQuery ||
        local.hasFragment ||
        !local.path.startsWith('/'))
      _denied();
    final file = File.fromUri(local);
    if (!RegExp(r'^[a-f0-9]{64}\.(mp4|ts|media)$')
        .hasMatch(file.uri.pathSegments.last))
      return null;
    final map = File('${file.path}.ci-index');
    final type = await FileSystemEntity.type(map.path, followLinks: false);
    if (type == FileSystemEntityType.notFound) return null;
    if (type != FileSystemEntityType.file ||
        await map.length() > 2097152 ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await FileSystemEntity.type(file.parent.path, followLinks: false) !=
            FileSystemEntityType.directory)
      _denied();
    final size = await file.length();
    final Object? raw;
    try {
      raw = jsonDecode(await map.readAsString());
    } on FormatException {
      _invalid();
    }
    if (raw is! Map ||
        raw['version'] != 1 ||
        raw['size'] != size ||
        raw.length != 4 ||
        raw['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(raw['sha256'] as String))
      _invalid();
    final layout = raw['layout'];
    if (layout is! List || layout.isEmpty || layout.length > 20000) _invalid();
    final slices = <_Slice>[];
    int offset = 0;
    bool video = false, audio = false, needMedia = false;
    for (final row in layout) {
      if (row is! List || row.length != 3 || !row.every((v) => v is int))
        _invalid();
      final n = row[0] as int, us = row[1] as int, flags = row[2] as int;
      if (n <= 0 ||
          n > 134217728 ||
          n > size - offset ||
          us < 0 ||
          us > 43200000000 ||
          flags < 0 ||
          flags > 7 ||
          ((flags & 1) != 0) != (us == 0))
        _invalid();
      final trackAudio = (flags & 4) != 0;
      if (trackAudio && !audio && (!video || needMedia)) _invalid();
      if (audio && !trackAudio) _invalid();
      audio = trackAudio;
      if (!audio && us > 0) video = true;
      needMedia = us == 0;
      slices.add((start: offset, size: n, micros: us, flags: flags));
      offset += n;
    }
    if (offset != size || !video || needMedia) _invalid();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    try {
      return LocalVod._(file, server, slices);
    } catch (_) {
      await server.close(force: true);
      rethrow;
    }
  }

  void _buildLists() {
    final split = _slices.any((p) => (p.flags & 4) != 0);
    void store(int id, String body) {
      _lists[_base.resolve('$id.m3u8').path] = utf8.encode(body);
    }

    for (final audio in [false, if (split) true]) {
      final track = _slices
          .where((s) => ((s.flags & 4) != 0) == audio)
          .toList();
      final fragmented = track.any((part) => part.micros == 0);
      final longest = track.map((s) => s.micros).reduce(max);
      final out =
          StringBuffer('#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n')
            ..writeln('#EXT-X-TARGETDURATION:${(longest / 1000000).ceil()}')
            ..writeln('#EXT-X-MEDIA-SEQUENCE:0');
      for (final part in track) {
        final suffix = part.micros == 0
            ? 'mp4'
            : fragmented
            ? 'm4s'
            : audio
            ? 'aac'
            : 'ts';
        final target = _base.resolve('${_files.length + 3}.$suffix');
        _files[target.path] = part;
        if (part.flags & 2 != 0) out.writeln('#EXT-X-DISCONTINUITY');
        if (part.micros == 0) {
          out.writeln('#EXT-X-MAP:URI="$target"');
        } else {
          out
            ..writeln('#EXTINF:${(part.micros / 1000000).toStringAsFixed(6)},')
            ..writeln(target);
        }
      }
      out.writeln('#EXT-X-ENDLIST');
      store(split ? (audio ? 2 : 1) : 0, out.toString());
    }
    if (split) {
      store(
        0,
        '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Original",DEFAULT=YES,AUTOSELECT=YES,URI="${_base.resolve("2.m3u8")}"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=4000000,AUDIO="audio"\n${_base.resolve("1.m3u8")}\n',
      );
    }
  }

  Future<void> _serve(HttpRequest req) async {
    final out = req.response;
    unawaited(out.done.then<void>((_) {}, onError: (Object _) {}));
    try {
      final path = req.uri.path;
      if (req.headers.value('host') != _base.authority ||
          req.headers.value('origin') != null ||
          req.uri.hasQuery ||
          !const {'GET', 'HEAD'}.contains(req.method)) {
        out.statusCode = 404;
        return;
      }
      out.headers.set('cache-control', 'no-store');
      final list = _lists[path];
      if (list != null) {
        out.headers.set('content-type', 'application/vnd.apple.mpegurl');
        out.contentLength = list.length;
        if (req.method == 'GET') out.add(list);
        return;
      }
      final part = _files[path];
      if (part == null) {
        out.statusCode = 404;
        return;
      }
      if (await FileSystemEntity.type(_file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await FileSystemEntity.type(_file.parent.path, followLinks: false) !=
              FileSystemEntityType.directory) {
        out.statusCode = 410;
        return;
      }
      final header = req.headers.value('range');
      final range = header == null ? null : _ByteRange.parse(header);
      final start = range == null
          ? 0
          : range.start ?? max(0, part.size - range.end!);
      final end = range?.start == null
          ? part.size - 1
          : min(range?.end ?? part.size - 1, part.size - 1);
      if (header != null && range == null || start > end) {
        out.statusCode = 416;
        out.headers.set('content-range', 'bytes */${part.size}');
        return;
      }
      if (range != null) {
        out.statusCode = 206;
        out.headers.set('content-range', 'bytes $start-$end/${part.size}');
      }
      out.headers.set('accept-ranges', 'bytes');
      out.headers.set(
        'content-type',
        path.endsWith('.ts')
            ? 'video/mp2t'
            : path.endsWith('.aac')
            ? 'audio/aac'
            : 'video/mp4',
      );
      out.contentLength = end - start + 1;
      if (req.method == 'GET')
        await out.addStream(
          _file.openRead(part.start + start, part.start + end + 1),
        );
    } catch (_) {
      try {
        out.statusCode = 500;
      } catch (_) {}
    } finally {
      try {
        await out.close();
      } catch (_) {}
    }
  }

  Future<void> close() async {
    await _server.close(force: true);
  }
}
