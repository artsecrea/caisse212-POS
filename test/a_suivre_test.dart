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
  int? round,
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
      followRound: round,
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

  group('numbered rounds', () {
    test('a bare toFollow is round 1, and copyWith keeps or clears it', () {
      expect(_line(1, toFollow: true).followRound, 1);
      expect(_line(1).followRound, 0);
      final two = _line(1, round: 2);
      expect(two.toFollow, isTrue);
      expect(two.copyWith(toFollow: true).followRound, 2,
          reason: 'already following: the round is kept');
      expect(two.copyWith(toFollow: false).followRound, 0);
      expect(two.copyWith(followRound: 3).followRound, 3);
    });

    test('the panel groups by round, newest round on top, send-now last',
        () {
      final items = [
        _line(1, saved: false),
        _line(2, saved: false, round: 1),
        _line(3, saved: false, round: 2),
        _line(4, saved: false, round: 1),
      ];
      final rows = followPanelRows(items, active: 0);
      String show(FollowPanelRow r) => switch (r) {
            FollowRoundHeader(:final round) => 'H$round',
            FollowLineRow(:final index) => '$index',
          };
      expect(rows.map(show), ['H2', '2', 'H1', '3', '1', 'H0', '0']);
      final now = rows.whereType<FollowRoundHeader>().last;
      expect(now.active, isTrue, reason: 'new lines go to send-now');
    });

    test('a round just pulled open shows, empty and active', () {
      final rows = followPanelRows([_line(1, saved: false)], active: 1);
      final headers = rows.whereType<FollowRoundHeader>().toList();
      expect(headers.map((h) => h.round), [1, 0]);
      expect(headers.first.lineCount, 0);
      expect(headers.first.active, isTrue);
    });

    test('no round, no headers: the panel looks as it always did', () {
      final rows =
          followPanelRows([_line(1, saved: false), _line(2)], active: 0);
      expect(rows.whereType<FollowRoundHeader>(), isEmpty);
      expect(rows, hasLength(2));
    });

    test('a pull opens the round after the highest, up to the maximum', () {
      final items = [_line(1, round: 1), _line(2, round: 2)];
      expect(nextFollowRoundToOpen(items, active: 0, max: 3), 3);
      expect(nextFollowRoundToOpen(items, active: 0, max: 2), isNull);
      expect(nextFollowRoundToOpen(const [], active: 1, max: 3), 2,
          reason: 'an open, still empty round counts');
    });

    test('the Suite fires the lowest saved round still waiting', () {
      expect(
          nextSuiteRound([_line(1, round: 2), _line(2, round: 1)]), 1);
      expect(
          nextSuiteRound([
            _line(1, round: 1, released: DateTime(2026)),
            _line(2, round: 2),
          ]),
          2);
      expect(
          nextSuiteRound([_line(1, round: 1, saved: false), _line(2, round: 2)]),
          2,
          reason: 'an unsaved line cannot be released yet');
      expect(nextSuiteRound([_line(1)]), isNull);
    });

    test('a round is released once all its lines are', () {
      final items = [
        _line(1, round: 1, released: DateTime(2026)),
        _line(2, round: 2),
      ];
      expect(followRoundReleased(items, 1), isTrue);
      expect(followRoundReleased(items, 2), isFalse);
      expect(followRoundReleased(items, 3), isFalse,
          reason: 'an empty round has not been sent');
    });

    test('the waiter API: followRound, else toFollow = 1, else now', () {
      expect(followRoundFromWire({'followRound': 2}), 2);
      expect(followRoundFromWire({'followRound': '3'}), 3);
      expect(followRoundFromWire({'toFollow': true}), 1);
      expect(followRoundFromWire({'followRound': 0, 'toFollow': true}), 1);
      expect(followRoundFromWire({}), 0);
      expect(followRoundFromWire({'followRound': 40}), 9);
    });

    test('the KDS feed carries the round of a waiting line', () {
      final line = SocketOrderProductModel(
        id: 1,
        productId: 1,
        productName: 'x',
        quantity: 1,
        unitaryPrice: 1,
        state: 'PENDING',
        components: const [],
        toFollow: true,
        followRound: 2,
      );
      expect(line.toJson()['followRound'], 2);
      expect(SocketOrderProductModel.fromJson(line.toJson()).followRound, 2);
    });
  });

  group('the cart with rounds', () {
    late ProviderContainer c;
    setUp(() async {
      SharedPreferences.setMockInitialValues({'a_suivre_enabled': true});
      final prefs = await SharedPreferences.getInstance();
      c = ProviderContainer(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
    });
    tearDown(() => c.dispose());

    test('new lines go into the round the cashier opened', () {
      final n = c.read(orderProvider.notifier);
      n.addItem(_line(1, saved: false));
      c.read(activeFollowRoundProvider.notifier).state = 2;
      n.addItem(_line(2, saved: false));
      n.addItem(_line(1, saved: false));
      final items = c.read(orderProvider).items;
      expect(items.map((i) => i.followRound), [0, 2, 2]);
      expect(items, hasLength(3),
          reason: 'the same dish in two rounds is two lines');
    });

    test('a line that names its round keeps it', () {
      c.read(activeFollowRoundProvider.notifier).state = 2;
      c.read(orderProvider.notifier).addItem(_line(1, saved: false, round: 1));
      expect(c.read(orderProvider).items.single.followRound, 1);
    });

    test('opening another order goes back to send-now', () {
      c.read(activeFollowRoundProvider.notifier).state = 2;
      c.read(orderProvider.notifier).loadOrder(CurrentOrder(orderId: 5));
      expect(c.read(activeFollowRoundProvider), 0);
      c.read(activeFollowRoundProvider.notifier).state = 1;
      c.read(orderProvider.notifier).clearOrder();
      expect(c.read(activeFollowRoundProvider), 0);
    });

    test('with the mode off the active round is ignored', () async {
      await c.read(settingsProvider.notifier).setASuivreEnabled(false);
      c.read(activeFollowRoundProvider.notifier).state = 2;
      c.read(orderProvider.notifier).addItem(_line(1, saved: false));
      expect(c.read(orderProvider).items.single.followRound, 0);
    });

    test('the maximum defaults to 3 and stays within 1..9', () async {
      final n = c.read(settingsProvider.notifier);
      expect(c.read(settingsProvider).aSuivreMaxRounds, 3);
      await n.setASuivreMaxRounds(0);
      expect(c.read(settingsProvider).aSuivreMaxRounds, 1);
      await n.setASuivreMaxRounds(12);
      expect(c.read(settingsProvider).aSuivreMaxRounds, 9);
    });
  });

  group('the repository with rounds', () {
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
          code: 'T-2', type: const Value('DINE_IN')));
      for (final id in [1, 2, 3, 4]) {
        await db.into(db.products).insert(ProductsCompanion.insert(
            id: Value(id), name: 'Plat$id', price: 10, finalPrice: 10));
      }
      Future<void> line(int productId, int round, {bool legacy = false}) =>
          db.into(db.orderProducts).insert(OrderProductsCompanion.insert(
                orderId: orderId,
                productId: productId,
                unitaryPrice: 10,
                toFollow: Value(round > 0),
                // A row written before rounds: the flag, no round.
                followRound: Value(legacy ? 0 : round),
              ));
      await line(1, 0);
      await line(2, 1, legacy: true);
      await line(3, 2);
      await line(4, 2);
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<List<int>> productsOf(List<int> lineIds) async => [
          for (final r in await (db.select(db.orderProducts)
                ..where((t) => t.id.isIn(lineIds))
                ..orderBy([(t) => OrderingTerm(expression: t.productId)]))
              .get())
            r.productId
        ];

    test('each Suite releases one round, lowest first', () async {
      expect(await productsOf(await repo.releaseFollowLines(orderId)), [2],
          reason: 'a pre-rounds line is round 1');
      expect(await productsOf(await repo.releaseFollowLines(orderId)), [3, 4]);
      expect(await repo.releaseFollowLines(orderId), isEmpty);
    });

    test('a reload carries each line\'s round', () async {
      final loaded = await repo.getOrderById(orderId);
      final byProduct = {
        for (final i in loaded!.items) i.productId: i.followRound
      };
      expect(byProduct, {1: 0, 2: 1, 3: 2, 4: 2});
    });
  });

  group('the kitchen ticket with rounds', () {
    late AppDatabase db;
    late PrintingService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service = PrintingService();
      await service.saveConfig(
          await SharedPreferences.getInstance(), const PrinterConfig());
      db = AppDatabase.forTesting(NativeDatabase.memory());
      service.settingsForTesting = _flagged;
    });
    tearDown(() async {
      service.settingsForTesting = null;
      await db.close();
    });

    Future<String> ticket(List<OrderItem> items,
        {KdsPrintPurpose purpose = KdsPrintPurpose.send}) async {
      final bytes = await service.kdsTicketBytesForTesting(
        order: CurrentOrder(orderCode: 'T-2', items: items),
        items: items,
        generator: Generator(PaperSize.mm80, await CapabilityProfile.load()),
        database: db,
        purpose: purpose,
      );
      return String.fromCharCodes(bytes);
    }

    test('a send prints one heading per round, in firing order', () async {
      final text = await ticket([
        _line(3, round: 2),
        _line(1),
        _line(2, round: 1),
      ]);
      final one = text.indexOf('TO FOLLOW 1');
      final two = text.indexOf('TO FOLLOW 2');
      expect(one, greaterThan(text.indexOf('Plat1')));
      expect(text.indexOf('Plat2'), allOf(greaterThan(one), lessThan(two)));
      expect(text.indexOf('Plat3'), greaterThan(two));
    });

    test('a single round keeps the plain heading', () async {
      final text = await ticket([_line(1), _line(2, round: 1)]);
      expect(text, contains('TO FOLLOW'));
      expect(text, isNot(contains('TO FOLLOW 1')));
    });

    test('a Suite ticket names the round it fires', () async {
      final text = await ticket(
          [_line(3, round: 2, released: DateTime(2026))],
          purpose: KdsPrintPurpose.suite);
      expect(text, contains('SUITE - START NOW'));
      expect(text, contains('TO FOLLOW 2'));
    });
  });
}
