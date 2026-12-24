import 'package:drift/drift.dart';

/// Each user's cart and held carts, written on every change.
///
/// The cart used to live only in memory: closing the app, pulling the plug
/// or logging out emptied it without a trace. Now what is on screen is on
/// disk the moment it is typed, and belongs to the user who typed it — they
/// get it back at their next login, and nobody else sees it.
///
/// [cart] and [held] are `order_snapshot.dart` JSON. Local only.
class UserCarts extends Table {
  IntColumn get userId => integer()();
  TextColumn get cart => text().nullable()();
  TextColumn get held => text().nullable()();
  DateTimeColumn get updatedAt =>
      dateTime().clientDefault(() => DateTime.now())();

  @override
  Set<Column> get primaryKey => {userId};
}
