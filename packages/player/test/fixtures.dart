import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/src/backend.dart';
import 'package:material_ui/material_ui.dart';

const fixedLine = 'line-a';
final episodes = <Episode>[
  const Episode(id: '367', title: '第 1 集', number: 1),
  const Episode(id: '377', title: '第 2 集', number: 2),
  const Episode(id: '363', title: '第 3 集', number: 3),
  for (var i = 4; i <= 28; i++) Episode(id: 'x$i', title: '第 $i 集', number: i),
];
final sample = VideoDetail(
  id: 'v42',
  title: '本地测试影片',
  lines: [PlayLine(id: fixedLine, name: '原线路', episodes: episodes)],
);
final sourceManifest = SourceManifest(
  id: 'org.example.source',
  name: '本地样本',
  version: '1.0.0',
  type: 'http',
  baseUrl: Uri.parse('https://api.example.org/'),
);
final good = MediaTarget(
  url: Uri.parse('https://media.example.org/file.mp4'),
  type: 'mp4',
);

class FakeSource implements SourceProvider {
  int calls = 0;
  Future<MediaTarget> Function(String)? handler;
  @override
  SourceManifest get manifest => sourceManifest;
  @override
  Future<SearchPage> search(String keyword, {int page = 1}) async =>
      const SearchPage(items: []);
  @override
  Future<VideoDetail> detail(String videoId) async => sample;
  @override
  Future<MediaTarget> play({
    required String videoId,
    required String lineId,
    required String episodeId,
  }) async {
    calls++;
    return await (handler?.call(episodeId) ?? Future.value(good));
  }
}

class TestBackend extends PlaybackBackend {
  final Widget? surface;
  final Future<void> Function(Uri)? start;
  final bool verified;
  TestBackend({this.surface, this.start, this.verified = true});
  int releases = 0, activations = 0;
  Uri? lastLocation;
  double lastRate = 1;
  final levels = <double>[];
  @override
  Future<void> setVolume(double volume) async {
    levels.add(volume);
  }

  bool get discarded => releases > 0;
  @override
  bool get hasVisualFrame => verified;
  @override
  Widget buildSurface() => surface ?? const SizedBox.expand();
  @override
  Future<void> open(Uri location, Duration resume, double rate) async {
    lastLocation = location;
    lastRate = rate;
    position = resume;
    await start?.call(location);
    duration = const Duration(seconds: 90);
    playing = true;
  }

  @override
  Future<void> activate({double volume = 1}) async {
    levels.add(volume);
    activations++;
  }

  @override
  Future<void> playback(bool play) async {
    playing = play;
    notifyListeners();
  }

  @override
  Future<void> seek(Duration value) async {
    position = value;
    completed = false;
    notifyListeners();
  }

  @override
  Future<void> rate(double value) async {
    lastRate = value;
  }

  @override
  Future<void> subtitle(Uri? location, String? label) async {}
  @override
  Future<void> release() async {
    releases++;
    super.dispose();
  }

  void end() {
    position = duration;
    completed = true;
    playing = false;
    notifyListeners();
  }
}
