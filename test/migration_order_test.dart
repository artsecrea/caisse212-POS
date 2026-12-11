import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The `if (from < N)` steps of onUpgrade must run in version order. They
/// once ran 27, 43, 67…44, 28…42: step 53 updated `cash_movements` before
/// step 31 had created it, so every till older than v31 failed to upgrade,
/// rolled back, and hung on "loading users".
void main() {
  test('migration steps are in ascending version order', () {
    final src = File('lib/data/database/app_database.dart').readAsStringSync();
    final body = src.substring(src.indexOf('onUpgrade:'));
    final steps = RegExp(r'^        if \(from < (\d+)\) \{', multiLine: true)
        .allMatches(body)
        .map((m) => int.parse(m.group(1)!))
        .toList();
    expect(steps, isNotEmpty);
    expect(steps, [...steps]..sort(), reason: 'steps out of order: $steps');
    expect(steps.toSet().length, steps.length, reason: 'duplicate step');
  });
}
