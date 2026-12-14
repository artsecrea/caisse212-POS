import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/a_suivre.dart';
import 'package:caisse212/domain/models/app_settings.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/domain/models/socket_models.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/providers/settings_provider.dart';
import 'package:caisse212/services/printing_service.dart';

/// "À suivre": a line rung up now that the kitchen starts only on a Suite,
/// the alternative to courses (E/P/D). A Réclame chases what the kitchen
/// already has.

OrderItem _line(
  int id, {
  bool toFollow = false,
  DateTime? released,
  int? ticketId,
  String state = 'PENDING',
  bool saved = true,
}) =>
    OrderItem(
      id: saved ? id : null,
      productId: id,
      productName: 'Plat$id',
      finalPrice: 10,
      toFollow: toFollow,
      followReleasedAt: released,
      ticketId: ticketId,
      state: state,
    );

const _flagged = AppSettings(aSuivreEnabled: true);
const _hold = AppSettings(aSuivreEnabled: true, aSuivreHoldUntilSuite: true);
const _off = AppSettings();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('which lines wait', () {
    test('a marked, unreleased, unpaid line waits', () {
      expect(_line(1, toFollow: true).awaitingSuite, isTrue);
      expect(_line(1, toFollow: true, released: DateTime(2026)).awaitingSuite,
          isFalse);
      expect(_line(1, toFollow: true, ticketId: 9).awaitingSuite, isFalse,
          reason: 'a paid line is settled, it never waits');
      expect(_line(1).awaitingSuite, isFalse);
    });

    test('with the mode off nothing waits, even a marked line', () {
      expect(waitsForSuite(_line(1, toFollow: true), _off), isFalse);
      expect(waitsForSuite(_line(1, toFollow: true), _flagged), isTrue);
    });
  });

  group('a normal kitchen send', () {
    final items = [_line(1), _line(2, toFollow: true)];

    test('flagged mode sends everything', () {
      expect(kitchenSendLines(items, _flagged).map((i) => i.id), [1, 2]);
    });

    test('hold mode keeps the waiting line back', () {
      expect(kitchenSendLines(items, _hold).map((i) => i.id), [1]);
    });

    test('a released line goes like any other in hold mode', () {
      final released = [_line(2, toFollow: true, released: DateTime(2026))];
      expect(kitchenSendLines(released, _hold), hasLength(1));
    });
  });

  group('a Réclame chases', () {
    test('saved lines still being made, never waiting or finished ones', () {
      final items = [
        _line(1),
        _line(2, state: 'PREPARING'),
        _line(3, state: 'READY'),
        _line(4, state: 'COMPLETED'),
        _line(5, toFollow: true),
        _line(6, saved: false),
        _line(7, toFollow: true, released: DateTime(2026)),
      ];
      expect(reclameLines(items, _flagged).map((i) => i.productId),
          [1, 2, 7]);
    });
  });

  group('settings', () {
    late ProviderContainer c;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      c = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    });
    tearDown(() => c.dispose());

    test('courses and à suivre are never on together', () async {
      final n = c.read(settingsProvider.notifier);
      await n.setCoursesEnabled(true);
      await n.setASuivreEnabled(true);
      expect(c.read(settingsProvider).aSuivreEnabled, isTrue);
      expect(c.read(settingsProvider).coursesEnabled, isFalse);
      await n.setCoursesEnabled(true);
      expect(c.read(settingsProvider).coursesEnabled, isTrue);
      expect(c.read(settingsProvider).aSuivreEnabled, isFalse);
    });

    test('turning one off leaves the other alone', () async {
      final n = c.read(settingsProvider.notifier);
      await n.setASuivreEnabled(true);
      await n.setCoursesEnabled(false);
      expect(c.read(settingsProvider).aSuivreEnabled, isTrue);
    });

    test('Suite and Réclame are in the default button order', () {
      final order = c.read(settingsProvider).buttonOrder;
      expect(order, containsAllInOrder(['suite', 'reclame', 'pay']));
    });
  });

  group('the KDS feed', () {
    test('toFollow and reclaimedAt ride the JSON only when set', () {
      final line = SocketOrderProductModel(
        id: 1,
        productId: 1,
        productName: 'x',
        quantity: 1,
        unitaryPrice: 1,
        state: 'PENDING',
        components: const [],
      );
      expect(line.toJson().containsKey('toFollow'), isFalse);
      final flagged = SocketOrderProductModel.fromJson(
          {...line.toJson(), 'toFollow': true});
      expect(flagged.toFollow, isTrue);
      expect(flagged.toJson()['toFollow'], isTrue);
    });
  });

  group('the repository', () {
    late AppDatabase db;
    late ProviderContainer c;
    late OrderRepository repo;
    late int orderId;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        databaseProvider.overrideWithValue(db),
      ]);
      repo = c.read(orderRepositoryProvider);
      orderId = await db.into(db.orders).insert(OrdersCompanion.insert(
          code: 'T-1', type: const Value('DINE_IN')));
      Future<void> line(int productId,
              {bool toFollow = false, int? ticketId}) =>
          db.into(db.orderProducts).insert(OrderProductsCompanion.insert(
                orderId: orderId,
                productId: productId,
                unitaryPrice: 10,
                toFollow: Value(toFollow),
                ticketId: Value(ticketId),
                kitchenAt: Value(DateTime(2026, 1, 1, 12)),
              ));
      // A reload only names lines whose product is in the catalogue.
      for (final id in [1, 2, 3]) {
        await db.into(db.products).insert(ProductsCompanion.insert(
            id: Value(id), name: 'Plat$id', price: 10, finalPrice: 10));
      }
      await line(1);
      await line(2, toFollow: true);
      await line(3, toFollow: true, ticketId: 5);
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    test('a Suite releases the waiting lines once, and restarts their clock',
        () async {
      final ids = await repo.releaseFollowLines(orderId);
      expect(ids, hasLength(1), reason: 'the paid à-suivre line never waits');
      final row = await (db.select(db.orderProducts)
            ..where((t) => t.id.equals(ids.single)))
          .getSingle();
      expect(row.productId, 2);
      expect(row.followReleasedAt, isNotNull);
      expect(row.kitchenAt!.isAfter(DateTime(2026, 1, 1, 12)), isTrue);
      expect(await repo.releaseFollowLines(orderId), isEmpty,
          reason: 'a second Suite has nothing left to release');
    });

    test('a Suite is logged so the kitchen screens refetch the order',
        () async {
      await repo.releaseFollowLines(orderId);
      final logs = await (db.select(db.orderLogs)
            ..where((l) => l.orderId.equals(orderId)))
          .get();
      expect(logs.where((l) => l.action == 'UPDATED'), isNotEmpty);
    });

    test('a Réclame stamps the order', () async {
      await repo.markReclaimed(orderId);
      final order = await (db.select(db.orders)
            ..where((o) => o.id.equals(orderId)))
          .getSingle();
      expect(order.reclaimedAt, isNotNull);
    });

    test('a reload carries the mark and the release through', () async {
      await repo.releaseFollowLines(orderId);
      final loaded = await repo.getOrderById(orderId);
      final byProduct = {for (final i in loaded!.items) i.productId: i};
      expect(byProduct[2]!.toFollow, isTrue);
      expect(byProduct[2]!.followReleasedAt, isNotNull);
      expect(byProduct[1]!.toFollow, isFalse);
    });
  });

  group('the cart', () {
    test('an à-suivre line never merges into a send-now one', () {
      final n = OrderNotifier();
      n.addItem(_line(1, saved: false));
      n.addItem(_line(1, saved: false, toFollow: true));
      expect(n.state.items, hasLength(2));
      n.addItem(_line(1, saved: false, toFollow: true));
      expect(n.state.items, hasLength(2));
      expect(n.state.items[1].quantity, 2);
    });

    test('a Suite marks the open cart without touching other lines', () {
      final n = OrderNotifier();
      n.loadOrder(CurrentOrder(orderId: 1, items: [
        _line(1, toFollow: true),
        _line(2, toFollow: true),
      ]));
      n.markFollowReleased({1}, DateTime(2026));
      expect(n.state.items[0].awaitingSuite, isFalse);
      expect(n.state.items[1].awaitingSuite, isTrue);
    });
  });

  group('the kitchen ticket', () {
    late AppDatabase db;
    late PrintingService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service = PrintingService();
      await service.saveConfig(
          await SharedPreferences.getInstance(), const PrinterConfig());
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });
    tearDown(() async {
      service.settingsForTesting = null;
      await db.close();
    });

    Future<String> ticket(List<OrderItem> items,
        {KdsPrintPurpose purpose = KdsPrintPurpose.send}) async {
      final bytes = await service.kdsTicketBytesForTesting(
        order: CurrentOrder(orderCode: 'T-1', items: items),
        items: items,
        generator: Generator(PaperSize.mm80, await CapabilityProfile.load()),
        database: db,
        purpose: purpose,
      );
      return String.fromCharCodes(bytes);
    }

    test('flagged mode prints waiting lines under their own heading, last',
        () async {
      service.settingsForTesting = _flagged;
      final text =
          await ticket([_line(2, toFollow: true), _line(1)]);
      // English till in tests: the heading reads "TO FOLLOW".
      final heading = text.indexOf('TO FOLLOW');
      expect(heading, greaterThan(0));
      expect(text.indexOf('Plat1'), lessThan(heading),
          reason: 'what to start now comes first');
      expect(text.indexOf('Plat2'), greaterThan(heading));
    });

    test('no heading when nothing waits, or with the mode off', () async {
      service.settingsForTesting = _flagged;
      expect(await ticket([_line(1)]), isNot(contains('TO FOLLOW')));
      service.settingsForTesting = _off;
      expect(await ticket([_line(1), _line(2, toFollow: true)]),
          isNot(contains('TO FOLLOW')));
    });

    test('Suite and Réclame tickets carry their banner', () async {
      service.settingsForTesting = _flagged;
      expect(await ticket([_line(2)], purpose: KdsPrintPurpose.suite),
          contains('SUITE - START NOW'));
      expect(await ticket([_line(2)], purpose: KdsPrintPurpose.reclame),
          contains('CHASE - TABLE WAITING'));
    });

    test('only a send and a Suite count as the kitchen having the lines', () {
      expect(KdsPrintPurpose.send.marksSent, isTrue);
      expect(KdsPrintPurpose.suite.marksSent, isTrue);
      expect(KdsPrintPurpose.reclame.marksSent, isFalse);
      expect(KdsPrintPurpose.cancel.marksSent, isFalse);
    });
  });
}
