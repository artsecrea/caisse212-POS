import 'package:drift/drift.dart' show BooleanExpressionOperators;

import '../data/database/app_database.dart';
import '../domain/models/component_rules.dart';
import '../domain/models/order_models.dart';
import '../domain/models/sales_channel.dart';
import '../providers/database_providers.dart' show loadComponentGroupRules;
import '../utils/zero_price_tva.dart';
import 'sales_channel_pricing.dart';

/// A remote cart action refused with one of bms's codes
/// (docs/CART_PROTECTION_CONTRACT.md). [message] is the plain reason the
/// owner's app shows.
class RemoteCartError implements Exception {
  final String code;
  final String message;

  /// For NEEDS_INPUT: TABLE, WAITER, CUSTOMER or ADDRESS.
  final String? missing;

  const RemoteCartError(this.code, this.message, {this.missing});

  @override
  String toString() => message;
}

/// One option a product offers, priced on the ticket's channel.
class CatalogOption {
  final int componentId;
  final String name;
  final int? groupId;
  final double price;
  final int defaultQuantity;
  final bool chargeOnRemoval;

  const CatalogOption({
    required this.componentId,
    required this.name,
    this.groupId,
    required this.price,
    this.defaultQuantity = 0,
    this.chargeOnRemoval = false,
  });
}

/// The line `add_item` puts on the cart, priced and checked exactly as the
/// till's product dialog would: catalogue price on the ticket's channel, the
/// variant's own price, every option group's rules (conditional groups,
/// minimum, maximum, free allowance) and charged removals of defaults.
///
/// [options] null = nothing chosen: the product's defaults, and
/// OPTIONS_REQUIRED if a required group is left empty. A list = the full
/// selection; a default left out of it is a removal.
///
/// Pure: [loadRemoteLine] reads the catalogue and calls this.
OrderItem buildRemoteLine({
  required Product product,
  ProductVariant? variant,
  required List<CatalogOption> catalogue,
  required Map<int?, ComponentGroupRule> rules,
  required double quantity,
  String? note,
  List<({int componentId, int quantity})>? options,
  SalesChannel? channel,
  double zeroPriceRate = 0,
}) {
  if (!product.isAvailable) {
    throw RemoteCartError('INVALID', '${product.name} is unavailable');
  }
  if (product.isSerialTracked) {
    throw RemoteCartError('INVALID',
        '${product.name} is serial-tracked: add it on the till');
  }
  if (product.isVariant && variant == null) {
    throw RemoteCartError('INVALID', 'variantId is required for ${product.name}');
  }

  final byId = {for (final o in catalogue) o.componentId: o};
  final selected = <int, int>{};
  if (options == null) {
    for (final o in catalogue) {
      if (o.defaultQuantity > 0) selected[o.componentId] = o.defaultQuantity;
    }
  } else {
    for (final pick in options) {
      final o = byId[pick.componentId];
      if (o == null) {
        throw RemoteCartError('INVALID',
            'option ${pick.componentId} is not offered for ${product.name}');
      }
      if (pick.quantity < 0) {
        throw RemoteCartError('INVALID', 'option quantity must be 0 or more');
      }
      if (pick.quantity == 0) continue;
      selected[pick.componentId] =
          (selected[pick.componentId] ?? 0) + pick.quantity;
    }
  }

  final groupOf = {for (final o in catalogue) o.componentId: o.groupId};
  final visible = visibleGroupIds(
    rules: rules,
    groupOfComponent: groupOf,
    selectedComponentIds: selected.keys.toSet(),
  );
  for (final id in selected.keys) {
    if (!visible.contains(groupOf[id])) {
      throw RemoteCartError('INVALID',
          '${byId[id]!.name} is not available with the options chosen');
    }
  }

  // Each visible group against its rule. Every empty required group is named
  // at once, so the app can ask for all of them.
  final byGroup = <int?, List<CatalogOption>>{};
  for (final o in catalogue) {
    byGroup.putIfAbsent(o.groupId, () => []).add(o);
  }
  List<ComponentPick> picksOf(List<CatalogOption> members) => [
        for (final o in members)
          if ((selected[o.componentId] ?? 0) > 0)
            ComponentPick(
              componentId: o.componentId,
              quantity: selected[o.componentId]!,
              unitPrice: o.price,
            ),
      ];
  final missing = <String>[];
  for (final entry in byGroup.entries) {
    final rule = rules[entry.key];
    if (rule == null || !visible.contains(entry.key)) continue;
    final problem = validateGroup(rule, picksOf(entry.value));
    if (problem == null) continue;
    final name = rule.name.isEmpty ? 'options' : rule.name;
    if (problem.problem == GroupProblem.tooFew) {
      missing.add('$name (at least ${rule.minSelection})');
    } else {
      throw RemoteCartError('INVALID',
          '$name: at most ${rule.maxSelection} (${problem.selected})');
    }
  }
  if (missing.isNotEmpty) {
    throw RemoteCartError(
        'OPTIONS_REQUIRED', 'options required: ${missing.join(', ')}');
  }

  // Billed rows, each group's free allowance spent on its dearest units.
  final components = <OrderItemComponent>[];
  for (final entry in byGroup.entries) {
    if (!visible.contains(entry.key)) continue;
    final lines = allocateFreeAllowance(
        picksOf(entry.value), rules[entry.key]?.freeQuantity ?? 0);
    for (final l in lines) {
      components.add(OrderItemComponent(
        componentId: l.componentId,
        name: byId[l.componentId]!.name,
        quantity: l.quantity,
        price: l.unitPrice,
      ));
    }
  }
  // Defaults taken off that the back office charges for anyway.
  for (final o in catalogue) {
    if (!visible.contains(o.groupId)) continue;
    final candidate = RemovalCandidate(
      componentId: o.componentId,
      defaultQuantity: o.defaultQuantity,
      selectedQuantity: selected[o.componentId] ?? 0,
      unitPrice: o.price,
      chargeOnRemoval: o.chargeOnRemoval,
    );
    if (!candidate.needsExplicitRow || candidate.unitPrice <= 0) continue;
    for (final row in removalRowsFor(candidate)) {
      components.add(OrderItemComponent(
        componentId: row.componentId,
        name: o.name,
        quantity: row.quantity,
        price: row.price,
        removalCharge: row.removalCharge,
      ));
    }
  }

  final catalogPrice = variant?.price ?? product.finalPrice;
  final catalogTva = variant?.tvaAmount ?? product.tvaAmount;
  final price = channelUnitPrice(channel,
      productId: product.id, variantId: variant?.id, base: catalogPrice);
  return OrderItem(
    productId: product.id,
    productName: product.name,
    variantId: variant?.id,
    variantName: variant?.name,
    imageUrl: variant?.imageUrl ?? product.imageUrl,
    finalPrice: price,
    quantity: quantity,
    components: components,
    tva: lineUnitTva(
      catalogPrice: price,
      catalogTva: scaledTva(base: catalogPrice, baseTva: catalogTva, price: price),
      unitPrice: price,
      zeroPriceRate: zeroPriceRate,
    ),
    discount: product.discountAmount,
    note: (note == null || note.trim().isEmpty) ? null : note.trim(),
    unitName: product.unitName,
  );
}

/// Reads what [buildRemoteLine] needs from the catalogue, the same rows the
/// product dialog reads (active options only, link price over component
/// price, the ticket's channel applied to options when it adjusts them).
Future<OrderItem> loadRemoteLine(
  AppDatabase db, {
  required int productId,
  int? variantId,
  required double quantity,
  String? note,
  List<({int componentId, int quantity})>? options,
  SalesChannel? channel,
  double zeroPriceRate = 0,
}) async {
  final product = await (db.select(db.products)
        ..where((p) => p.id.equals(productId)))
      .getSingleOrNull();
  if (product == null) {
    throw RemoteCartError('PRODUCT_NOT_FOUND', 'no product $productId');
  }
  ProductVariant? variant;
  if (variantId != null) {
    variant = await (db.select(db.productVariants)
          ..where((v) => v.id.equals(variantId) & v.productId.equals(productId)))
        .getSingleOrNull();
    if (variant == null) {
      throw RemoteCartError(
          'PRODUCT_NOT_FOUND', 'no variant $variantId on product $productId');
    }
  }
  final links = await (db.select(db.productComponents)
        ..where((l) => l.productId.equals(productId)))
      .get();
  final components = links.isEmpty
      ? const <Component>[]
      : await (db.select(db.components)
            ..where((c) => c.id.isIn(links.map((l) => l.componentId)))
            ..where((c) => c.isActive.equals(true)))
          .get();
  final linkOf = {for (final l in links) l.componentId: l};
  final catalogue = [
    for (final c in components)
      CatalogOption(
        componentId: c.id,
        name: c.name,
        groupId: c.componentGroupId,
        price: channelOptionPrice(
            channel, linkOf[c.id]!.defaultPrice ?? c.price),
        defaultQuantity: linkOf[c.id]!.defaultQuantity,
        chargeOnRemoval: linkOf[c.id]!.chargeOnRemoval,
      ),
  ];
  return buildRemoteLine(
    product: product,
    variant: variant,
    catalogue: catalogue,
    rules: await loadComponentGroupRules(db, productId),
    quantity: quantity,
    note: note,
    options: options,
    channel: channel,
    zeroPriceRate: zeroPriceRate,
  );
}
