import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/domain/models/app_settings.dart';
import 'package:caisse212/services/z_rules.dart';

void main() {
  bool due(DateTime opened, DateTime now, [String? at = '05:00']) =>
      zClockCloseDue(now: now, zStartedAt: opened, hhmm: at);

  test('Z opened in the evening closes at 05:00 the next morning', () {
    final opened = DateTime(2026, 12, 23, 18, 0);
    expect(due(opened, DateTime(2026, 12, 24, 4, 59)), isFalse);
    expect(due(opened, DateTime(2026, 12, 24, 5, 0)), isTrue);
    expect(due(opened, DateTime(2026, 12, 24, 9, 30)), isTrue,
        reason: 'a till switched off at 05:00 catches up later');
  });

  test('Z opened after the close time is not closed on the spot', () {
    final opened = DateTime(2026, 12, 24, 5, 30);
    expect(due(opened, DateTime(2026, 12, 24, 5, 31)), isFalse);
    expect(due(opened, DateTime(2026, 12, 24, 23, 59)), isFalse);
    expect(due(opened, DateTime(2026, 12, 25, 5, 0)), isTrue);
  });

  test('Z opened exactly at the close time waits a full day', () {
    final opened = DateTime(2026, 12, 24, 5, 0);
    expect(due(opened, DateTime(2026, 12, 24, 5, 1)), isFalse);
    expect(due(opened, DateTime(2026, 12, 25, 5, 0)), isTrue);
  });

  test('Z opened just after midnight closes the same morning', () {
    final opened = DateTime(2026, 12, 24, 0, 30);
    expect(due(opened, DateTime(2026, 12, 24, 5, 0)), isTrue);
  });

  test('missing or malformed time never closes', () {
    final opened = DateTime(2026, 12, 20);
    final now = DateTime(2026, 12, 24);
    expect(due(opened, now, null), isFalse);
    expect(due(opened, now, 'later'), isFalse);
  });

  test('off by default, 05:00 and print-at-login as defaults', () {
    const s = AppSettings();
    expect(s.zClockCloseEnabled, isFalse);
    expect(s.zClockCloseTime, '05:00');
    expect(s.zClockClosePrintAtLogin, isTrue);
    final back = AppSettings.fromJson(
        s.copyWith(zClockCloseEnabled: true, zClockCloseTime: '04:30').toJson());
    expect(back.zClockCloseEnabled, isTrue);
    expect(back.zClockCloseTime, '04:30');
  });
}
