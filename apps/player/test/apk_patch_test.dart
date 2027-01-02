import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cineisle/src/apk_patch.dart';
import 'package:cineisle/src/release_feed.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late File base, patch;
  final first = List.filled(4096, 31);
  final second = List.filled(4096, 44);
  final source = [...first, 0, ...second];
  final target = [1, 2, ...second, 3, ...first, 4, 5];
  final asset = ReleaseAsset(
    Uri.parse('https://example.org/new.apk'),
    target.length,
    sha256.convert(target).toString(),
  );

  Uint8List validPatch() {
    final table = ByteData(28)
      ..setUint32(0, 2)
      ..setUint32(4, 2)
      ..setUint32(8, 4097)
      ..setUint32(12, 4096)
      ..setUint32(16, 4099)
      ..setUint32(20, 0)
      ..setUint32(24, 4096);
    return Uint8List.fromList([
      ...ascii.encode('CINEAPK1'),
      ...sha256.convert(source).bytes,
      ...sha256.convert(target).bytes,
      ...table.buffer.asUint8List(),
      1,
      2,
      3,
      4,
      5,
    ]);
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cine-apk-patch-');
    base = await File('${root.path}/base.apk').writeAsBytes(source);
    patch = await File('${root.path}/new.patch').writeAsBytes(validPatch());
  });
  tearDown(() async => root.delete(recursive: true));

  Future<File> rebuild({bool Function()? cancelled}) => applyApkPatch(
    installed: base,
    patch: patch,
    target: asset,
    cancelled: cancelled ?? () => false,
  );

  test('reconstructs literal gaps and reordered APK regions without changing the base', () async {
    final rebuilt = await rebuild();
    expect(await rebuilt.readAsBytes(), target);
    expect(await base.readAsBytes(), source);
    expect(rebuilt.uri.pathSegments.last, 'new.apk');
  });

  test('rejects invalid header, source, target, bounds, overlaps and literal payload', () async {
    for (final bytes in [
      validPatch().sublist(0, 70),
      validPatch()..[0] = 0,
      validPatch()..[8] ^= 1,
      validPatch()..[40] ^= 1,
      validPatch()..[72] = 255,
      validPatch()..[80] = 255,
      validPatch()..[84] = 255,
      validPatch()..[90] = 0,
      validPatch()..[100] ^= 1,
      validPatch().sublist(0, 103),
      [...validPatch(), 0],
    ]) {
      await patch.writeAsBytes(bytes);
      await expectLater(rebuild(), throwsA(isA<UpdateFailure>()));
      expect(root.listSync(), hasLength(2));
    }
    await patch.writeAsBytes(validPatch());
    await base.writeAsBytes([...source, 1]);
    await expectLater(rebuild(), throwsA(isA<UpdateFailure>()));
    expect(root.listSync(), hasLength(2));
  });

  test('cancellation during reconstruction removes partial output', () async {
    var polls = 0;
    await expectLater(
      rebuild(cancelled: () => ++polls >= 5),
      throwsA(isA<UpdateFailure>()),
    );
    expect(root.listSync(), hasLength(2));
  });
}
