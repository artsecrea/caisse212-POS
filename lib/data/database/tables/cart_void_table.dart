import 'package:drift/drift.dart';

/// Money taken off a cart before it was saved — or off its total by a
/// discount, a price, a channel or a fee — with who did it and who approved.
///
/// `removed_order_items` only knows SAVED orders: a line dropped from a basket
/// that was never saved left no trace, which is exactly how a cashier could
/// show a total, take the cash and empty the basket. Every such change lands
/// here instead (see `CartChangeKind` in `services/cart_lock.dart`), lock on
/// or off, and the X/Z prints it per cashier.
///
/// One row per article, or one row per order-level amount ([productName]
/// null). Denormalised on purpose, like `removed_order_items`: the names and
/// prices are snapshotted so a catalogue change cannot rewrite the evidence.
///
/// Local only: feeds the X/Z. Never synced.
class CartVoids extends Table {
  IntColumn get id => integer().autoIncrement()();

  DateTimeColumn get createdAt =>
      dateTime().clientDefault(() => DateTime.now())();

  /// `CartChangeKind.code`.
  TextColumn get kind => text()();

  /// Taken back inside the free-undo window.
  BoolColumn get isUndo => boolean().withDefault(const Constant(false))();

  /// The signed-in account, and the person actually working (the one who
  /// identified at the till in "identify to work" mode, else the account).
  IntColumn get userId => integer().nullable()();
  IntColumn get actorId => integer().nullable()();
  TextColumn get actorName => text().nullable()();

  /// Who approved it with their PIN / badge / password, when the person
  /// working could not do it alone.
  IntColumn get approvedById => integer().nullable()();
  TextColumn get approvedByName => text().nullable()();

  /// Scope for the X/Z, like every other section.
  IntColumn get sessionId => integer().nullable()();
  IntColumn get zId => integer().nullable()();

  /// The saved order the cart was, if it was one.
  IntColumn get orderId => integer().nullable()();
  TextColumn get orderCode => text().nullable()();

  IntColumn get productId => integer().nullable()();
  TextColumn get productName => text().nullable()();
  TextColumn get variantName => text().nullable()();

  RealColumn get quantity => real().withDefault(const Constant(0.0))();
  RealColumn get unitPrice => real().withDefault(const Constant(0.0))();

  /// What came off the total. Positive.
  RealColumn get amount => real()();
}
