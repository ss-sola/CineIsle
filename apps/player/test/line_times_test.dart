import 'dart:convert';

import 'package:cineisle/src/line_times.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:flutter_test/flutter_test.dart';

SourceManifest source({String version = '1.0.0', String name = 'plugin'}) =>
    SourceManifest(
      id: 'org.example.$name',
      name: 'Plugin',
      type: 'http',
      version: version,
      baseUrl: Uri.parse('https://api.example.org/'),
    );
const primary = PlayLine(
  id: '1',
  name: '甲',
  episodes: [
    Episode(id: '1', number: 1, title: '第1集'),
    Episode(id: '2', number: 2, title: '第2集'),
  ],
);
const backup = PlayLine(
  id: '2',
  name: '乙',
  episodes: [
    Episode(id: '1', title: 'OAD'),
    Episode(id: '2', number: 1, title: '第01集'),
    Episode(id: '3', number: 2, title: '第02集'),
  ],
);
const detail = VideoDetail(
  id: 'show',
  title: '不记录的片名',
  lines: [primary, backup],
);
void main() {
  final a = (line: primary, episode: primary.episodes.first);
  final b = (line: backup, episode: backup.episodes[1]);
  final next = (line: primary, episode: primary.episodes[1]);
  const network = 'wifi+local-proxy';
  var now = DateTime.utc(2026, 12, 27);
  LineTimes build() => LineTimes(now: () => now);
  test('only the same source, version, network, video and episode group see a reading', () {
    final saved = build()..record(source(), network, detail, b, 1456);
    final encoded = jsonEncode(saved.snapshot());
    expect(encoded, isNot(contains('https')));
    expect(encoded, isNot(contains(detail.title)));
    final loaded = build()..load(jsonDecode(encoded));
    expect(
      loaded.values(source(), network, detail, a)['2']!.duration,
      '1.456 秒',
    );
    expect(
      loaded.values(source(), network, detail, next)['2']!.sameEpisode,
      false,
    );
    expect(
      loaded.values(source(), network, detail, (
        line: backup,
        episode: backup.episodes.first,
      )),
      isEmpty,
    );
    expect(
      loaded.values(source(version: '1.0.1'), network, detail, a),
      isEmpty,
    );
    expect(loaded.values(source(name: 'other'), network, detail, a), isEmpty);
    expect(loaded.values(source(), 'wifi', detail, a), isEmpty);
    expect(
      loaded.values(
        source(),
        network,
        const VideoDetail(
          id: 'other',
          title: '不记录的片名',
          lines: [primary, backup],
        ),
        a,
      ),
      isEmpty,
    );
    loaded.forget(source().id);
    expect(loaded.values(source(), network, detail, a), isEmpty);
  });
  test('discard only the stale line when real playback later fails', () {
    final store = build()
      ..record(source(), network, detail, a, 900)
      ..record(source(), network, detail, b, 1234);
    expect(store.invalidate(source(), 'mobile', detail, a), isFalse);
    expect(store.invalidate(source(), network, detail, a), true);
    expect(store.invalidate(source(), network, detail, a), isFalse);
    expect(
      fastestLine(detail, a, store.values(source(), network, detail, a)),
      b,
    );
  });
  test(
    'failed retest immediately invalidates an old winner and successes expire',
    () {
      final store = build()
        ..record(source(), network, detail, b, 610)
        ..record(source(), network, detail, a, 15100);
      expect(
        fastestLine(detail, a, store.values(source(), network, detail, a)),
        b,
      );
      store.record(source(), network, detail, b, null);
      expect(
        fastestLine(detail, a, store.values(source(), network, detail, a)),
        a,
      );
      now = now.add(const Duration(minutes: 10));
      expect(
        store.values(source(), network, detail, a).containsKey('2'),
        false,
      );
      now = now.add(const Duration(hours: 24));
      expect(store.values(source(), network, detail, a), isEmpty);
    },
  );
  test('rejects malformed records, and unknown network never persists', () {
    final store = build()..record(source(), 'unknown', detail, b, 15001);
    expect(store.snapshot(), isEmpty);
    expect(
      store.values(source(), 'unknown', detail, a)['2']!.duration,
      '15.001 秒',
    );
    store.load([
      {},
      'bad',
      null,
      {'frame': 'https://should-not-be-stored.example'},
    ]);
    expect(store.snapshot(), isEmpty);
  });
}
