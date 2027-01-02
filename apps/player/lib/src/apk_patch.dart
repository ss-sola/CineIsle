import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'release_feed.dart';

/// CINEAPK1 contains only byte ranges, never paths or executable commands.
/// A verified patch is still not installable: the rebuilt file must match
/// the full release SHA-256 and pass the normal Android signer/version checks.
Future<File> applyApkPatch({
  required File installed,
  required File patch,
  required ReleaseAsset target,
  required bool Function() cancelled,
}) async {
  const invalid = UpdateFailure('增量包与当前安装版本不匹配。');
  const limit = 512 * 1024 * 1024;
  void check() {
    if (cancelled()) throw const UpdateFailure('下载已取消。');
  }

  check();
  final baseBytes = await installed.length();
  if (baseBytes <= 0 ||
      baseBytes > limit ||
      target.bytes <= 0 ||
      target.bytes > limit) {
    throw invalid;
  }
  final delta = await patch.open();
  try {
    // Magic, base digest, target digest, then a big-endian uint32 count.
    final header = await delta.read(76);
    if (header.length != 76 ||
        ascii.decode(header.sublist(0, 8)) != 'CINEAPK1' ||
        Digest(header.sublist(40, 72)).toString() != target.digest) {
      throw invalid;
    }
    final count = ByteData.sublistView(header).getUint32(72);
    if (count == 0 || count > 16384) throw invalid;
    final table = ByteData.sublistView(await delta.read(count * 12));
    if (table.lengthInBytes != count * 12) throw invalid;
    var cursor = 0;
    var expected = 76 + table.lengthInBytes + target.bytes;
    final regions = <({int gap, int source, int length})>[];
    for (var i = 0; i < table.lengthInBytes; i += 12) {
      final dest = table.getUint32(i);
      final source = table.getUint32(i + 4);
      final length = table.getUint32(i + 8);
      if (length < 4096 ||
          dest < cursor ||
          dest + length > target.bytes ||
          source + length > baseBytes) {
        throw invalid;
      }
      regions.add((gap: dest - cursor, source: source, length: length));
      cursor = dest + length;
      expected -= length;
    }
    if (expected != await delta.length()) throw invalid;
    final baseDigest = await sha256
        .bind(
          installed.openRead().map((chunk) {
            check();
            return chunk;
          }),
        )
        .single;
    if (baseDigest != Digest(header.sublist(8, 40))) throw invalid;

    Stream<List<int>> read(RandomAccessFile input, int length) async* {
      while (length > 0) {
        check();
        final chunk = await input.read(length.clamp(1, 128 * 1024));
        if (chunk.isEmpty) throw invalid;
        length -= chunk.length;
        yield chunk;
      }
    }

    Stream<List<int>> rebuild() async* {
      final base = await installed.open();
      try {
        for (final region in regions) {
          yield* read(delta, region.gap);
          await base.setPosition(region.source);
          yield* read(base, region.length);
        }
        yield* read(delta, target.bytes - cursor);
      } finally {
        await base.close();
      }
    }

    return await saveVerified(rebuild(), target, patch.parent, (_) => check());
  } finally {
    await delta.close();
  }
}
