import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../domain/models/a_suivre.dart';
import '../domain/models/order_models.dart';
import '../providers/database_providers.dart';
import '../providers/order_provider.dart';
import '../providers/settings_provider.dart';
import 'printing_service.dart';

/// What a Suite or a Réclame did, for the cashier's toast.
enum FollowOutcome {
  /// The order is not saved yet: the kitchen has nothing to release or chase.
  notSaved,

  /// Suite with no à-suivre line still waiting.
  nothingWaiting,

  /// Réclame with nothing left in the kitchen.
  nothingInKitchen,

  done,
}

/// The two calls a server makes to the kitchen about an order already sent:
/// "Suite" (start the à-suivre lines) and "Réclame" (the table is waiting).
class FollowService {
  FollowService(this._ref);

  final Ref _ref;
  final _logger = Logger.instance;

  /// Release the waiting à-suivre lines of [cart]'s order and print them on a
  /// SUITE ticket. Returns the outcome and how many lines went.
  Future<(FollowOutcome, int)> suite(CurrentOrder cart) async {
    final orderId = cart.orderId;
    if (orderId == null) return (FollowOutcome.notSaved, 0);

    final repo = _ref.read(orderRepositoryProvider);
    final ids = (await repo.releaseFollowLines(orderId)).toSet();
    if (ids.isEmpty) return (FollowOutcome.nothingWaiting, 0);
    _ref
        .read(orderProvider.notifier)
        .markFollowReleased(ids, DateTime.now());

    final order = await repo.getOrderById(orderId);
    if (order != null) {
      final lines = [
        for (final i in order.items)
          if (i.id != null && ids.contains(i.id)) i
      ];
      unawaited(_print(order, lines, KdsPrintPurpose.suite));
    }
    return (FollowOutcome.done, ids.length);
  }

  /// Chase what the kitchen still has of [cart]'s order: stamp the order for
  /// the kitchen screens and print a RÉCLAME ticket.
  Future<(FollowOutcome, int)> reclame(CurrentOrder cart) async {
    final orderId = cart.orderId;
    if (orderId == null) return (FollowOutcome.notSaved, 0);

    final repo = _ref.read(orderRepositoryProvider);
    final order = await repo.getOrderById(orderId);
    if (order == null) return (FollowOutcome.notSaved, 0);
    final lines = reclameLines(order.items, _ref.read(settingsProvider));
    if (lines.isEmpty) return (FollowOutcome.nothingInKitchen, 0);

    await repo.markReclaimed(orderId);
    unawaited(_print(order, lines, KdsPrintPurpose.reclame));
    return (FollowOutcome.done, lines.length);
  }

  /// Off the cashier's path, like every other kitchen print: the job queues
  /// behind anything already printing and logs its own failures.
  Future<void> _print(
      CurrentOrder order, List<OrderItem> lines, KdsPrintPurpose purpose) async {
    try {
      final printing = _ref.read(printingServiceProvider);
      if (!printing.config.kdsEnabled) return;
      await printing.printKdsTicket(
        order: order.copyWith(items: lines),
        cashierName: _ref.read(currentUserProvider)?.firstName,
        mode: KdsPrintMode.full,
        purpose: purpose,
      );
    } catch (e) {
      _logger.error('${purpose.name} kitchen ticket failed: $e');
    }
  }
}

final followServiceProvider = Provider<FollowService>(FollowService.new);
