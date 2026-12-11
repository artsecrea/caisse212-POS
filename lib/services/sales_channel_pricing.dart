import 'package:drift/drift.dart' hide Component;

import '../data/database/app_database.dart';
import '../domain/models/order_models.dart';
import '../domain/models/sales_channel.dart';

/// House (no-channel) prices of the products and components on a cart, read
/// from the catalogue. The channel price is always derived from these, never
/// from a price already on a line, so switching Glovo → Jumia → Direct does
/// not compound.
class HousePrices {
  /// productId → (price, tva) of the product itself.
  final Map<int, (double, double)> products;

  /// variantId → (price, tva).
  final Map<int, (double, double)> variants;

  /// "productId:componentId" → the component's price on that product.
  final Map<String, double> components;

  const HousePrices({
    this.products = const {},
    this.variants = const {},
    this.components = const {},
  });

  static String componentKey(int productId, int componentId) =>
      '$productId:$componentId';

  (double, double)? lineBase(OrderItem item) => item.variantId != null
      ? variants[item.variantId!]
      : products[item.productId];

  static Future<HousePrices> load(
      AppDatabase db, Iterable<OrderItem> items) async {
    final productIds = items.map((i) => i.productId).toSet();
    final variantIds =
        items.where((i) => i.variantId != null).map((i) => i.variantId!).toSet();
    if (productIds.isEmpty) return const HousePrices();
    final products = await (db.select(db.products)
          ..where((p) => p.id.isIn(productIds)))
        .get();
    final variants = variantIds.isEmpty
        ? const <ProductVariant>[]
        : await (db.select(db.productVariants)
              ..where((v) => v.id.isIn(variantIds)))
            .get();
    final links = await (db.select(db.productComponents)
          ..where((pc) => pc.productId.isIn(productIds)))
        .get();
    final componentIds = links.map((l) => l.componentId).toSet();
    final components = componentIds.isEmpty
        ? const <Component>[]
        : await (db.select(db.components)
              ..where((c) => c.id.isIn(componentIds)))
            .get();
    final componentPrice = {for (final c in components) c.id: c.price};
    return HousePrices(
      products: {for (final p in products) p.id: (p.finalPrice, p.tvaAmount)},
      variants: {for (final v in variants) v.id: (v.price, v.tvaAmount)},
      components: {
        for (final l in links)
          componentKey(l.productId, l.componentId):
              l.defaultPrice ?? componentPrice[l.componentId] ?? 0,
      },
    );
  }
}

/// The unit price of a product on [channel] (null = house price).
double channelUnitPrice(SalesChannel? channel,
        {required int productId, int? variantId, required double base}) =>
    channel == null
        ? base
        : channel.priceFor(
            productId: productId, variantId: variantId, base: base);

/// The price of a component/option on [channel].
double channelOptionPrice(SalesChannel? channel, double base) =>
    channel == null ? base : channel.optionPrice(base);

/// A one-unit line of a plain product (barcode, quick-create), priced on
/// [channel].
OrderItem productLineOnChannel(Product product, SalesChannel? channel) {
  final price =
      channelUnitPrice(channel, productId: product.id, base: product.finalPrice);
  return OrderItem(
    productId: product.id,
    productName: product.name,
    finalPrice: price,
    quantity: 1,
    tva: scaledTva(
        base: product.finalPrice, baseTva: product.tvaAmount, price: price),
    discount: product.discountAmount,
    imageUrl: product.imageUrl,
  );
}

/// The TVA amount for a line re-priced from [base] to [price]. TVA is synced
/// as an amount per unit, so keep the catalogue's rate rather than its amount:
/// a Glovo burger at +20 % carries 20 % more tax.
double scaledTva({
  required double base,
  required double baseTva,
  required double price,
}) {
  if (base <= 0) return baseTva;
  return (baseTva * price / base * 100).roundToDouble() / 100;
}

/// Whether a saved order already has a live payment ticket. The channel
/// cannot change after that.
Future<bool> hasPaymentOn(AppDatabase db, int orderId) async {
  final t = await (db.select(db.tickets)
        ..where((t) => t.orderId.equals(orderId) & t.isCancelled.equals(false))
        ..limit(1))
      .getSingleOrNull();
  return t != null;
}

bool _same(double a, double b) => (a - b).abs() < 0.005;

/// Moves the unpaid lines of a cart from channel [from] to channel [to]
/// (either may be null = house prices).
///
/// A line is re-priced only when its current price is exactly what [from]
/// charges for it today. Anything else was typed by hand, or the catalogue
/// changed while the ticket was open, and the contract says to leave both
/// alone. The same test protects component prices: a free allowance line
/// (price 0) or a hand-priced option stays as it is.
///
/// Paid lines, weighed lines and lines whose product is gone from the
/// catalogue are returned untouched.
List<OrderItem> repriceItems(
  List<OrderItem> items, {
  required SalesChannel? from,
  required SalesChannel? to,
  required HousePrices house,
}) {
  return [
    for (final item in items) _reprice(item, from, to, house),
  ];
}

OrderItem _reprice(
    OrderItem item, SalesChannel? from, SalesChannel? to, HousePrices house) {
  if (item.ticketId != null || item.isWeighedItem) return item;
  final base = house.lineBase(item);
  if (base == null) return item;
  final (basePrice, baseTva) = base;

  var price = item.finalPrice;
  var tva = item.tva;
  final wasPrice = channelUnitPrice(from,
      productId: item.productId, variantId: item.variantId, base: basePrice);
  if (_same(item.finalPrice, wasPrice)) {
    price = channelUnitPrice(to,
        productId: item.productId, variantId: item.variantId, base: basePrice);
    tva = scaledTva(base: basePrice, baseTva: baseTva, price: price);
  }

  final components = [
    for (final c in item.components) _repriceComponent(item, c, from, to, house),
  ];
  return item.copyWith(unitPrice: price, tva: tva, components: components);
}

OrderItemComponent _repriceComponent(OrderItem item, OrderItemComponent c,
    SalesChannel? from, SalesChannel? to, HousePrices house) {
  // A removal charge is worked out again by the server from the quantities;
  // it stays at the house price so the two agree.
  if (c.removalCharge) return c;
  final base =
      house.components[HousePrices.componentKey(item.productId, c.componentId)];
  if (base == null) return c;
  if (!_same(c.price, channelOptionPrice(from, base))) return c;
  return c.copyWith(price: channelOptionPrice(to, base));
}
