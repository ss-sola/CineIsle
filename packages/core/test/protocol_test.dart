import 'package:test/test.dart';

import 'protocol_checks.dart' as checks;

void main() {
  for (final entry in checks.protocolChecks.entries) {
    test(entry.key, entry.value);
  }
}
