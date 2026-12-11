import 'package:drift/drift.dart';

/// Cash taken out of the drawer to pay for something (schema v68). Contract:
/// docs/EXPENSES_CONTRACT.md.
///
/// The till owns these the way it owns orders: the [uuid] is minted here when
/// the expense is entered, offline or not, and is the only identity it ever
/// has — the server upserts by it, so a re-sent batch can never duplicate one.
/// Nothing is ever deleted; a cancel is a status.
class Expenses extends Table {
  TextColumn get uuid => text()();

  /// Bumped by every modify or cancel on this till. The server keeps the
  /// highest version it has seen, which is how offline edits stay ordered.
  IntColumn get version => integer().withDefault(const Constant(1))();

  /// `ACTIVE` or `CANCELED`. Only ACTIVE ones come off the expected cash.
  TextColumn get status => text().withDefault(const Constant('ACTIVE'))();

  /// Always positive.
  RealColumn get amount => real()();

  /// Server id of the category; null = Uncategorized.
  IntColumn get categoryId => integer().nullable()();

  /// The category name the cashier saw, so the row still reads right after the
  /// back office renames or removes it.
  TextColumn get categoryName => text().nullable()();

  /// Required free text — the only thing the cashier sees of an expense.
  TextColumn get note => text()();

  /// The shift it belongs to, and through it the Z. Never changes after entry.
  IntColumn get sessionId => integer().nullable()();
  TextColumn get sessionCode => text().nullable()();
  DateTimeColumn get zDay => dateTime().nullable()();

  IntColumn get createdBy => integer().nullable()();
  DateTimeColumn get createdAt =>
      dateTime().clientDefault(() => DateTime.now())();
  IntColumn get updatedBy => integer().nullable()();
  DateTimeColumn get updatedAt => dateTime().nullable()();

  IntColumn get canceledBy => integer().nullable()();
  DateTimeColumn get canceledAt => dateTime().nullable()();
  TextColumn get cancelReason => text().nullable()();

  /// `PENDING` (needs a push), `SYNCED`, or `REJECTED` (the server refused it
  /// for good; parked with [lastError] and not re-sent).
  TextColumn get syncState => text().withDefault(const Constant('PENDING'))();
  TextColumn get lastError => text().nullable()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {uuid};
}

/// The business's expense categories, cached from `GET /pos/expense-categories`.
///
/// Server-owned: made only in the back office. Replaced whole on every fetch.
/// Archived ones ([active] false) are kept so queued expenses still have a
/// label; the dialog offers only active ones.
class ExpenseCategories extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get active => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}
