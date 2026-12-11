import 'package:drift/drift.dart';

/// Local copy of the back office's sales channels (docs/SALES_CHANNELS_CONTRACT.md).
/// Replaced whole by every pull: a channel absent from the pull is deleted.
/// Orders keep their own name snapshot, so deleting a row here never blanks
/// an old receipt. The row class is renamed: `SalesChannel` is the pricing
/// model in domain/models/sales_channel.dart.
@DataClassName('SalesChannelRow')
class SalesChannels extends Table {
  IntColumn get id => integer()();
  TextColumn get code => text()();
  TextColumn get name => text()();
  TextColumn get color => text().nullable()();
  TextColumn get orderType => text().nullable()();
  TextColumn get adjustMode => text().withDefault(const Constant('NONE'))();
  RealColumn get adjustValue => real().withDefault(const Constant(0))();
  RealColumn get roundingStep => real().nullable()();
  TextColumn get roundingMode =>
      text().withDefault(const Constant('NEAREST'))();
  BoolColumn get adjustModifiers =>
      boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

/// A channel's explicit price for one product (variantId null) or one exact
/// variant. Replaced as a whole per channel on every pull.
@DataClassName('SalesChannelPriceRow')
class SalesChannelPrices extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get channelId => integer()();
  IntColumn get productId => integer()();
  IntColumn get variantId => integer().nullable()();
  RealColumn get price => real()();
}
