import 'package:drift/drift.dart';

class Kiosks extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();

  @override
  Set<Column> get primaryKey => {id};
  TextColumn get description => text().nullable()();
  TextColumn get ip => text().nullable()();
  IntColumn get port => integer().nullable()();
  TextColumn get location => text().nullable()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  /// Pairing (docs/KIOSK_API.md §4.2): the id the kiosk generated on install,
  /// and the sha-256 of the token it was given. The token itself is never
  /// stored; null [tokenHash] = not paired (or unpaired).
  TextColumn get deviceId => text().nullable()();
  TextColumn get tokenHash => text().nullable()();
  TextColumn get platform => text().nullable()();
  TextColumn get appVersion => text().nullable()();
  DateTimeColumn get pairedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().clientDefault(() => DateTime.now())();
  DateTimeColumn get updatedAt => dateTime().clientDefault(() => DateTime.now())();
}

