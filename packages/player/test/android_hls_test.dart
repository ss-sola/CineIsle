import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_player/src/android_hls.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cineisle/hls');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final requests = <MethodCall>[];
  final local = Uri.parse(
    'http://127.0.0.1:3881/abcdefghijklmnopqrstuvwxyz123456/0.m3u8',
  );
  setUp(() {
    requests.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      requests.add(call);
      if (call.method == 'open') return 11;
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<void> report(
    int id, {
    bool frame = false,
    int width = 1280,
    int sequence = 0,
    int stamp = 1000,
    int? error,
  }) async {
    final packet = channel.codec.encodeMethodCall(
      MethodCall('state', {
        'id': id,
        'frame': frame,
        'width': width,
        'height': 720,
        'pixelRatio': 1.0,
        'position': 1000,
        'buffered': 9400,
        'presentedSequence': sequence,
        'presentedMs': stamp,
        'duration': 31000,
        'playing': true,
        'buffering': false,
        'ended': false,
        'error': error,
      }),
    );
    await messenger.handlePlatformMessage(channel.name, packet, (_) {});
  }

  test('buffered end follows native state and stale frames cannot settle a new jump', () async {
    final player = AndroidHlsBackend();
    final start = player.open(local, Duration.zero, 1);
    await Future<void>.delayed(Duration.zero);
    final id = requests.single.arguments['id'] as int;
    await report(id, frame: true);
    await start;
    expect(player.buffered.inMilliseconds, 9400);
    expect((await player.presentedPosition())?.inMilliseconds, 1000);
    await player.seek(const Duration(seconds: 7));
    expect(player.buffered, Duration.zero);
    await report(id, frame: true, sequence: 0, stamp: 1050);
    expect(await player.presentedPosition(), isNull);
    await report(id, frame: true, sequence: 1, stamp: 7005);
    expect((await player.presentedPosition())?.inMilliseconds, 7005);
    await player.release();
  });

  test('Android cannot take upstream URLs, file paths or a query', () async {
    for (final bad in [
      Uri.parse('https://cdn.example.org/v.m3u8'),
      Uri.parse('file:///tmp/local.mp4'),
      local.replace(query: 'x=1'),
      local.replace(host: 'localhost'),
      local.replace(path: '/fake/token/0.m3u8'),
      local.replace(userInfo: 'user'),
    ]) {
      final player = AndroidHlsBackend();
      await expectLater(
        player.open(bad, Duration.zero, 1),
        throwsA(isA<SourceException>()),
      );
      await player.release();
    }
    expect(requests, isEmpty);
  });
  test('a texture, playing flag, duration and clock are insufficient without a matching rendered frame', () async {
    final a = AndroidHlsBackend(), b = AndroidHlsBackend();
    final openedA = a.open(local, Duration.zero, 1);
    final openedB = b.open(local, const Duration(seconds: 8), 1.5);
    await Future<void>.delayed(Duration.zero);
    final idA = requests.first.arguments['id'] as int;
    final idB = requests.last.arguments['id'] as int;
    expect(requests.last.arguments['position'], 8000);
    await report(idA);
    await report(idB, frame: true, width: 0);
    expect(a.hasVisualFrame, isFalse);
    expect(b.hasVisualFrame, isFalse);
    await report(idA, frame: true);
    await openedA;
    expect(a.hasVisualFrame, isTrue);
    expect(b.hasVisualFrame, isFalse);
    await a.release();
    await report(idA, frame: true);
    expect(b.hasVisualFrame, isFalse);
    await report(idB, frame: true);
    await openedB;
    expect(b.position.inSeconds, 1);
    expect(b.duration.inSeconds, 31);
    await b.activate(volume: .35);
    expect(requests.last.arguments['gain'], .35);
    await b.playback(false);
    await b.seek(const Duration(seconds: 2));
    await b.rate(1.75);
    await b.release();
    await b.release();
    expect(requests.map((e) => e.method), [
      'open',
      'open',
      'release',
      'volume',
      'play',
      'seek',
      'rate',
      'release',
    ]);
  });
  test('error and disposal before presentation never produce a successful first frame', () async {
    for (final fail in [true, false]) {
      final p = AndroidHlsBackend();
      final wait = expectLater(
        p.open(local, Duration.zero, 1),
        throwsA(isA<SourceException>()),
      );
      await Future<void>.delayed(Duration.zero);
      final id = requests.last.arguments['id'] as int;
      if (fail) await report(id, error: 2004);
      if (!fail) await p.release();
      await wait;
      expect(p.hasVisualFrame, isFalse);
      await p.release();
    }
  });
}
