// Standalone SDK-only runner. Run via node scripts/qa/parity.mjs.
import 'dart:convert';
import 'dart:io';

import '../../packages/core/lib/cineisle_core.dart';

void check(bool ok, String name) {
  if (!ok) throw StateError('Different contract behavior in $name');
}

Future<void> main() async {
  final raw = await stdin.transform(utf8.decoder).join();
  if (raw.trim().isEmpty) {
    stderr.writeln(
      'Run node scripts/qa/parity.mjs to supply the test vectors.',
    );
    exitCode = 2;
    return;
  }
  final inputs = jsonDecode(raw) as JsonMap;
  final vectors = (inputs['vectors'] as List).cast<JsonMap>();
  final grants = (inputs['grants'] as List).cast<JsonMap>();
  final timestamp = inputs['now'] as int;
  for (final v in vectors) {
    final history = (v['history'] as List).cast<JsonMap>();
    final actual = speedBadge(
      history,
      v['scope'] as JsonMap,
      nowMs: timestamp,
    )?.toJson();
    final expected = v['expected'] as JsonMap?;
    final name = v['name'] as String;
    if (expected == null || actual == null) {
      check(expected == null && actual == null, name);
      continue;
    }
    check(actual.length == expected.length, name);
    for (final entry in expected.entries) {
      check(actual[entry.key] == entry.value, '$name.${entry.key}');
    }
  }
  for (final v in grants) {
    Object result;
    try {
      final source = SourceManifest.fromJson(v['manifest'] as JsonMap);
      final item = MediaTarget.fromJson(
        v['target'] as JsonMap,
        manifest: source,
      );
      result = item.canDownload(source);
      check(!item.toString().contains('synthetic'), 'redacted item');
    } on SourceException catch (error) {
      check(!error.toString().contains('synthetic'), 'redacted error');
      result = error.code;
    }
    check(result == v['expected'], v['name'] as String);
  }
  stdout.writeln(
    'PASS Dart/JS parity: ${vectors.length} speed + ${grants.length} grant vectors',
  );
}
