import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/services/notification_outbox.dart';
import 'package:caisse212/services/z_clock_close.dart';

/// The clock close against a real (in-memory) database: which Z it closes,
/// what it leaves alone, and the paper it queues for the next sign-in.
void main() {
  late AppDatabase db;
  late SharedPreferences prefs;

  Future<int> seedZ(DateTime startedAt, {bool unpaidOrder = false}) async {
    final zId = await db.into(db.zs).insert(ZsCompanion.insert(
          code: 'Z-TEST',
          createdBy: 1,
          startedAt: Value(startedAt),
          status: const Value('open'),
          zDay: Value(
              '${startedAt.year}-${startedAt.month.toString().padLeft(2, '0')}-${startedAt.day.toString().padLeft(2, '0')}'),
          zSeq: const Value(1),
          openMode: const Value('AUTO'),
        ));
    final sId = await db.into(db.cashSessions).insert(
        CashSessionsCompanion.insert(
          code: 'S1',
          cashierId: 1,
          moneyAtStart: 0,
          status: const Value('active'),
          startedAt: Value(startedAt),
          zId: Value(zId),
        ));
    if (unpaidOrder) {
      final oId = await db.into(db.orders).insert(OrdersCompanion.insert(
            code: 'ORD1',
            sessionId: Value(sId),
            isSynced: const Value(false),
          ));
      await db.into(db.orderProducts).insert(OrderProductsCompanion.insert(
            orderId: oId,
            productId: 1,
            quantity: const Value(1),
            unitaryPrice: 30,
          ));
    }
    return zId;
  }

  Future<ZClockCloseOutcome?> run(WidgetTester t,
      {required Map<String, Object> settings}) async {
    for (final e in settings.entries) {
      final v = e.value;
      if (v is bool) await prefs.setBool(e.key, v);
      if (v is String) await prefs.setString(e.key, v);
    }
    late WidgetRef captured;
    await t.pumpWidget(ProviderScope(
      overrides: [
        databaseProvider.overrideWithValue(db),
        sharedPreferencesProvider.overrideWithValue(prefs),
        notificationOutboxProvider.overrideWithValue(NotificationOutbox.withSender(
            db,
            ({required type, required params, refId, required clientRequestId}) async {})),
      ],
      child: Consumer(builder: (_, ref, __) {
        captured = ref;
        return const SizedBox();
      }),
    ));
    return t.runAsync<ZClockCloseOutcome?>(
        () => runZClockClose(captured, atLogin: true));
  }

  Future<Z> z(int id) =>
      (db.select(db.zs)..where((r) => r.id.equals(id))).getSingle();

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });
  tearDown(() => db.close());

  final yesterdayEvening = DateTime.now()
      .subtract(const Duration(days: 1))
      .copyWith(hour: 18, minute: 0);

  testWidgets('off by default: an old Z stays open', (t) async {
    final id = await t.runAsync(() => seedZ(yesterdayEvening));
    expect(await run(t, settings: {}), isNull);
    expect((await t.runAsync(() => z(id!)))!.status, 'open');
  });

  testWidgets('on: a Z from last evening closes AUTO and queues its print',
      (t) async {
    final id = (await t.runAsync(() => seedZ(yesterdayEvening)))!;
    // A close time that has always passed since yesterday 18:00.
    final outcome = await run(t, settings: {
      'z_clock_close_enabled': true,
      'z_clock_close_time': '00:00',
    });
    expect(outcome, ZClockCloseOutcome.closed);
    final closed = (await t.runAsync(() => z(id)))!;
    expect(closed.status, 'closed');
    expect(closed.closeMode, 'AUTO');
    final session = (await t.runAsync(
        () => (db.select(db.cashSessions)).getSingle()))!;
    expect(session.status, isNot('active'), reason: 'its session ended with it');
    expect(prefs.getStringList(kZClockPendingPrintKey), ['$id']);
  });

  testWidgets('print at login off: nothing queued', (t) async {
    await t.runAsync(() => seedZ(yesterdayEvening));
    await run(t, settings: {
      'z_clock_close_enabled': true,
      'z_clock_close_time': '00:00',
      'z_clock_close_print_at_login': false,
    });
    expect(prefs.getStringList(kZClockPendingPrintKey), isNull);
  });

  testWidgets('a Z opened a minute ago is not due', (t) async {
    final id = (await t.runAsync(() => seedZ(
        DateTime.now().subtract(const Duration(minutes: 1)))))!;
    final outcome = await run(t, settings: {
      'z_clock_close_enabled': true,
      'z_clock_close_time': '00:00',
    });
    expect(outcome, isNull);
    expect((await t.runAsync(() => z(id)))!.status, 'open');
  });

  testWidgets('unpaid orders + closing with unpaid not allowed: stays open',
      (t) async {
    final id =
        (await t.runAsync(() => seedZ(yesterdayEvening, unpaidOrder: true)))!;
    final outcome = await run(t, settings: {
      'z_clock_close_enabled': true,
      'z_clock_close_time': '00:00',
      'allow_z_close_with_unpaid': false,
    });
    expect(outcome, ZClockCloseOutcome.unpaidBlocked);
    expect((await t.runAsync(() => z(id)))!.status, 'open');
  });
}
