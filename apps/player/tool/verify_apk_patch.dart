// Offline producer/consumer check. Never overwrite an original APK.
import 'dart:io';

import 'package:cineisle/src/apk_patch.dart';
import 'package:cineisle/src/release_feed.dart';
import 'package:crypto/crypto.dart';

Future<void> main(List<String> args) async {
  if (args.length != 3) {
    throw ArgumentError('Expected previous.apk update.patch target.apk');
  }
  final base = File(args[0]), patch = File(args[1]), target = File(args[2]);
  final expected = await sha256.bind(target.openRead()).single;
  final temp = await Directory.systemTemp.createTemp('cine-apk-check-');
  try {
    final rebuilt = await applyApkPatch(
      installed: base,
      patch: await patch.copy('${temp.path}/update.patch'),
      target: ReleaseAsset(
        Uri.parse('https://example.org/verified.apk'),
        await target.length(),
        expected.toString(),
      ),
      cancelled: () => false,
    );
    if (await sha256.bind(rebuilt.openRead()).single != expected) {
      throw StateError('Unexpected reconstructed bytes');
    }
    stdout.writeln(
      'Verified ${target.uri.pathSegments.last} (${await rebuilt.length()} bytes)',
    );
  } finally {
    await temp.delete(recursive: true);
  }
}
