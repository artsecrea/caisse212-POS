import '../data/database/app_database.dart';
import '../domain/models/order_models.dart';
import '../utils/zero_price_tva.dart';

/// The unit TVA for [item] once its price is overridden to [price], or null
/// to keep the line's TVA as it is.
///
/// A new price on an open-price line (priced 0 in the catalogue) changes the
/// TVA inside it, when the admin set a zero-price rate. The line no longer
/// knows its catalogue price, so ask the catalogue. Shared by the order
/// panel's edit dialog and the remote cart's `set_price`, so the two cannot
/// tax the same override differently.
Future<double?> overrideUnitTva(AppDatabase db, OrderItem item, double price,
    {required double zeroPriceRate}) async {
  if (price < 0 || zeroPriceRate <= 0) return null;
  final catalogue = item.variantId != null
      ? await (db.select(db.productVariants)
              ..where((v) => v.id.equals(item.variantId!)))
            .getSingleOrNull()
            .then((v) => v == null ? null : (v.price, v.tvaAmount))
      : await (db.select(db.products)
              ..where((p) => p.id.equals(item.productId)))
            .getSingleOrNull()
            .then((p) => p == null ? null : (p.finalPrice, p.tvaAmount));
  if (catalogue == null) return null;
  return lineUnitTva(
    catalogPrice: catalogue.$1,
    catalogTva: catalogue.$2,
    unitPrice: price,
    zeroPriceRate: zeroPriceRate,
  );
}
