import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/services/cart_lock.dart';
import 'package:caisse212/services/cart_persistence_service.dart'
    show mergeUnsavedOnto;
import 'package:caisse212/services/cart_void_recorder.dart';
import 'package:caisse212/services/cart_void_summary.dart';
import 'package:caisse212/services/permission_service.dart';
import 'package:caisse212/presentation/widgets/users_management_screen.dart'
    show kPermissionGroups;
import 'package:caisse212/utils/app_localizations.dart';
import 'package:caisse212/utils/permission_descriptions.dart';

class FakeHooks implements CartGuardHooks {
  FakeHooks({bool locked = true, int undoSeconds = 10})
      : policy = CartLockPolicy(enabled: locked, undoSeconds: undoSeconds);

  @override
  CartLockPolicy policy;
  final Set<String> granted = {};
  DateTime clock = DateTime(2026, 12, 20, 12);
  final List<CartVoidEvent> recorded = [];
  final List<CurrentOrder> parked = [];

  @override
  bool hasPermission(String permission) => granted.contains(permission);

  @override
  DateTime now() => clock;

  @override
  void record(CartVoidEvent event) => recorded.add(event);

  @override
  void park(CurrentOrder cart) => parked.add(cart);

  void wait(int seconds) => clock = clock.add(Duration(seconds: seconds));
}

OrderItem coke({double qty = 1, int? id, double? saved}) => OrderItem(
      id: id,
      productId: 1,
      productName: 'Coca',
      finalPrice: 10,
      quantity: qty,
      savedQuantity: saved,
    );

OrderItem pizza({double qty = 1}) => OrderItem(
      productId: 2,
      productName: 'Pizza',
      finalPrice: 50,
      quantity: qty,
    );

void main() {
  late FakeHooks hooks;
  late OrderNotifier cart;

  void build({bool locked = true, int undoSeconds = 10}) {
    hooks = FakeHooks(locked: locked, undoSeconds: undoSeconds);
    cart = OrderNotifier(null, hooks);
  }

  setUp(build);

  group('lock off', () {
    setUp(() => build(locked: false));

    test('a removal goes through and is recorded', () {
      cart.addItem(pizza());
      hooks.wait(60);
      cart.removeItem(0);
      expect(cart.state.items, isEmpty);
      expect(hooks.recorded.single.kind, CartChangeKind.lineRemoved);
      expect(hooks.recorded.single.amount, 50);
      expect(hooks.recorded.single.approval, isNull);
    });

    test('switching to another order records the dropped cart', () {
      cart.addItem(pizza());
      cart.switchToOrder(CurrentOrder(orderId: 9));
      expect(cart.state.orderId, 9);
      expect(hooks.parked, isEmpty);
      expect(hooks.recorded.single.kind, CartChangeKind.cartReplaced);
      expect(hooks.recorded.single.amount, 50);
    });
  });

  group('lock on, unsaved cart', () {
    test('removing a line after the undo window is refused, cart untouched',
        () {
      cart.addItem(pizza());
      hooks.wait(11);
      expect(() => cart.removeItem(0),
          throwsA(isA<CartLockedException>().having(
              (e) => e.permission, 'permission', Permissions.cartRemove)));
      expect(cart.state.items, hasLength(1));
      expect(hooks.recorded, isEmpty);
    });

    test('the line just tapped can be taken back inside the window', () {
      cart.addItem(pizza());
      hooks.wait(5);
      cart.removeItem(0);
      expect(cart.state.items, isEmpty);
      expect(hooks.recorded.single.undo, isTrue);
      expect(hooks.recorded.single.amount, 50);
    });

    test('the undo is used once, and only for the last line added', () {
      cart.addItem(pizza());
      cart.addItem(coke());
      // Pizza is not the last tap.
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
      cart.removeItem(1); // coke: the undo
      cart.addItem(coke());
      cart.updateItemQuantity(1, 3); // +2, now the last add
      cart.updateItemQuantity(1, 1); // back by 2: still the undo
      expect(() => cart.removeItem(1), throwsA(isA<CartLockedException>()));
    });

    test('the undo covers only the units of the last tap', () {
      cart.addItem(coke());
      hooks.wait(30);
      cart.addItem(coke()); // merges: one line of 2, last tap = 1
      expect(cart.state.items.single.quantity, 2);
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
      cart.updateItemQuantity(0, 1);
      expect(hooks.recorded.single.undo, isTrue);
      expect(hooks.recorded.single.amount, 10);
    });

    test('undo window expired', () {
      build(undoSeconds: 3);
      cart.addItem(coke());
      hooks.wait(4);
      expect(() => cart.updateItemQuantity(0, 0),
          throwsA(isA<CartLockedException>()));
    });

    test('undo switched off: even the last tap needs the right', () {
      build(undoSeconds: 0);
      cart.addItem(coke());
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
    });

    test('lowering a quantity to zero is a removal', () {
      cart.addItem(pizza());
      hooks.wait(60);
      expect(() => cart.updateItemQuantity(0, 0),
          throwsA(isA<CartLockedException>().having(
              (e) => e.kind, 'kind', CartChangeKind.lineRemoved)));
      expect(cart.state.items.single.quantity, 1);
    });

    test('someone with the right removes alone, and it is still recorded', () {
      hooks.granted.add(Permissions.cartRemove);
      cart.addItem(pizza(qty: 2));
      hooks.wait(60);
      cart.updateItemQuantity(0, 1);
      expect(cart.state.items.single.quantity, 1);
      expect(hooks.recorded.single.kind, CartChangeKind.quantityReduced);
      expect(hooks.recorded.single.amount, 50);
      expect(hooks.recorded.single.approval, isNull);
    });

    test('an approval lets the retried change through, once', () {
      cart.addItem(pizza());
      cart.addItem(coke());
      hooks.wait(60);
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
      cart.approveNext(CartApproval(
        permission: Permissions.cartRemove,
        approverId: 7,
        approverName: 'Manager',
        at: hooks.clock,
      ));
      cart.removeItem(0);
      expect(hooks.recorded.single.approval?.approverName, 'Manager');
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
    });

    test('an approval for another right does not apply', () {
      cart.addItem(pizza());
      hooks.wait(60);
      cart.approveNext(CartApproval(
        permission: Permissions.cartDiscount,
        approverName: 'Manager',
        at: hooks.clock,
      ));
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
    });

    test('an approval expires', () {
      cart.addItem(pizza());
      hooks.wait(60);
      cart.approveNext(CartApproval(
        permission: Permissions.cartRemove,
        approverName: 'Manager',
        at: hooks.clock,
      ));
      hooks.wait(61);
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
    });

    test('emptying the cart is refused, except the single line just tapped',
        () {
      cart.addItem(pizza());
      cart.addItem(coke());
      expect(() => cart.discardCart(), throwsA(isA<CartLockedException>()));
      expect(cart.state.items, hasLength(2));

      build();
      cart.addItem(pizza());
      cart.discardCart();
      expect(cart.state.items, isEmpty);
      expect(hooks.recorded.single.kind, CartChangeKind.cartCleared);
      expect(hooks.recorded.single.undo, isTrue);
    });

    test('emptying the cart is its own right: remove alone is not enough', () {
      hooks.granted.add(Permissions.cartRemove);
      cart.addItem(pizza());
      cart.addItem(coke());
      expect(
          () => cart.discardCart(),
          throwsA(isA<CartLockedException>().having(
              (e) => e.permission, 'permission', Permissions.cartClear)));
      hooks.granted.add(Permissions.cartClear);
      cart.discardCart();
      expect(cart.state.items, isEmpty);
    });

    test('the old order rights do not open the lock', () {
      hooks.granted.addAll([
        Permissions.ordersItemRemove,
        Permissions.manualDiscount,
        Permissions.ordersItemPrice,
      ]);
      cart.addItem(pizza());
      hooks.wait(60);
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
      expect(() => cart.setDiscountPercentage(10),
          throwsA(isA<CartLockedException>()));
    });

    test('emptying with approval records every unsaved line', () {
      cart.addItem(pizza());
      cart.addItem(coke(qty: 3));
      hooks.wait(60);
      cart.approveNext(CartApproval(
        permission: Permissions.cartClear,
        approverName: 'Manager',
        at: hooks.clock,
      ));
      cart.discardCart();
      final e = hooks.recorded.single;
      expect(e.lines, hasLength(2));
      expect(e.amount, 80);
      expect(cart.state.items, isEmpty);
    });

    test('opening another order parks the cart instead of dropping it', () {
      cart.addItem(pizza());
      final parked = cart.switchToOrder(CurrentOrder(orderId: 9));
      expect(parked, isTrue);
      expect(hooks.parked.single.items.single.productName, 'Pizza');
      expect(cart.state.orderId, 9);
      expect(hooks.recorded, isEmpty);
    });

    test('a clean cart switches without parking', () {
      expect(cart.switchToOrder(CurrentOrder(orderId: 9)), isFalse);
      expect(hooks.parked, isEmpty);
    });
  });

  group('lock on, anything that lowers the total', () {
    test('a discount is never the free undo', () {
      cart.addItem(pizza());
      expect(
          () => cart.setDiscountPercentage(10),
          throwsA(isA<CartLockedException>().having(
              (e) => e.permission, 'permission', Permissions.cartDiscount)));
      expect(cart.state.discountPercentage, 0);
    });

    test('a discount with the right goes through and is recorded', () {
      hooks.granted.add(Permissions.cartDiscount);
      cart.addItem(pizza(qty: 2));
      cart.setDiscountPercentage(10);
      expect(cart.state.total, 90);
      expect(hooks.recorded.single.kind, CartChangeKind.discount);
      expect(hooks.recorded.single.amount, closeTo(10, 1e-9));
    });

    test('taking a discount off raises the total: free', () {
      hooks.granted.add(Permissions.cartDiscount);
      cart.addItem(pizza());
      cart.setDiscountPercentage(10);
      hooks.granted.clear();
      cart.setDiscountPercentage(0);
      expect(cart.state.discountPercentage, 0);
    });

    test('a lower unit price needs the price right, even just after the add',
        () {
      cart.addItem(pizza());
      final cheaper = cart.state.items.first.copyWith(unitPrice: 30);
      expect(
          () => cart.updateItem(0, cheaper),
          throwsA(isA<CartLockedException>()
              .having((e) => e.permission, 'permission',
                  Permissions.cartPrice)
              .having((e) => e.amount, 'amount', 20)));
    });

    test('a bigger line discount needs the discount right', () {
      cart.addItem(pizza());
      final discounted =
          cart.state.items.first.copyWith(manualDiscount: 5);
      expect(
          () => cart.updateItem(0, discounted),
          throwsA(isA<CartLockedException>().having(
              (e) => e.permission, 'permission', Permissions.cartDiscount)));
    });

    test('taking a paid extra off is a removal', () {
      final withExtra = pizza().copyWith(components: [
        OrderItemComponent(componentId: 1, name: 'Cheese', quantity: 1, price: 8),
      ]);
      cart.addItem(withExtra);
      final plain = cart.state.items.first.copyWith(components: const []);
      expect(
          () => cart.updateItem(0, plain),
          throwsA(isA<CartLockedException>().having(
              (e) => e.permission, 'permission', Permissions.cartRemove)));
    });

    test('a note or a course does not touch the total: free, not recorded', () {
      cart.addItem(pizza());
      hooks.wait(60);
      cart.updateItem(0, cart.state.items.first.copyWith(note: 'no onions'));
      cart.updateItem(0, cart.state.items.first.copyWith(courseNo: 2));
      expect(cart.state.items.first.note, 'no onions');
      expect(hooks.recorded, isEmpty);
    });

    test('a lower delivery fee needs the price right', () {
      hooks.granted.add(Permissions.cartPrice);
      cart.setDeliveryFee(20);
      hooks.granted.clear();
      expect(() => cart.setDeliveryFee(5), throwsA(isA<CartLockedException>()));
      expect(cart.state.deliveryFee, 20);
      cart.setDeliveryFee(30); // raising it is free
      expect(cart.state.deliveryFee, 30);
    });

    test('adding is never locked', () {
      cart.addItem(pizza());
      cart.updateItemQuantity(0, 4);
      expect(cart.state.items.single.quantity, 4);
      expect(hooks.recorded, isEmpty);
    });
  });

  test('holding all four cart rights (bms V214_28 grant): nothing blocks, '
      'everything is still recorded', () {
    hooks.granted.addAll([
      Permissions.cartRemove,
      Permissions.cartClear,
      Permissions.cartDiscount,
      Permissions.cartPrice,
    ]);
    cart.addItem(pizza(qty: 3));
    cart.addItem(coke());
    hooks.wait(60);
    cart.updateItemQuantity(0, 2); // remove
    cart.updateItem(0, cart.state.items[0].copyWith(unitPrice: 40)); // price
    cart.setDiscountPercentage(10); // discount
    cart.setDeliveryFee(15);
    cart.setDeliveryFee(5); // price
    cart.discardCart(); // clear
    expect(cart.state.items, isEmpty);
    expect(hooks.recorded.map((e) => e.kind).toList(), [
      CartChangeKind.quantityReduced,
      CartChangeKind.price,
      CartChangeKind.discount,
      CartChangeKind.deliveryFee,
      CartChangeKind.cartCleared,
    ]);
    expect(hooks.recorded.every((e) => e.approval == null && !e.undo), isTrue);
  });

  group('saved lines', () {
    test('a saved line needs the right too, and is not recorded here', () {
      // Its removal is tombstoned by the save (removed_order_items).
      cart.loadOrder(CurrentOrder(orderId: 5, items: [coke(id: 1, saved: 2, qty: 2)]));
      expect(() => cart.removeItem(0), throwsA(isA<CartLockedException>()));
      hooks.granted.add(Permissions.cartRemove);
      cart.removeItem(0);
      expect(hooks.recorded, isEmpty);
    });

    test('units added on top of a saved line are the unsaved part', () {
      hooks.granted.add(Permissions.cartRemove);
      cart.loadOrder(CurrentOrder(orderId: 5, items: [coke(id: 1, saved: 2, qty: 5)]));
      cart.updateItemQuantity(0, 1); // 3 unsaved + 1 saved unit off
      expect(hooks.recorded.single.lines.single.quantity, 3);
      expect(hooks.recorded.single.amount, 30);
    });

    test('a saved cart with nothing unsaved empties freely', () {
      cart.loadOrder(CurrentOrder(orderId: 5, items: [coke(id: 1, saved: 1)]));
      cart.discardCart();
      expect(cart.state.items, isEmpty);
      expect(hooks.recorded, isEmpty);
    });
  });

  test('system resets are never locked', () {
    cart.addItem(pizza());
    hooks.wait(60);
    cart.clearOrder(); // after a save / payment
    expect(cart.state.items, isEmpty);
    cart.loadOrder(CurrentOrder(items: [pizza()]));
    cart.setOrder(CurrentOrder());
    expect(hooks.recorded, isEmpty);
  });

  group('mergeUnsavedOnto', () {
    test('keeps new lines and quantity moves, takes the rest from the db', () {
      final fresh = CurrentOrder(orderId: 5, items: [
        coke(id: 1, qty: 4, saved: 4), // someone else added 2 meanwhile
        pizza().copyWith(id: 2, savedQuantity: 1),
      ]);
      final kept = CurrentOrder(orderId: 5, items: [
        coke(id: 1, qty: 3, saved: 2), // +1 here, unsaved
        pizza().copyWith(id: 2, savedQuantity: 1),
        pizza(qty: 2), // new line
      ]);
      final merged = mergeUnsavedOnto(fresh, kept);
      expect(merged.items, hasLength(3));
      expect(merged.items[0].quantity, 5);
      expect(merged.items[1].quantity, 1);
      expect(merged.items[2].id, isNull);
      expect(merged.items[2].quantity, 2);
    });
  });

  group('recording and the X/Z band', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('rows land in the session and roll up per person', () async {
      const ana = CartVoidContext(actorId: 1, actorName: 'Ana', sessionId: 3);
      const bob = CartVoidContext(actorId: 2, actorName: 'Bob', sessionId: 3);
      await writeCartVoid(
          db,
          const CartVoidEvent(
            kind: CartChangeKind.cartCleared,
            lines: [
              CartVoidLine(productName: 'Pizza', quantity: 1, unitPrice: 50, amount: 50),
              CartVoidLine(productName: 'Coca', quantity: 2, unitPrice: 10, amount: 20),
            ],
          ),
          ana);
      await writeCartVoid(
          db,
          const CartVoidEvent(
            kind: CartChangeKind.lineRemoved,
            undo: true,
            lines: [CartVoidLine(productName: 'Coca', quantity: 1, unitPrice: 10, amount: 10)],
          ),
          ana);
      await writeCartVoid(
          db,
          CartVoidEvent(
            kind: CartChangeKind.discount,
            approval: CartApproval(
                permission: Permissions.cartDiscount,
                approverName: 'Manager',
                at: DateTime(2026)),
            lines: const [CartVoidLine(amount: 15)],
          ),
          bob);
      // Another session: not in this report.
      await writeCartVoid(
          db,
          const CartVoidEvent(
            kind: CartChangeKind.lineRemoved,
            lines: [CartVoidLine(productName: 'X', amount: 99)],
          ),
          const CartVoidContext(actorName: 'Ana', sessionId: 4));

      final s = await CartVoidSummary.forSessions(db, [3]);
      expect(s.count, 4);
      expect(s.amount, 95);
      expect(s.articlesAmount, 80);
      expect(s.reductionsAmount, 15);
      expect(s.undoCount, 1);
      expect(s.undoAmount, 10);
      expect(s.approvedAmount, 15);
      expect(s.byActor.map((r) => (r.name, r.count, r.amount)).toList(),
          [('Ana', 3, 80.0), ('Bob', 1, 15.0)]);
    });

    test('a period without voids is empty', () async {
      expect((await CartVoidSummary.forSessions(db, [1])).isEmpty, isTrue);
      expect((await CartVoidSummary.forSessions(db, const [])).isEmpty, isTrue);
    });
  });

  test('the cart rights are in the role editor, described in every language',
      () {
    const tokens = [
      Permissions.cartRemove,
      Permissions.cartClear,
      Permissions.cartDiscount,
      Permissions.cartPrice,
    ];
    expect(kPermissionGroups['Cart'], tokens);
    for (final t in tokens) {
      final d = kPermissionDescriptions[t];
      expect(d, isNotNull, reason: t);
      for (final lang in ['en', 'fr', 'ar', 'es']) {
        final l10n = AppLocalizations(Locale(lang));
        expect(l10n.translate(d!.titleKey), isNot(d.titleKey), reason: '$t $lang');
        expect(l10n.translate(d.subtitleKey), isNot(d.subtitleKey),
            reason: '$t $lang');
      }
    }
  });
}
