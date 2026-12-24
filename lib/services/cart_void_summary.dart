import '../data/database/app_database.dart';
import 'cart_lock.dart';

/// One person's line in the X/Z band: how many changes, worth how much.
class CartVoidActorRow {
  final String name;
  final int count;
  final double amount;

  const CartVoidActorRow(this.name, this.count, this.amount);
}

/// The X/Z band "Annulations avant enregistrement": money taken off carts
/// before it was saved, and off totals by discounts and prices, per person.
///
/// Read from `cart_voids` (see `services/cart_lock.dart`). Unlike the
/// cancellations band it is NOT subtracted from anything: none of this money
/// was ever in a sale. It is what was shown to a customer and then not rung.
class CartVoidSummary {
  const CartVoidSummary({
    this.count = 0,
    this.amount = 0,
    this.articlesAmount = 0,
    this.reductionsAmount = 0,
    this.undoCount = 0,
    this.undoAmount = 0,
    this.approvedAmount = 0,
    this.byActor = const [],
  });

  /// Rows: one per article taken off, one per order-level reduction.
  final int count;
  final double amount;

  /// Articles taken off (lines removed, quantities lowered, carts emptied or
  /// replaced).
  final double articlesAmount;

  /// Charged less (discounts, prices, channel, delivery fee).
  final double reductionsAmount;

  /// Of which: the line just tapped, taken back within the undo window.
  final int undoCount;
  final double undoAmount;

  /// Of which: approved by someone else's PIN / badge / password.
  final double approvedAmount;

  /// Biggest first.
  final List<CartVoidActorRow> byActor;

  bool get isEmpty => count == 0;

  static const empty = CartVoidSummary();

  static CartVoidSummary of(Iterable<CartVoid> rows) {
    var count = 0;
    var amount = 0.0;
    var articles = 0.0;
    var reductions = 0.0;
    var undoCount = 0;
    var undoAmount = 0.0;
    var approved = 0.0;
    final actors = <String, (int, double)>{};
    for (final r in rows) {
      count++;
      amount += r.amount;
      final kind = CartChangeKind.fromCode(r.kind);
      if (kind != null && kind.isArticleRemoval) {
        articles += r.amount;
      } else {
        reductions += r.amount;
      }
      if (r.isUndo) {
        undoCount++;
        undoAmount += r.amount;
      }
      if (r.approvedByName != null) approved += r.amount;
      final name = (r.actorName == null || r.actorName!.isEmpty)
          ? '#${r.actorId ?? r.userId ?? '?'}'
          : r.actorName!;
      final acc = actors[name] ?? (0, 0.0);
      actors[name] = (acc.$1 + 1, acc.$2 + r.amount);
    }
    final byActor = [
      for (final e in actors.entries) CartVoidActorRow(e.key, e.value.$1, e.value.$2),
    ]..sort((a, b) => b.amount.compareTo(a.amount));
    return CartVoidSummary(
      count: count,
      amount: amount,
      articlesAmount: articles,
      reductionsAmount: reductions,
      undoCount: undoCount,
      undoAmount: undoAmount,
      approvedAmount: approved,
      byActor: byActor,
    );
  }

  static Future<CartVoidSummary> forSessions(
      AppDatabase db, List<int> sessionIds) async {
    if (sessionIds.isEmpty) return empty;
    final rows = await (db.select(db.cartVoids)
          ..where((r) => r.sessionId.isIn(sessionIds)))
        .get();
    return of(rows);
  }
}
