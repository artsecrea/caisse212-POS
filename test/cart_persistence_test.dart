import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/held_orders_provider.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/providers/settings_provider.dart';
import 'package:caisse212/services/cart_persistence_service.dart';

/// Each user's cart lives on disk: a logout, a restart or a power cut cannot
/// empty it, and nobody else sees it.

CurrentUser user(int id) => CurrentUser(id, 'u$id', 'x', 'User$id', '',
    'cashier', null, null, null, '', DateTime(2026), DateTime(2026), null);

OrderItem item(String name, {double qty = 1}) => OrderItem(
    productId: name.hashCode, productName: name, finalPrice: 10, quantity: qty);

void main() {
  late AppDatabase db;
  late ProviderContainer c;
  late CartPersistenceService store;

  Future<ProviderContainer> boot({bool persist = true}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(SettingsKeys.cartPersistPerUser, persist);
    final container = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(db),
      sharedPreferencesProvider.overrideWithValue(prefs),
    ]);
    store = container.read(cartPersistenceProvider);
    return container;
  }

  /// Lets the async restore (a db read) land.
  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await store.flush();
  }

  void login(int? id) =>
      c.read(currentUserProvider.notifier).state = id == null ? null : user(id);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    db = AppDatabase.forTesting(NativeDatabase.memory());
    c = await boot();
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  test('every change is on disk for the signed-in user', () async {
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza'));
    c.read(orderProvider.notifier).addItem(item('Coca', qty: 2));
    await settle();
    final row = await db.select(db.userCarts).getSingle();
    expect(row.userId, 1);
    expect(row.cart, contains('Pizza'));
    expect(row.cart, contains('Coca'));
  });

  test('logout keeps the cart for its owner; another user starts empty',
      () async {
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza'));
    c.read(heldOrdersProvider.notifier).state = [
      CurrentOrder(items: [item('Held')]),
    ];
    await settle();

    login(null); // logout
    await settle();
    expect(c.read(orderProvider).items, isEmpty);
    expect(c.read(heldOrdersProvider), isEmpty);

    login(2);
    await settle();
    expect(c.read(orderProvider).items, isEmpty);
    c.read(orderProvider.notifier).addItem(item('Tea'));
    await settle();

    login(1);
    await settle();
    expect(c.read(orderProvider).items.single.productName, 'Pizza');
    expect(c.read(heldOrdersProvider).single.items.single.productName, 'Held');

    login(2);
    await settle();
    expect(c.read(orderProvider).items.single.productName, 'Tea');
  });

  test('the cart survives a restart (new container, same database)',
      () async {
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza', qty: 3));
    await settle();
    c.dispose();

    c = await boot(); // the app starts again
    login(1);
    await settle();
    expect(c.read(orderProvider).items.single.quantity, 3);
  });

  test('a cart emptied by a save is emptied on disk too', () async {
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza'));
    await settle();
    c.read(orderProvider.notifier).clearOrder(); // after save / payment
    await settle();
    expect(await db.select(db.userCarts).get(), isEmpty);
  });

  test('a tap that beats the restore does not erase the saved cart', () async {
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza'));
    await settle();
    login(null);
    await settle();

    login(1);
    // Before the restore's read lands.
    c.read(orderProvider.notifier).addItem(item('Coca'));
    await settle();
    expect(c.read(orderProvider).items.single.productName, 'Coca');
    expect(c.read(heldOrdersProvider).single.items.single.productName,
        'Pizza');
  });

  test('a v74 till upgrades to v75 with both tables', () async {
    final dir = await Directory.systemTemp.createTemp('cart_v75');
    final file = File('${dir.path}/till.db');
    var old = AppDatabase.forTesting(NativeDatabase(file));
    await old.customStatement('SELECT 1'); // created at the current version
    await old.customStatement('DROP TABLE cart_voids');
    await old.customStatement('DROP TABLE user_carts');
    await old.customStatement('PRAGMA user_version = 74');
    await old.close();

    final upgraded = AppDatabase.forTesting(NativeDatabase(file));
    expect(await upgraded.select(upgraded.cartVoids).get(), isEmpty);
    expect(await upgraded.select(upgraded.userCarts).get(), isEmpty);
    await upgraded.close();
    await dir.delete(recursive: true);
  });

  test('off: nothing is written and logout leaves memory alone', () async {
    c.dispose();
    c = await boot(persist: false);
    login(1);
    await settle();
    c.read(orderProvider.notifier).addItem(item('Pizza'));
    await settle();
    expect(await db.select(db.userCarts).get(), isEmpty);
    login(null);
    await settle();
    // As before the feature: the logout code decides what happens to it.
    expect(c.read(orderProvider).items, hasLength(1));
  });
}
