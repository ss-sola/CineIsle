import 'package:cineisle_core/cineisle_core.dart';
import 'package:test/test.dart';

const split = '#EXT-X-DISCONTINUITY\n';
const header =
    '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:0\n';
const end = '#EXT-X-ENDLIST\n';
String part(String path, [num seconds = 4]) => '#EXTINF:$seconds,\n$path\n';
String content(int i) =>
    part('program/frame${i.toString().padLeft(5, '0')}.ts?ticket=$i');
String run(int first, int count) =>
    List.generate(count, (i) => content(first + i)).join();

void main() {
  final base = Uri.parse('https://example.org/v/index.m3u8');
  HlsAdEdit? filter(String raw) => filterHlsAds(raw, base);
  final spot = part('../external/000.ts', 6) + part('../external/001.ts', 3);
  final normal = '$header${run(0, 8)}$end';
  final sample = '$header${run(0, 4)}$split$spot$split${run(4, 4)}$end';

  test(
      'isolated seven-part counter restarts then reconnects two consecutive content runs',
      () {
    const lengths = [6, 3, 3, 3, 3, 6, 1.76];
    final breakParts = List.generate(
        lengths.length,
        (i) => part(
            '../spot/ad${i.toString().padLeft(6, '0')}.ts', lengths[i])).join();
    final raw =
        '$header${run(0, 74)}$split$breakParts$split${run(74, 257)}$end';
    final result = filter(raw)!;
    expect(result.removedParts, 7);
    expect(result.removed, const Duration(milliseconds: 25760));
    expect(result.text, '$header${run(0, 331)}$end');
    expect(filter(result.text), isNull);
  });
  test('saved positions align in both directions without double adjustment',
      () {
    final cut = filter(sample)!;
    int mapped(int at, int duration, {bool skip = true}) => cut
        .resumeAt(Duration(seconds: at), Duration(seconds: duration),
            skipAds: skip)
        .inSeconds;
    expect(mapped(0, 41), 0);
    expect(mapped(8, 41), 8);
    expect(mapped(16, 41), 16);
    expect(mapped(20, 41), 16);
    expect(mapped(25, 41), 16);
    expect(mapped(31, 41), 22);
    expect(mapped(22, 32), 22);
    expect(mapped(22, 32, skip: false), 31);
    expect(mapped(31, 41, skip: false), 31);
    expect(mapped(31, 0), 31);
    expect(mapped(31, 70), 31);
    final multiple = filter(
        '$header${run(0, 3)}$split$spot$split${run(3, 3)}$split$spot$split${run(6, 2)}$end')!;
    expect(
        multiple.resumeAt(
            const Duration(seconds: 45), const Duration(seconds: 50),
            skipAds: true),
        const Duration(seconds: 27));
    expect(
        multiple.resumeAt(
            const Duration(seconds: 27), const Duration(seconds: 32),
            skipAds: false),
        const Duration(seconds: 45));
  });

  final opaque = [
    for (final (name, length) in [
      ('aa', 4.0),
      ('bb', 6.0),
      ('cc', 4.0),
      ('dd', 3.568)
    ])
      part('https://aux.example.org/short/$name.ts?sig=first', length),
  ].join();
  String repeated(String a, String b, String c) =>
      '$header${run(0, 12)}$split$a$split${run(12, 12)}$split$b$split${run(24, 12)}$split$c$split$end';

  test(
      'opaque repeats inside two main sections and at the tail require identical paths and durations',
      () {
    final result =
        filter(repeated(opaque, opaque.replaceAll('first', 'second'), opaque))!;
    expect(result.removedParts, 12);
    expect(result.removed, const Duration(milliseconds: 52704));
    expect(result.text, '$header${run(0, 36)}$end');
    expect(
        result.resumeAt(
            const Duration(seconds: 135), const Duration(milliseconds: 196704),
            skipAds: true),
        const Duration(milliseconds: 99864));
  });

  test('one interior copy and matching credits alone are insufficient', () {
    final altered = opaque.replaceFirst('aa.ts', 'other.ts');
    expect(filter(repeated(opaque, altered, opaque)), isNull);
    expect(
        filter(repeated(opaque, opaque.replaceFirst('3.568', '3.570'), opaque)),
        isNull);
  });

  test(
      'repeated main-track files, partial matches and single-resource ranges stay untouched',
      () {
    final same =
        opaque.replaceAll('https://aux.example.org/short/', 'program/');
    expect(filter(repeated(same, same, same)), isNull);
    final one = List.filled(4, part('promo/file.ts')).join();
    expect(filter(repeated(one, one, one)), isNull);
    final unsplit =
        '$header${run(0, 8)}$split${run(8, 4)}$split$opaque$split${run(12, 12)}$split$opaque$split${run(24, 12)}$end';
    final cleaned = filter(unsplit)!;
    expect(split.allMatches(cleaned.text), hasLength(1));
    expect(cleaned.removedParts, 8);
  });

  test('same origin, separate path, different query strings and CRLF', () {
    final r = filter(sample.replaceAll('\n', '\r\n'))!;
    expect(r.text, normal);
    expect(r.removedParts, 2);
    expect(r.removed, const Duration(seconds: 9));
  });
  test('two independent inserts, not overlapping main media', () {
    final result = filter(
        '$header${run(0, 3)}$split$spot$split${run(3, 3)}$split$spot$split${run(6, 2)}$end')!;
    expect(result.removedParts, 4);
    expect(result.text, normal);
  });
  test('explicit paired ad boundaries work even with opaque segment names', () {
    final promo =
        '#EXT-X-CUE-OUT:9\n${part("asset-aa.ts", 6)}#EXT-X-CUE-OUT-CONT:6/9\n${part("asset-ab.ts", 3)}#EXT-X-CUE-IN\n';
    final result = filter('$header${run(0, 4)}$promo${run(4, 4)}$end')!;
    expect(result.text, normal);
    expect(result.removed, const Duration(seconds: 9));
  });
  test(
      'a verified sequence on a distinct domain still requires restarted serial numbers',
      () {
    final different =
        sample.replaceAll('../external/', 'https://other.example.org/mix/');
    expect(filter(different)?.text, normal);
    expect(filter(different.replaceAll('000.ts', '284.ts')), isNull);
  });
  for (final (label, raw) in [
    ('unmarked plain VOD', normal),
    ('unpaired cut', sample.replaceFirst(split, '')),
    (
      'normal discontinuity',
      '$header${run(0, 2)}$split${run(2, 4)}$split${run(6, 2)}$end'
    ),
    (
      'same directory with unrelated numbers',
      sample.replaceAll('../external/', 'program/')
    ),
    ('missing main episode parts', sample.replaceAll(run(4, 4), run(6, 4))),
    ('address changes alone', sample.replaceAll(split, '')),
    (
      'ordinary CDN switch',
      '$header${run(0, 2)}$split${run(2, 4).replaceAll("program/", "cdn/")}$split${run(6, 2)}$end'
    ),
    (
      'single opaque insert without cue',
      sample.replaceAll(spot, part('ad/promo.ts'))
    ),
    (
      'too few anchors',
      sample.replaceFirst(content(0) + content(1) + content(2), '')
    ),
    ('long insert', sample.replaceAll(spot, part('x/0.ts', 91))),
    (
      'broken ad sequence',
      sample.replaceFirst('external/001.ts', 'external/003.ts')
    ),
    (
      'unterminated cue',
      normal.replaceFirst(content(2), '#EXT-X-CUE-OUT:4\n${content(2)}')
    ),
    ('all cue', '$header#EXT-X-CUE-OUT\n$spot#EXT-X-CUE-IN\n$end'),
    ('non-VOD event', sample.replaceFirst(end, '')),
    ('invalid length', sample.replaceFirst('#EXTINF:6,', '#EXTINF:NaN,')),
    ('dangling EXTINF', sample.replaceFirst(end, '#EXTINF:1,\n$end')),
    (
      'generic unpaired ad marker',
      sample.replaceFirst(split, '#EXT-X-CUE-IN\n')
    ),
    (
      'plain HTTP path',
      sample.replaceAll('../external/', 'http://cdn.example.org/')
    ),
    ('missing media data', '#EXTM3U\n$split$split$end'),
    for (final tag in [
      '#EXT-X-KEY:METHOD=AES-128,URI="keys/0"',
      '#EXT-X-MAP:URI="init.mp4"',
      '#EXT-X-BYTERANGE:200@123',
      '#EXT-X-STREAM-INF:BANDWIDTH=1',
      '#EXT-X-START:TIME-OFFSET=-25',
      '#EXT-X-PLAYLIST-TYPE:EVENT',
      '#EXT-X-DATERANGE:ID="unknown"',
      '#EXT-X-PROGRAM-DATE-TIME:2026-12-01T08:00:00Z',
      '#EXT-X-GAP',
    ])
      (tag, sample.replaceFirst(header, '$header$tag\n')),
  ]) {
    test('preserve $label', () {
      expect(filter(raw), isNull);
    });
  }
}
