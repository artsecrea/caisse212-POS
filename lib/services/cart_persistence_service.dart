import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../data/database/app_database.dart';
import '../domain/models/order_models.dart';
import '../domain/models/order_snapshot.dart';
import '../providers/database_providers.dart';
import '../providers/held_orders_provider.dart';
import '../providers/order_provider.dart';
import '../providers/settings_provider.dart';

/// Keeps each user's cart and held carts on disk (`user_carts`).
///
/// * Every change to the cart or the held list is written at once, under the
///   user signed in when it happened: closing the app or a power cut cannot
///   empty a cart any more.
/// * When the user signs out (or another signs in) the cart on screen is
///   taken off the screen, not thrown away: it stays on disk for its owner.
/// * At sign-in the user gets their own cart back.
///
/// Off when `cartPersistPerUser` is off: the cart then lives in memory only,
/// as it always did.
class CartPersistenceService {
  CartPersistenceService(this._ref);

  final Ref _ref;

  int? _userId;

  /// Bumped on every user change, so a restore that finishes after the user
  /// changed again is dropped.
  int _generation = 0;

  /// Set while this service itself changes the cart, so the change is not
  /// written back.
  bool _applying = false;

  /// The latest payload per user, waiting to be written. Keyed by user so a
  /// sign-out right after a tap cannot lose the tap's write.
  final Map<int, _Payload> _pending = {};
  bool _writing = false;
  Future<void>? _writeLoop;

  bool get _enabled => _ref.read(settingsProvider).cartPersistPerUser;
  AppDatabase get _db => _ref.read(databaseProvider);

  void onUserChanged(int? previous, int? next) {
    if (previous == next) return;
    _generation++;
    _userId = next;
    if (!_enabled) return;
    if (previous != null) {
      // What is on screen is [previous]'s, and already on disk. Taken off the
      // screen without a release or a record: nothing is lost.
      _apply(CurrentOrder(), const []);
    }
    if (next != null) unawaited(_restore(next, _generation));
  }

  void onCartChanged() {
    if (_applying) return;
    final userId = _userId;
    if (userId == null || !_enabled) return;
    _pending[userId] = _Payload(
      _ref.read(orderProvider),
      _ref.read(heldOrdersProvider),
    );
    _writeLoop = _pump();
  }

  /// Resolves once everything queued so far is on disk. For tests and for
  /// callers that are about to quit.
  Future<void> flush() async {
    while (_writing || _pending.isNotEmpty) {
      await (_writeLoop ?? _pump());
    }
  }

  Future<void> _pump() async {
    if (_writing) return;
    _writing = true;
    try {
      while (_pending.isNotEmpty) {
        final userId = _pending.keys.first;
        final p = _pending.remove(userId)!;
        try {
          if (p.isEmpty) {
            await (_db.delete(_db.userCarts)
                  ..where((c) => c.userId.equals(userId)))
                .go();
          } else {
            await _db.into(_db.userCarts).insertOnConflictUpdate(
                  UserCartsCompanion.insert(
                    userId: Value(userId),
                    cart: Value(jsonEncode(orderToSnapshot(p.cart))),
                    held: Value(
                        jsonEncode(p.held.map(orderToSnapshot).toList())),
                    updatedAt: Value(DateTime.now()),
                  ),
                );
          }
        } catch (e) {
          Logger.instance.error('Cart not saved for user $userId: $e');
        }
      }
    } finally {
      _writing = false;
    }
  }

  Future<void> _restore(int userId, int generation) async {
    try {
      final row = await (_db.select(_db.userCarts)
            ..where((c) => c.userId.equals(userId)))
          .getSingleOrNull();
      if (row == null || generation != _generation) return;
      var cart = row.cart == null
          ? CurrentOrder()
          : orderFromSnapshot(
              Map<String, dynamic>.from(jsonDecode(row.cart!) as Map));
      final held = row.held == null
          ? <CurrentOrder>[]
          : (jsonDecode(row.held!) as List)
              .map((e) =>
                  orderFromSnapshot(Map<String, dynamic>.from(e as Map)))
              .toList();
      cart = await _refreshSaved(cart);
      if (generation != _generation) return;

      final onScreen = _ref.read(orderProvider);
      final heldNow = _ref.read(heldOrdersProvider);
      if (onScreen.items.isEmpty && heldNow.isEmpty) {
        _apply(cart, held);
      } else {
        // Something reached the screen first (a tap during the read, or the
        // update restart putting the cart back). Keep it, and put what was on
        // disk beside it rather than over it.
        final seen = {
          _key(onScreen),
          for (final h in heldNow) _key(h),
        };
        final extra = [
          if (cart.items.isNotEmpty && !seen.contains(_key(cart))) cart,
          for (final h in held)
            if (!seen.contains(_key(h))) h,
        ];
        if (extra.isNotEmpty) {
          _ref
              .read(heldOrdersProvider.notifier)
              .update((list) => [...list, ...extra]);
        }
      }
      Logger.instance.info('Cart restored for user $userId '
          '(${cart.items.length} line(s), ${held.length} held)');
    } catch (e) {
      Logger.instance.error('Cart restore failed for user $userId: $e');
    }
  }

  /// A saved order on disk may have moved since (another till, the waiter
  /// app). Only its unsaved work is worth bringing back, on top of what the
  /// database says now.
  Future<CurrentOrder> _refreshSaved(CurrentOrder cart) async {
    final orderId = cart.orderId;
    if (orderId == null) return cart;
    if (!cart.hasUnsavedChanges) return CurrentOrder();
    final fresh =
        await _ref.read(orderRepositoryProvider).getOrderById(orderId);
    if (fresh == null) return cart;
    return mergeUnsavedOnto(fresh, cart);
  }

  void _apply(CurrentOrder cart, List<CurrentOrder> held) {
    _applying = true;
    try {
      _ref.read(orderProvider.notifier).loadOrder(cart);
      _ref.read(heldOrdersProvider.notifier).state = held;
    } finally {
      _applying = false;
    }
  }

  static String _key(CurrentOrder o) => jsonEncode(orderToSnapshot(o));
}

/// [kept]'s unsaved work (new lines, quantities moved off the saved ones)
/// laid on top of [fresh], the order as the database has it now.
CurrentOrder mergeUnsavedOnto(CurrentOrder fresh, CurrentOrder kept) {
  final byId = {
    for (final i in kept.items)
      if (i.id != null) i.id!: i,
  };
  final items = [
    for (final f in fresh.items)
      if (byId[f.id] case final k?
          when f.ticketId == null &&
              k.savedQuantity != null &&
              (k.quantity - k.savedQuantity!).abs() > 0.0001)
        f.copyWith(quantity: f.quantity + (k.quantity - k.savedQuantity!))
      else
        f,
    for (final i in kept.items)
      if (i.id == null) i,
  ];
  return fresh.copyWith(items: items);
}

class _Payload {
  _Payload(this.cart, this.held);
  final CurrentOrder cart;
  final List<CurrentOrder> held;

  bool get isEmpty => cart.items.isEmpty && held.isEmpty;
}

/// Started at the app root (main.dart) so it sees every sign-in and sign-out.
final cartPersistenceProvider = Provider<CartPersistenceService>((ref) {
  final service = CartPersistenceService(ref);
  ref.listen<CurrentUser?>(
    currentUserProvider,
    (prev, next) => service.onUserChanged(prev?.id, next?.id),
    fireImmediately: true,
  );
  ref.listen<CurrentOrder>(orderProvider, (_, __) => service.onCartChanged());
  ref.listen<List<CurrentOrder>>(
      heldOrdersProvider, (_, __) => service.onCartChanged());
  return service;
});
