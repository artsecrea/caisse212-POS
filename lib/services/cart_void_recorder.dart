import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../data/database/app_database.dart';
import '../domain/models/order_models.dart';
import '../providers/database_providers.dart';
import '../providers/held_orders_provider.dart';
import '../providers/settings_provider.dart';
import '../providers/staff_id_provider.dart';
import 'cart_lock.dart';
import 'permission_service.dart';

/// Who did a cart change, and where it belongs in the X/Z.
class CartVoidContext {
  final int? userId;
  final int? actorId;
  final String? actorName;
  final int? sessionId;
  final int? zId;

  const CartVoidContext({
    this.userId,
    this.actorId,
    this.actorName,
    this.sessionId,
    this.zId,
  });
}

/// Writes one [CartVoidEvent] as `cart_voids` rows, one per line.
Future<void> writeCartVoid(
  AppDatabase db,
  CartVoidEvent event,
  CartVoidContext ctx, {
  DateTime? at,
}) async {
  if (event.lines.isEmpty) return;
  final when = at ?? DateTime.now();
  await db.batch((b) => b.insertAll(db.cartVoids, [
        for (final l in event.lines)
          CartVoidsCompanion.insert(
            createdAt: Value(when),
            kind: event.kind.code,
            isUndo: Value(event.undo),
            userId: Value(ctx.userId),
            actorId: Value(ctx.actorId),
            actorName: Value(ctx.actorName),
            approvedById: Value(event.approval?.approverId),
            approvedByName: Value(event.approval?.approverName),
            sessionId: Value(ctx.sessionId),
            zId: Value(ctx.zId),
            orderId: Value(event.orderId),
            orderCode: Value(event.orderCode),
            productId: Value(l.productId),
            productName: Value(l.productName),
            variantName: Value(l.variantName),
            quantity: Value(l.quantity),
            unitPrice: Value(l.unitPrice),
            amount: l.amount,
          ),
      ]));
}

/// The app's [CartGuardHooks]: the lock settings, the permissions of whoever
/// is working the till, and the database.
class RefCartGuardHooks implements CartGuardHooks {
  RefCartGuardHooks(this._ref);

  final Ref _ref;

  @override
  CartLockPolicy get policy {
    final s = _ref.read(settingsProvider);
    return CartLockPolicy(
      enabled: s.cartLockEnabled,
      undoSeconds: s.cartUndoEnabled ? s.cartUndoSeconds : 0,
    );
  }

  @override
  bool hasPermission(String permission) =>
      _ref.read(permissionServiceProvider).hasPermission(permission);

  @override
  DateTime now() => DateTime.now();

  @override
  void park(CurrentOrder cart) {
    _ref.read(heldOrdersProvider.notifier).update((list) => [...list, cart]);
  }

  @override
  void record(CartVoidEvent event) {
    final account = _ref.read(currentUserProvider);
    final actor = _ref.read(effectiveUserProvider);
    final ctx = CartVoidContext(
      userId: account?.id,
      actorId: actor?.id,
      actorName: actor?.effectiveDisplayName,
      sessionId: _ref.read(currentSessionProvider)?.id,
      zId: _ref.read(currentZProvider)?.id,
    );
    // Off the tap's path: the cashier must not wait on a write, and a failed
    // write must not undo a change that was allowed.
    writeCartVoid(_ref.read(databaseProvider), event, ctx).catchError(
        (Object e) => Logger.instance.error('Cart void not recorded: $e'));
  }
}
