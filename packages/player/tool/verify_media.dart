// Offline integration test. Run from packages/player with
// dart run tool/verify_media.dart [path/to/ffmpeg]
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/src/media_gateway.dart';

Future<void> main(List<String> args) async {
  final ffmpeg = args.isEmpty ? 'ffmpeg' : args.single;
  final root = await Directory('build').create(recursive: true);
  final work = await root.createTemp('offline_media_');
  final host = SourceManifest(
    id: 'org.example.local',
    name: 'Fixture',
    version: '1.0.0',
    type: 'http',
    baseUrl: Uri.parse('https://api.example.org/'),
  );
  Future<void> run(List<String> params) async {
    final job = await Process.start(
      ffmpeg,
      ['-hide_banner', '-loglevel', 'error', '-nostdin', ...params],
      workingDirectory: work.path,
      mode: ProcessStartMode.normal,
    );
    unawaited(job.stdout.drain<void>());
    unawaited(job.stderr.drain<void>()); // no playback URLs in diagnostics
    final status = await job.exitCode.timeout(
      const Duration(seconds: 20),
      onTimeout: () {
        job.kill();
        return -1;
      },
    );
    if (status != 0) throw StateError('Decoder returned $status');
  }

  final hits = <String>[];
  final server = await MediaGateway.open(
    host,
    fetch: (uri, hosts, range) async {
      final name = uri.pathSegments.single;
      if (!RegExp(r'^(?:sample\.mp4|master\.m3u8|media\.m3u8|media[0-9]+\.ts)$')
          .hasMatch(name)) {
        throw const SourceException('NOT_FOUND');
      }
      hits.add(name);
      final file = File('${work.path}/$name');
      final bytes = await file.readAsBytes();
      final pos = range == null
          ? null
          : int.parse(range.substring(6).split('-').first);
      return MediaResponse(
        uri,
        pos == null ? 200 : 206,
        Stream.value(bytes.sublist(pos ?? 0)),
        length: bytes.length - (pos ?? 0),
        contentRange: pos == null
            ? null
            : 'bytes $pos-${bytes.length - 1}/${bytes.length}',
      );
    },
  );
  try {
    await run([
      '-f',
      'lavfi',
      '-i',
      'color=c=0x143a42:s=160x90:r=12',
      '-t',
      '3',
      '-an',
      '-c:v',
      'libx264',
      '-g',
      '12',
      '-pix_fmt',
      'yuv420p',
      '-movflags',
      '+faststart',
      'sample.mp4',
    ]);
    await run([
      '-i',
      'sample.mp4',
      '-an',
      '-c:v',
      'copy',
      '-hls_time',
      '1',
      '-hls_playlist_type',
      'vod',
      '-hls_list_size',
      '0',
      '-f',
      'hls',
      'media.m3u8',
    ]);
    await File('${work.path}/master.m3u8').writeAsString(
      '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=85000,RESOLUTION=160x90\nmedia.m3u8\n',
      encoding: utf8,
    );
    final local = await verifyLocalMovie(
      File('${work.path}/sample.mp4').absolute.uri,
    );
    final address = Uri.parse('https://media.example.org/');
    for (final format in ['file', 'mp4', 'hls']) {
      final location = format == 'file'
          ? local.toFilePath()
          : server
                .expose(
                  MediaTarget(
                    type: format,
                    url: address.resolve(
                      format == 'hls' ? 'master.m3u8' : 'sample.mp4',
                    ),
                  ),
                )
                .toString();
      final output = File('${work.path}/frame-$format.raw');
      await run([
        '-protocol_whitelist',
        'file,http,tcp,crypto',
        '-i',
        location,
        '-an',
        '-frames:v',
        '1',
        '-pix_fmt',
        'rgb24',
        '-f',
        'rawvideo',
        'frame-$format.raw',
      ]);
      if (await output.length() != 160 * 90 * 3)
        throw StateError('No decoded $format frame');
      stdout.writeln('PASS $format silent 160x90 frame');
    }
    if (!hits.contains('master.m3u8') ||
        !hits.contains('media.m3u8') ||
        !hits.contains('sample.mp4') ||
        !hits.any((v) => v.endsWith('.ts'))) {
      throw StateError('Incomplete test route');
    }
  } finally {
    await server.close();
    // Only regular files from this invocation in a fresh isolated directory.
    await for (final file in work.list(followLinks: false)) {
      if (file is File) await file.delete();
    }
    await work.delete();
  }
}
