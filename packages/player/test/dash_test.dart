import 'dart:convert';
import 'dart:io';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/src/media_gateway.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fixtures.dart';

const example = r'''<?xml version="1.0"?>
<MPD xmlns="urn:mpeg:dash:schema:mpd:2011" type="static" mediaPresentationDuration="PT12.2S">
 <Period>
  <AdaptationSet mimeType="video/mp4">
   <SegmentTemplate duration="5000" timescale="1000" startNumber="1" initialization="$RepresentationID$/init.mp4" media="$RepresentationID$/seg-$Number$.m4s"/>
   <Representation id="video/2" bandwidth="2000000" codecs="avc1.64001E"/>
   <Representation id="video/1" bandwidth="600000" codecs="avc1.64001E"/>
  </AdaptationSet>
  <AdaptationSet mimeType="audio/mp4">
   <SegmentTemplate duration="5000" timescale="1000" startNumber="1" initialization="$RepresentationID$/init.mp4" media="$RepresentationID$/seg-$Number$.m4s"/>
   <Representation id="audio/en/mp4a" bandwidth="130000" codecs="mp4a.40.2"/>
  </AdaptationSet>
 </Period>
</MPD>''';
final origin = Uri.parse('https://media.example.org/stream/film/master.mpd');
void main() {
  test('fixed DASH registers local fragments, selects lower bitrate and trims last segment', () {
    final resource = <Resource>[], lists = <String>[];
    final master = rewriteStaticDash(
      example,
      origin,
      (r) {
        resource.add(r);
        return Uri.parse('http://127.0.0.1:123/part${resource.length}');
      },
      (s) {
        lists.add(s);
        return Uri.parse('http://127.0.0.1:123/list${lists.length}');
      },
    );
    expect(master, contains('BANDWIDTH=730000'));
    expect(master, contains('AUDIO="main"'));
    expect(resource, hasLength(8));
    expect(resource.first.uri.path, '/stream/film/video/1/init.mp4');
    expect(resource[3].uri.path, '/stream/film/video/1/seg-3.m4s');
    expect(resource.last.uri.path, '/stream/film/audio/en/mp4a/seg-3.m4s');
    for (final list in lists) {
      expect(list, contains('#EXTINF:2.200000,'));
      expect(list, contains('#EXT-X-MAP:'));
      expect(list, endsWith('#EXT-X-ENDLIST\n'));
      expect(list, isNot(contains('media.example.org')));
    }
  });
  test(
    'reject untrusted MPD features rather than passing them to the player',
    () {
      for (final xml in [
        '<!DOCTYPE mpd SYSTEM "file:///x">$example',
        example.replaceFirst('static', 'dynamic'),
        example.replaceFirst(
          '<Period>',
          '<Period><BaseURL>https://unknown.invalid/</BaseURL>',
        ),
        example.replaceFirst('<Period>', '<Period><ContentProtection/>'),
        example.replaceFirst('<Period>', '<Period xlink:href="file:///no">'),
        example.replaceFirst('PT12.2S', 'PT9999999S'),
        example.replaceFirst('video/1', '../private'),
        example.replaceFirst('duration="5000"', 'duration="0"'),
        example.replaceFirst(
          'id="video/1"',
          'id="https://elsewhere.example/x"',
        ),
        example.replaceFirst(
          r'$RepresentationID$/seg-$Number$.m4s',
          'https://remote.example.org/1.m4s',
        ),
        example.replaceFirst(
          '.m4s"/>',
          '.m4s"><SegmentTimeline/></SegmentTemplate>',
        ),
      ]) {
        expect(xml, isNot(example), reason: 'test must mutate the MPD');
        expect(
          () => rewriteStaticDash(xml, origin, (r) => r.uri, (_) => origin),
          throwsA(isA<SourceException>()),
        );
      }
    },
  );
  test('gateway exposes generated HLS and never fetches a local child as an external URL', () async {
    final upstream = <Uri>[];
    final gateway = await MediaGateway.open(
      sourceManifest,
      fetch: (uri, hosts, range) async {
        upstream.add(uri);
        return MediaResponse(uri, 200, Stream.value(utf8.encode(example)));
      },
    );
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() async {
      client.close(force: true);
      await gateway.close();
    });
    Future<String> read(Uri u) async => utf8.decode(
      await (await (await client.getUrl(
        u,
      )).close()).fold<List<int>>([], (a, b) => a..addAll(b)),
    );
    final local = gateway.expose(MediaTarget(url: origin, type: 'dash'));
    expect(local.path, endsWith('.m3u8'));
    final master = await read(local);
    final playlist = Uri.parse(master.trim().split('\n').last);
    expect(playlist.origin, local.origin);
    expect(await read(playlist), contains('#EXT-X-ENDLIST'));
    expect(await read(local), master);
    expect(upstream, [origin]);
  });
}
