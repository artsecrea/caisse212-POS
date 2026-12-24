import 'package:drift/drift.dart' hide Component;

import '../../data/database/app_database.dart';
import '../../domain/models/component_rules.dart';
import '../../providers/database_providers.dart'
    show loadComponentGroupRules, scopedCategories, scopedProducts;
import 'kiosk_profile.dart' show kioskVersionOf;

/// The menu a kiosk shows, built by the till so the kiosk never re-implements
/// its rules (docs/KIOSK_API.md §4.4).
///
/// Two versions, because they move at very different rates and cost very
/// different amounts to follow:
/// * [version] covers everything but availability: a new price, product or
///   option rule. The kiosk reloads the bundle, on idle only.
/// * [availabilityVersion] covers the "86" flags alone. The kiosk greys items
///   out at once, mid-order included, from the small `/availability` answer.
class KioskCatalogue {
  /// The bundle without availability flags (what [version] hashes).
  final Map<String, dynamic> structure;
  final String version;
  final Set<int> unavailableProductIds;
  final String availabilityVersion;

  /// Every product id the kiosk is shown, for the order checks.
  final Set<int> productIds;

  const KioskCatalogue({
    required this.structure,
    required this.version,
    required this.unavailableProductIds,
    required this.availabilityVersion,
    required this.productIds,
  });

  /// The ETag: either version moving makes the cached copy stale.
  String get etag => '"$version.$availabilityVersion"';

  /// The `GET /kiosk/v1/catalogue` body: the structure with each product's
  /// `available` flag put back.
  Map<String, dynamic> body() => {
        'version': version,
        'availabilityVersion': availabilityVersion,
        'generatedAt': DateTime.now().toIso8601String(),
        'categories': structure['categories'],
        'products': [
          for (final p in (structure['products'] as List).cast<Map<String, dynamic>>())
            {...p, 'available': !unavailableProductIds.contains(p['id'])},
        ],
      };

  Map<String, dynamic> availability() => {
        'catalogueVersion': version,
        'availabilityVersion': availabilityVersion,
        'unavailableProductIds': unavailableProductIds.toList()..sort(),
      };
}

/// Reads the catalogue the way the till's own grid and product dialog do:
/// active rows only, the terminal's category scope, link prices over component
/// prices, product overrides merged over group defaults
/// ([loadComponentGroupRules], the picker's own resolution).
///
/// Left out on purpose:
/// * products outside an active category (the kiosk navigates by category);
/// * serial-tracked products ([buildRemoteLine] refuses them anywhere but the
///   till) and plannable ones (bookings, not food).
Future<KioskCatalogue> buildKioskCatalogue(AppDatabase db,
    {List<int>? scope}) async {
  final categories = scopedCategories(
    await (db.select(db.categories)
          ..where((c) => c.isActive.equals(true))
          ..orderBy([(c) => OrderingTerm(expression: c.displayOrder)]))
        .get(),
    scope,
  );
  final categoryIds = {for (final c in categories) c.id};

  final products = scopedProducts(
    await (db.select(db.products)
          ..where((p) => p.isActive.equals(true))
          ..orderBy([(p) => OrderingTerm(expression: p.name)]))
        .get(),
    scope,
  )
      .where((p) =>
          p.categoryId != null &&
          categoryIds.contains(p.categoryId) &&
          !p.isSerialTracked &&
          !p.isPlannable)
      .toList();
  final productIds = {for (final p in products) p.id};

  final variants = productIds.isEmpty
      ? const <ProductVariant>[]
      : await (db.select(db.productVariants)
            ..where((v) => v.productId.isIn(productIds))
            ..where((v) => v.isActive.equals(true))
            ..where((v) => v.isSerialTracked.equals(false)))
          .get();
  final variantIds = {for (final v in variants) v.id};
  final attributeRows = variantIds.isEmpty
      ? const <VariantAttributeValue>[]
      : await (db.select(db.variantAttributeValues)
            ..where((a) => a.variantId.isIn(variantIds))
            ..orderBy([(a) => OrderingTerm(expression: a.id)]))
          .get();
  final attributesOf = <int, List<VariantAttributeValue>>{};
  for (final a in attributeRows) {
    attributesOf.putIfAbsent(a.variantId, () => []).add(a);
  }
  final variantsOf = <int, List<ProductVariant>>{};
  for (final v in variants) {
    variantsOf.putIfAbsent(v.productId, () => []).add(v);
  }

  final links = productIds.isEmpty
      ? const <ProductComponent>[]
      : await (db.select(db.productComponents)
            ..where((l) => l.productId.isIn(productIds)))
          .get();
  final componentIds = {for (final l in links) l.componentId};
  final components = componentIds.isEmpty
      ? const <Component>[]
      : await (db.select(db.components)
            ..where((c) => c.id.isIn(componentIds))
            ..where((c) => c.isActive.equals(true)))
          .get();
  final componentById = {for (final c in components) c.id: c};
  final linksOf = <int, List<ProductComponent>>{};
  for (final l in links) {
    if (!componentById.containsKey(l.componentId)) continue;
    linksOf.putIfAbsent(l.productId, () => []).add(l);
  }

  final productJson = <Map<String, dynamic>>[];
  final unavailable = <int>{};
  for (final p in products) {
    if (!p.isAvailable) unavailable.add(p.id);
    final productVariants = p.isVariant ? (variantsOf[p.id] ?? const []) : const <ProductVariant>[];
    // A variant product with no sellable variant cannot be ordered at all.
    if (p.isVariant && productVariants.isEmpty) continue;

    final rules = (linksOf[p.id]?.isNotEmpty ?? false)
        ? await loadComponentGroupRules(db, p.id)
        : const <int?, ComponentGroupRule>{};

    productJson.add({
      'id': p.id,
      'categoryId': p.categoryId,
      'name': p.name,
      if (_text(p.description) != null) 'description': _text(p.description),
      if (_text(p.imageUrl) != null) 'imageUrl': _text(p.imageUrl),
      if (_text(p.color) != null) 'color': _text(p.color),
      'price': _money(p.finalPrice),
      // TTC before the catalogue discount, for the struck-through price.
      if (p.discountAmount > 0) 'originalPrice': _money(p.finalPrice + p.discountAmount),
      'tvaAmount': _money(p.tvaAmount),
      if (p.preparingDuration != null && p.preparingDuration! > 0)
        'prepMinutes': p.preparingDuration,
      if (productVariants.isNotEmpty)
        'variants': _variantsJson(productVariants, attributesOf),
      'componentGroups': _groupsJson(linksOf[p.id] ?? const [], componentById, rules),
    });
  }

  final structure = <String, dynamic>{
    'categories': [
      for (var i = 0; i < categories.length; i++)
        {
          'id': categories[i].id,
          'name': categories[i].name,
          if (_text(categories[i].description) != null)
            'description': _text(categories[i].description),
          if (_text(categories[i].imageUrl) != null)
            'imageUrl': _text(categories[i].imageUrl),
          if (_text(categories[i].color) != null) 'color': _text(categories[i].color),
          // The scope may reorder categories, so the position is the order.
          'displayOrder': i,
        },
    ],
    'products': productJson,
  };
  final unavailableSorted = unavailable.toList()..sort();
  return KioskCatalogue(
    structure: structure,
    version: kioskVersionOf(structure),
    unavailableProductIds: unavailable,
    availabilityVersion: kioskVersionOf(unavailableSorted),
    productIds: {for (final p in productJson) p['id'] as int},
  );
}

Map<String, dynamic> _variantsJson(List<ProductVariant> variants,
    Map<int, List<VariantAttributeValue>> attributesOf) {
  // Attribute groups in first-seen order, values likewise, so "Taille:
  // Simple, Double" reads the way the back office entered it.
  final groups = <String, List<String>>{};
  for (final v in variants) {
    for (final a in attributesOf[v.id] ?? const <VariantAttributeValue>[]) {
      final name = _text(a.attributeName);
      final value = _text(a.value);
      if (name == null || value == null) continue;
      final values = groups.putIfAbsent(name, () => []);
      if (!values.contains(value)) values.add(value);
    }
  }
  return {
    'attributeGroups': [
      for (final e in groups.entries) {'name': e.key, 'values': e.value},
    ],
    'items': [
      for (final v in variants)
        {
          'id': v.id,
          'name': v.name,
          'attributes': {
            for (final a in attributesOf[v.id] ?? const <VariantAttributeValue>[])
              if (_text(a.attributeName) != null && _text(a.value) != null)
                _text(a.attributeName)!: _text(a.value)!,
          },
          'price': _money(v.price),
          'tvaAmount': _money(v.tvaAmount),
          if (_text(v.imageUrl) != null) 'imageUrl': _text(v.imageUrl),
        },
    ],
  };
}

List<Map<String, dynamic>> _groupsJson(
  List<ProductComponent> links,
  Map<int, Component> componentById,
  Map<int?, ComponentGroupRule> rules,
) {
  final byGroup = <int?, List<ProductComponent>>{};
  for (final l in links) {
    byGroup.putIfAbsent(componentById[l.componentId]!.componentGroupId, () => []).add(l);
  }
  final groupIds = byGroup.keys.toList()
    ..sort((a, b) {
      final ra = rules[a]?.displayOrder ?? 9999;
      final rb = rules[b]?.displayOrder ?? 9999;
      return ra != rb ? ra.compareTo(rb) : (a ?? 1 << 30).compareTo(b ?? 1 << 30);
    });
  return [
    for (final gid in groupIds)
      _groupJson(gid, rules[gid] ?? const ComponentGroupRule(groupId: null, name: ''),
          byGroup[gid]!, componentById),
  ];
}

Map<String, dynamic> _groupJson(int? groupId, ComponentGroupRule rule,
    List<ProductComponent> links, Map<int, Component> componentById) {
  final sorted = [...links]..sort((a, b) {
      final ca = componentById[a.componentId]!;
      final cb = componentById[b.componentId]!;
      return ca.displayOrder != cb.displayOrder
          ? ca.displayOrder.compareTo(cb.displayOrder)
          : ca.name.compareTo(cb.name);
    });
  return {
    // Absent for the bucket of components that belong to no group.
    if (groupId != null) 'id': groupId,
    'name': rule.name,
    if (_text(rule.color) != null) 'color': _text(rule.color),
    'selectionType': selectionTypeToApi(rule.selectionType),
    'minSelection': rule.minSelection,
    if (rule.maxSelection != null) 'maxSelection': rule.maxSelection,
    'freeQuantity': rule.freeQuantity,
    if (rule.visibleWhenComponentIds.isNotEmpty)
      'visibleWhenComponentIds': rule.visibleWhenComponentIds,
    'components': [
      for (final l in sorted)
        {
          'id': l.componentId,
          'name': componentById[l.componentId]!.name,
          if (_text(componentById[l.componentId]!.imageUrl) != null)
            'imageUrl': _text(componentById[l.componentId]!.imageUrl),
          'price': _money(l.defaultPrice ?? componentById[l.componentId]!.price),
          'defaultQuantity': l.defaultQuantity,
          if (l.chargeOnRemoval) 'chargeOnRemoval': true,
        },
    ],
  };
}

String? _text(String? s) => (s == null || s.trim().isEmpty) ? null : s.trim();

double _money(double v) => (v * 100).roundToDouble() / 100;
