import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/services/cash_report_sections.dart';

void main() {
  Order order(int id, {String? source, int? waiterId}) => Order(
        id: id,
        code: 'O$id',
        status: 'COMPLETED',
        type: 'DINE_IN',
        priority: 0,
        persons: 1,
        date: DateTime(2026, 12, 10),
        discountPercentage: 0,
        createdAt: DateTime(2026, 12, 10),
        updatedAt: DateTime(2026, 12, 10),
        isSynced: false,
        tagsSynced: true,
        source: source,
        waiterId: waiterId,
      );

  group('by-source band', () {
    test('till, waiter, kiosk, platform: in that order, adding up', () {
      final orders = {
        1: order(1, source: 'POS'),
        2: order(2), // legacy null = the till
        3: order(3, source: 'WAITER'),
        4: order(4, source: 'waiter'),
        5: order(5, source: 'DEALUP'),
      };
      final s = SourceSummary.of(orders, {1: 10, 2: 5, 3: 20, 4: 30, 5: 7});
      expect([for (final r in s.rows) r.key], ['POS', 'WAITER', 'EXTERNAL']);
      expect(s.rows[0].orderCount, 2);
      expect(s.rows[1].amount, 50);
      expect(s.amount, 72);
      expect(s.isEmpty, isFalse);
    });

    test('everything from the till: the band stays off', () {
      expect(SourceSummary.of({1: order(1)}, {1: 10}).isEmpty, isTrue);
    });
  });

  group('by-waiter band', () {
    test('per waiter, biggest first, no-waiter apart, gone waiter as #id', () {
      final orders = {
        1: order(1, waiterId: 7),
        2: order(2, waiterId: 7),
        3: order(3, waiterId: 8),
        4: order(4),
        5: order(5, waiterId: 9),
      };
      final s = WaiterSummary.of(orders, {1: 10, 2: 15, 3: 40, 4: 3, 5: 1},
          {7: 'Omar', 8: 'Lina'});
      expect([for (final r in s.rows) r.name], ['Lina', 'Omar', '#9']);
      expect(s.rows[1].orderCount, 2);
      expect(s.waiterAmount, 66);
      expect((s.noWaiterOrderCount, s.noWaiterAmount), (1, 3.0));
    });

    test('no waiter on any order: the band stays off', () {
      expect(WaiterSummary.of({1: order(1)}, {1: 10}, const {}).isEmpty,
          isTrue);
    });
  });

  group('waiter totals', () {
    late AppDatabase db;
    late OrderRepository repo;
    setUp(() {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      repo = OrderRepository(db);
    });
    tearDown(() => db.close());

    Future<int> seed(String code,
        {int? waiterId = 7,
        String status = 'COMPLETED',
        double price = 100,
        double discountPct = 0,
        double paid = 0,
        bool paidTicketCancelled = false}) async {
      final id = await db.into(db.orders).insert(OrdersCompanion.insert(
            code: code,
            status: Value(status),
            waiterId: Value(waiterId),
            discountPercentage: Value(discountPct),
          ));
      await db.into(db.orderProducts).insert(OrderProductsCompanion.insert(
            orderId: id,
            productId: 1,
            quantity: const Value(1),
            unitaryPrice: price,
          ));
      if (paid > 0) {
        await db.into(db.tickets).insert(TicketsCompanion.insert(
              num: 'T$code',
              orderId: id,
              paymentMethod: 'CASH',
              amount: paid,
              isPaid: const Value(true),
              isCancelled: Value(paidTicketCancelled),
            ));
      }
      return id;
    }

    test('born-COMPLETED orders count; cancelled ones and others\' do not',
        () async {
      await seed('A'); // owed 100
      await seed('B', paid: 100); // settled
      await seed('C', discountPct: 10, paid: 40); // 90 - 40 = 50 owed
      await seed('D', status: 'CANCELED'); // never owed
      await seed('E', paid: 100, paidTicketCancelled: true); // voided: owed
      await seed('F', waiterId: 8); // another waiter

      final all = await repo.waiterTotals(7);
      expect(all.orders, 4);
      expect(all.paid, 140,
          reason: 'what the paid, unvoided tickets add up to (B + C)');
      expect(all.owed, closeTo(250, 0.001));
      expect(all.owedOrders, 3);

      final open = await repo.waiterTotals(7, unpaidOnly: true);
      expect(open.owedOrders, 3);
      expect(open.owed, closeTo(250, 0.001));
    });
  });
}
