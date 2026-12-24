import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show PageRouteBuilder, RawDialogRoute, RouteSettings, SizedBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/providers/settings_provider.dart';
import 'package:caisse212/services/remote_cart_service.dart';
import 'package:caisse212/services/remote_command_service.dart';
import 'package:caisse212/services/remote_line_builder.dart'
    show RemoteCartError;
import 'package:caisse212/services/remote_screen.dart';

/// The owner's remote cart panel, till side: cart_watch / push and the
/// cart_action codes (docs/CART_PROTECTION_CONTRACT.md).

CurrentUser cashier() => CurrentUser(1, 'amina', 'x', 'Amina', '', 'cashier',
    null, null, null, '', DateTime(2026), DateTime(2026), null);

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late RemoteCartService remote;
  var screen = RemoteScreen.order;
  var overlay = false;
  var now = DateTime(2026, 12, 21, 12);
  final pushed = <Map<String, dynamic>>[];
  bool? watchingAnswer = true;

  Future<void> boot({Map<String, Object> prefsValues = const {}}) async {
    SharedPreferences.setMockInitialValues(prefsValues);
    final prefs = await SharedPreferences.getInstance();
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    final serviceProvider = Provider((ref) => RemoteCartService(
          ref,
          screen: () => screen,
          lineEditorOpen: () => overlay,
          now: () => now,
          push: (body) async {
            pushed.add(body);
            return watchingAnswer;
          },
        ));
    remote = c.read(serviceProvider);
    c.read(currentUserProvider.notifier).state = cashier();
  }

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    screen = RemoteScreen.order;
    overlay = false;
    now = DateTime(2026, 12, 21, 12);
    pushed.clear();
    watchingAnswer = true;
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(45), name: 'Pizza', price: 50, finalPrice: 50,
        tvaAmount: const Value(5)));
    await db.into(db.products).insert(ProductsCompanion.insert(
        id: const Value(46), name: 'Menu', price: 80, finalPrice: 80));
    // Menu: a required sauce (min 1) and drinks with one free.
    await db.into(db.componentGroups).insert(ComponentGroupsCompanion.insert(
        id: const Value(1), name: 'Sauce', minSelection: const Value(1)));
    await db.into(db.componentGroups).insert(ComponentGroupsCompanion.insert(
        id: const Value(2), name: 'Boisson', freeQuantity: const Value(1)));
    for (final (id, name, group, price) in [
      (7, 'Ketchup', 1, 0.0),
      (8, 'Coca', 2, 10.0),
      (9, 'Jus', 2, 15.0),
    ]) {
      await db.into(db.components).insert(ComponentsCompanion.insert(
          id: Value(id), name: name, componentGroupId: Value(group),
          price: Value(price)));
      await db.into(db.productComponents).insert(
          ProductComponentsCompanion.insert(productId: 46, componentId: id));
    }
    await db.into(db.areaTables).insert(
        AreaTablesCompanion.insert(id: const Value(4), name: 'T4'));
    await db.into(db.areaTables).insert(AreaTablesCompanion.insert(
        id: const Value(5), name: 'T5', orderId: const Value(99)));
    await boot();
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  CurrentOrder cart() => c.read(orderProvider);

  Future<Map<String, dynamic>> act(String action,
      [Map<String, dynamic> fields = const {}]) {
    return remote.act({
      'type': 'cart_action',
      'requestId': 'r',
      'action': action,
      'expectedRevision': remote.revision,
      'remoteUser': {'id': 12, 'username': 'karim'},
      ...fields,
    });
  }

  String? codeOf(Map<String, dynamic> reply) =>
      (reply['data'] as Map?)?['code'] as String?;

  Future<String> addPizza({double qty = 1}) async {
    final r = await act('add_item', {'productId': 45, 'quantity': qty});
    expect(r['ok'], isTrue, reason: '$r');
    return cart().items.last.remoteLineUid!;
  }

  test('both commands are declared on SSE subscribe', () {
    expect(RemoteCommandService.capabilities,
        containsAll(['cart_watch', 'cart_action']));
  });

  group('snapshot', () {
    test('carries bms field names and raises the revision only on change',
        () async {
      final first = remote.snapshot();
      expect(remote.snapshot()['revision'], first['revision']);
      await addPizza(qty: 2);
      final s = remote.snapshot();
      expect(s['revision'], greaterThan(first['revision'] as int));
      expect(s['screen'], 'ORDER');
      expect(s['cashier'], {'id': 1, 'name': 'Amina'});
      final cartJson = s['cart'] as Map;
      expect(cartJson['saved'], isFalse);
      expect(cartJson['total'], 100.0);
      expect(cartJson['itemCount'], 2.0);
      final line = (cartJson['lines'] as List).single as Map;
      expect(line['name'], 'Pizza');
      expect(line['unitPrice'], 50.0);
      expect(line['total'], 100.0);
      expect(line['lineUid'], isA<String>());
      expect(line['sentToKitchen'], isFalse);
    });

    test('no cart off the order screen', () {
      screen = RemoteScreen.other;
      expect(remote.snapshot()['cart'], isNull);
      screen = RemoteScreen.login;
      expect(remote.snapshot()['screen'], 'LOGIN');
      expect(remote.snapshot()['cashier'], isNull);
    });
  });

  group('guards', () {
    test('STALE when the revision moved, with the current cart', () async {
      await addPizza();
      final r = await remote.act({
        'action': 'clear_cart',
        'expectedRevision': 1,
        'remoteUser': {'username': 'karim'},
      });
      expect(r['ok'], isFalse);
      expect(r['error'], 'cart changed');
      expect(codeOf(r), 'STALE');
      expect(((r['data'] as Map)['snapshot'] as Map)['cart'], isNotNull);
      expect(cart().items, hasLength(1));
    });

    test('NO_CART without a cashier or off the order screen', () async {
      screen = RemoteScreen.other;
      expect(codeOf(await act('clear_cart')), 'NO_CART');
      screen = RemoteScreen.order;
      c.read(currentUserProvider.notifier).state = null;
      expect(codeOf(await act('clear_cart')), 'NO_CART');
    });

    test('BUSY while paying or while a dialog is open', () async {
      screen = RemoteScreen.payment;
      expect(codeOf(await act('clear_cart')), 'BUSY');
      screen = RemoteScreen.order;
      overlay = true;
      final r = await act('add_item', {'productId': 45});
      expect(codeOf(r), 'BUSY');
      expect(r['error'], 'the cashier is editing this order');
      expect(cart().items, isEmpty);
    });

    test('only a line editor blocks the phone, not any other dialog', () {
      final o = RemoteScreenObserver.instance;
      final page = PageRouteBuilder<void>(
          settings: const RouteSettings(name: '/main'),
          pageBuilder: (_, __, ___) => const SizedBox());
      final orderType = RawDialogRoute<void>(
          pageBuilder: (_, __, ___) => const SizedBox());
      final lineEdit = RawDialogRoute<void>(
          settings: lineEditorRouteSettings,
          pageBuilder: (_, __, ___) => const SizedBox());
      o.didPush(page, null);
      o.didPush(orderType, page);
      expect(o.lineEditorOpen, isFalse, reason: 'order type, reference…');
      o.didPush(lineEdit, orderType);
      expect(o.lineEditorOpen, isTrue);
      o.didPop(lineEdit, orderType);
      expect(o.lineEditorOpen, isFalse);
      o.didPop(orderType, page);
      o.didRemove(page, null);
    });

    test('unknown action is INVALID', () async {
      expect(codeOf(await act('explode')), 'INVALID');
    });
  });

  group('add_item', () {
    test('catalogue price and tax, a line id, decimals allowed', () async {
      final r = await act('add_item',
          {'productId': 45, 'quantity': 1.5, 'note': 'bien cuite'});
      expect(r['ok'], isTrue);
      final item = cart().items.single;
      expect(item.finalPrice, 50);
      expect(item.tva, 5);
      expect(item.quantity, 1.5);
      expect(item.note, 'bien cuite');
      expect(item.lineUid, isNotNull);
      final snap = (r['data'] as Map)['snapshot'] as Map;
      expect(((snap['cart'] as Map)['lines'] as List).single['lineUid'],
          item.lineUid);
    });

    test('unknown product: PRODUCT_NOT_FOUND', () async {
      expect(codeOf(await act('add_item', {'productId': 999})),
          'PRODUCT_NOT_FOUND');
    });

    test('a required group left empty: OPTIONS_REQUIRED naming it', () async {
      final r = await act('add_item', {'productId': 46});
      expect(codeOf(r), 'OPTIONS_REQUIRED');
      expect(r['error'], contains('Sauce'));
      final r2 = await act('add_item', {
        'productId': 46,
        'options': [
          {'componentId': 8, 'quantity': 1}
        ],
      });
      expect(codeOf(r2), 'OPTIONS_REQUIRED');
    });

    test('options priced like the dialog: the free drink is the dearest',
        () async {
      final r = await act('add_item', {
        'productId': 46,
        'options': [
          {'componentId': 7, 'quantity': 1},
          {'componentId': 8, 'quantity': 1},
          {'componentId': 9, 'quantity': 1},
        ],
      });
      expect(r['ok'], isTrue, reason: '$r');
      final comps = cart().items.single.components;
      double priceOf(String n) =>
          comps.firstWhere((x) => x.name == n).price;
      expect(priceOf('Jus'), 0); // covered by the allowance
      expect(priceOf('Coca'), 10);
      expect(cart().items.single.totalPrice, 90);
    });

    test('an option the product does not offer is INVALID', () async {
      final r = await act('add_item', {
        'productId': 45,
        'options': [
          {'componentId': 7}
        ],
      });
      expect(codeOf(r), 'INVALID');
    });
  });

  group('line actions', () {
    test('set_quantity, remove_line and LINE_NOT_FOUND', () async {
      final uid = await addPizza();
      expect((await act('set_quantity', {'lineUid': uid, 'quantity': 3}))['ok'],
          isTrue);
      expect(cart().items.single.quantity, 3);
      expect(codeOf(await act('set_quantity', {'lineUid': 'nope', 'quantity': 1})),
          'LINE_NOT_FOUND');
      expect(codeOf(await act('set_quantity', {'lineUid': uid, 'quantity': 0})),
          'INVALID');
      expect((await act('remove_line', {'lineUid': uid}))['ok'], isTrue);
      expect(cart().items, isEmpty);
    });

    test('the last line of a saved order is not removed: cancel_order', () async {
      c.read(orderProvider.notifier).loadOrder(CurrentOrder(
          orderId: 5,
          items: [
            OrderItem(
                id: 1,
                lineUid: 'ABC1234',
                productId: 45,
                productName: 'Pizza',
                finalPrice: 50,
                savedQuantity: 1),
          ]));
      expect(codeOf(await act('remove_line', {'lineUid': 'ABC1234'})),
          'INVALID');
    });

    test('an old saved row without a uid is addressed as local:<id>', () async {
      c.read(orderProvider.notifier).loadOrder(CurrentOrder(orderId: 5, items: [
        OrderItem(id: 77, productId: 45, productName: 'Pizza', finalPrice: 50,
            quantity: 2, savedQuantity: 2),
      ]));
      final r = await act('set_quantity', {'lineUid': 'local:77', 'quantity': 3});
      expect(r['ok'], isTrue, reason: '$r');
    });

    test('a paid line is refused', () async {
      c.read(orderProvider.notifier).loadOrder(CurrentOrder(orderId: 5, items: [
        OrderItem(id: 1, lineUid: 'P', productId: 45, productName: 'Pizza',
            finalPrice: 50, ticketId: 3),
        OrderItem(id: 2, lineUid: 'Q', productId: 45, productName: 'Pizza',
            finalPrice: 50),
      ]));
      final r = await act('set_price', {'lineUid': 'P', 'unitPrice': 1});
      expect(codeOf(r), 'INVALID');
      expect(r['error'], 'line already paid');
    });

    test('price, line discount (percent or amount) and notes', () async {
      final uid = await addPizza(qty: 2);
      expect((await act('set_price', {'lineUid': uid, 'unitPrice': 40}))['ok'],
          isTrue);
      expect(cart().items.single.finalPrice, 40);
      expect((await act('discount_line', {'lineUid': uid, 'percent': 10}))['ok'],
          isTrue);
      expect(cart().items.single.manualDiscount, closeTo(4, 1e-9));
      expect((await act('discount_line', {'lineUid': uid, 'amount': 10}))['ok'],
          isTrue);
      expect(cart().items.single.manualDiscount, closeTo(5, 1e-9)); // 10 / 2
      expect(codeOf(await act('discount_line',
          {'lineUid': uid, 'percent': 10, 'amount': 1})), 'INVALID');
      expect(codeOf(await act('discount_line', {'lineUid': uid, 'amount': 500})),
          'INVALID');
      expect((await act('set_note', {'lineUid': uid, 'note': 'sans olives'}))['ok'],
          isTrue);
      expect(cart().items.single.note, 'sans olives');
      expect((await act('set_note', {'note': 'client pressé'}))['ok'], isTrue);
      expect(cart().note, 'client pressé');
      expect((await act('set_note', {'note': ''}))['ok'], isTrue);
      expect(cart().note, isNull);
    });
  });

  group('order actions', () {
    test('discount_order by amount becomes a percentage', () async {
      await addPizza(qty: 2);
      expect((await act('discount_order', {'amount': 25}))['ok'], isTrue);
      expect(cart().discountPercentage, closeTo(25, 1e-9));
      expect(cart().total, 75);
    });

    test('the lock does not stop the owner, but everything is recorded '
        'under the remote user', () async {
      c.dispose();
      await boot(prefsValues: {SettingsKeys.cartLockEnabled: true});
      await addPizza();
      await act('add_item', {'productId': 45, 'quantity': 1, 'note': 'x'});
      now = now.add(const Duration(minutes: 1));
      final r = await act('clear_cart');
      expect(r['ok'], isTrue, reason: '$r');
      expect(cart().items, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final rows = await db.select(db.cartVoids).get();
      expect(rows, isNotEmpty);
      expect(rows.every((v) => v.approvedByName == 'karim'), isTrue);
      expect(rows.every((v) => v.kind == 'CART_CLEARED'), isTrue);
    });

    test('cancel_order needs a saved order', () async {
      await addPizza();
      expect(codeOf(await act('cancel_order')), 'NO_SAVED_ORDER');
    });

    test('set_table: unknown, taken, then attached as dine-in', () async {
      expect(codeOf(await act('set_table', {'tableId': 404})), 'INVALID');
      final taken = await act('set_table', {'tableId': 5});
      expect(taken['error'], 'table T5 already has an order');
      c.read(orderProvider.notifier).setOrderType('TAKE_AWAY');
      expect((await act('set_table', {'tableId': 4}))['ok'], isTrue);
      expect(cart().tableId, 4);
      expect(cart().tableName, 'T4');
      expect(cart().type, 'DINE_IN');
    });

    group('validate_order', () {
      Future<void> withSession() async {
        c.read(currentSessionProvider.notifier).state = CashSession(
          id: 1,
          code: 'S1',
          cashierId: 1,
          moneyAtStart: 0,
          status: 'active',
          startedAt: DateTime(2026, 12, 21, 8),
          isSynced: false,
          updatedAt: DateTime(2026),
          isClosingSession: false,
          autoClosed: false,
          zOverride: false,
        );
      }

      test('an empty cart or no session is INVALID', () async {
        expect(codeOf(await act('validate_order')), 'INVALID');
        await addPizza();
        expect((await act('validate_order'))['error'],
            'no open session on the till');
      });

      test('a missing table is NEEDS_INPUT with missing=TABLE', () async {
        c.dispose();
        await boot(prefsValues: {SettingsKeys.requireTableForDineIn: true});
        await withSession();
        await addPizza();
        final r = await act('validate_order');
        expect(codeOf(r), 'NEEDS_INPUT');
        expect((r['data'] as Map)['missing'], 'TABLE');
        expect(r['error'], 'a table is required');
      });

      test('runs the order screen Validate; no screen registered is NO_CART',
          () async {
        await withSession();
        await addPizza();
        expect(codeOf(await act('validate_order')), 'NO_CART');
        var ran = 0;
        c.read(remoteValidateHandlerProvider.notifier).state = () async {
          ran++;
          c.read(orderProvider.notifier).clearOrder();
          return null;
        };
        expect((await act('validate_order'))['ok'], isTrue);
        expect(ran, 1);
        c.read(remoteValidateHandlerProvider.notifier).state = () async =>
            const RemoteCartError('BUSY', 'the till is already saving this order');
        await addPizza();
        expect(codeOf(await act('validate_order')), 'BUSY');
      });
    });
  });

  group('cart_watch and push', () {
    test('on pushes now; changes are debounced into the latest state',
        () async {
      remote.watch({'type': 'cart_watch', 'on': true, 'ttlSeconds': 120});
      await Future<void>.delayed(Duration.zero);
      expect(pushed, hasLength(1));
      c.read(orderProvider.notifier).addItem(OrderItem(
          productId: 45, productName: 'Pizza', finalPrice: 50));
      remote.onChanged();
      c.read(orderProvider.notifier).addItem(OrderItem(
          productId: 45, productName: 'Pizza', finalPrice: 50));
      remote.onChanged();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(pushed, hasLength(2));
      final lines = ((pushed.last['cart'] as Map)['lines'] as List);
      expect(lines.single['quantity'], 2.0);
      expect(pushed.last['revision'] as int,
          greaterThan(pushed.first['revision'] as int));
    });

    test('watching:false from bms stops the pushes', () async {
      watchingAnswer = false;
      remote.watch({'on': true, 'ttlSeconds': 60});
      await Future<void>.delayed(Duration.zero);
      expect(remote.watching, isFalse);
      remote.onChanged();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(pushed, hasLength(1));
    });

    test('off, or the ttl running out, stops the pushes', () async {
      remote.watch({'on': true, 'ttlSeconds': 60});
      await Future<void>.delayed(Duration.zero);
      remote.watch({'on': false});
      remote.onChanged();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(pushed, hasLength(1));

      remote.watch({'on': true, 'ttlSeconds': 60});
      await Future<void>.delayed(Duration.zero);
      now = now.add(const Duration(seconds: 61));
      remote.onChanged();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(pushed, hasLength(2));
    });
  });

  test('a line keeps its id through the cart snapshot on disk', () {
    final item = OrderItem(
        productId: 1, productName: 'x', finalPrice: 1, lineUid: 'KEEPME1');
    c.read(orderProvider.notifier).loadOrder(CurrentOrder(items: [item]));
    expect(cart().items.single.lineUid, 'KEEPME1');
    c.read(orderProvider.notifier).loadOrder(CurrentOrder(items: [
      OrderItem(productId: 1, productName: 'x', finalPrice: 1),
    ]));
    expect(cart().items.single.lineUid, isNotNull,
        reason: 'unsaved lines always get one');
  });
}
