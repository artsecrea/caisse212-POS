import 'package:drift/drift.dart' hide Component;

import '../../data/database/app_database.dart';
import '../../domain/models/order_models.dart';
import '../remote_line_builder.dart';
import 'kiosk_profile.dart';

/// One line of a kiosk cart, as the kiosk sends it.
///
/// [components] is the line's FULL selection, defaults the customer kept
/// included. A default left out is a removal: the same contract as
/// [loadRemoteLine], so the till prices a kiosk line exactly as its own
/// product dialog would.
class KioskCartLine {
  final String lineUid;
  final int productId;
  final int? variantId;
  final int quantity;
  final List<({int componentId, int quantity})> components;
  final String? note;

  const KioskCartLine({
    required this.lineUid,
    required this.productId,
    this.variantId,
    required this.quantity,
    this.components = const [],
    this.note,
  });

  static KioskCartLine fromJson(Map<String, dynamic> j, int index) {
    final picks = <({int componentId, int quantity})>[];
    for (final c in (j['components'] as List? ?? const []).whereType<Map>()) {
      final id = (c['componentId'] as num?)?.toInt();
      if (id == null) throw const FormatException('component without componentId');
      picks.add((componentId: id, quantity: (c['quantity'] as num?)?.toInt() ?? 1));
    }
    final productId = (j['productId'] as num?)?.toInt();
    if (productId == null) throw const FormatException('line without productId');
    return KioskCartLine(
      lineUid: (j['lineUid'] as String?)?.trim().isNotEmpty == true
          ? j['lineUid'] as String
          : 'l-${index + 1}',
      productId: productId,
      variantId: (j['variantId'] as num?)?.toInt(),
      quantity: (j['quantity'] as num?)?.toInt() ?? 1,
      components: picks,
      note: j['note'] as String?,
    );
  }
}

class KioskCart {
  final String type;
  final List<KioskCartLine> lines;

  const KioskCart({required this.type, required this.lines});

  /// Throws [FormatException] on a malformed body (a kiosk bug: 400).
  static KioskCart fromJson(Map<String, dynamic> j) {
    final raw = j['lines'];
    if (raw is! List) throw const FormatException('lines must be a list');
    return KioskCart(
      type: (j['type'] as String?)?.toUpperCase() ?? 'TAKE_AWAY',
      lines: [
        for (var i = 0; i < raw.length; i++)
          KioskCartLine.fromJson((raw[i] as Map).cast<String, dynamic>(), i),
      ],
    );
  }
}

class KioskIssue {
  /// Null for an order-level issue.
  final String? lineUid;
  final String code;
  final Map<String, dynamic> details;

  const KioskIssue(this.lineUid, this.code, [this.details = const {}]);

  Map<String, dynamic> toJson() => {'lineUid': lineUid, 'code': code, ...details};
}

class KioskPricedLine {
  final KioskCartLine line;
  final OrderItem item;

  const KioskPricedLine(this.line, this.item);

  Map<String, dynamic> toJson() => {
        'lineUid': line.lineUid,
        'productId': item.productId,
        if (item.variantId != null) 'variantId': item.variantId,
        'name': item.displayName,
        'quantity': line.quantity,
        'unitPrice': kioskMoney(item.finalPrice + item.componentTotal),
        'total': kioskMoney(item.totalPrice),
        'tvaAmount': kioskMoney(item.totalTva),
        'components': [
          for (final c in item.components)
            {
              'componentId': c.componentId,
              'name': c.name,
              'quantity': c.quantity,
              'unitPrice': kioskMoney(c.price),
              if (c.price == 0) 'free': true,
              if (c.removalCharge) 'removalCharge': true,
            },
        ],
      };
}

/// The till's price and verdict on a cart (`POST /kiosk/v1/orders/verify`).
class KioskQuote {
  final String type;
  final List<KioskPricedLine> lines;
  final List<KioskIssue> issues;

  const KioskQuote({required this.type, required this.lines, required this.issues});

  bool get valid => issues.isEmpty;

  double get total => kioskMoney(lines.fold(0.0, (s, l) => s + l.item.totalPrice));
  double get tvaAmount =>
      kioskMoney(lines.fold(0.0, (s, l) => s + l.item.totalTva));

  Map<String, dynamic> toJson({required String catalogueVersion}) => {
        'valid': valid,
        'catalogueVersion': catalogueVersion,
        'type': type,
        'lines': [for (final l in lines) l.toJson()],
        'totals': {'tvaAmount': tvaAmount, 'total': total},
        'issues': [for (final i in issues) i.toJson()],
      };
}

double kioskMoney(double v) => (v * 100).roundToDouble() / 100;

/// Prices and checks every line with [loadRemoteLine], the till's own rules,
/// and reports every problem at once so the kiosk can point at each line.
///
/// [catalogueProductIds] is what the kiosk is shown (active, in scope, in an
/// active category): anything else is an unknown product, even if the row
/// exists.
Future<KioskQuote> quoteKioskCart(
  AppDatabase db,
  KioskCart cart,
  KioskProfile profile, {
  required Set<int> catalogueProductIds,
}) async {
  final issues = <KioskIssue>[];
  final priced = <KioskPricedLine>[];

  if (!profile.orderTypes.contains(cart.type)) {
    issues.add(KioskIssue(null, 'ORDER_TYPE_NOT_ALLOWED', {'type': cart.type}));
  }
  if (cart.lines.isEmpty) {
    issues.add(const KioskIssue(null, 'EMPTY_CART'));
  }
  if (cart.lines.length > profile.maxLines) {
    issues.add(KioskIssue(null, 'ORDER_LIMIT', {'maxLines': profile.maxLines}));
  }
  final seenUids = <String>{};

  for (final line in cart.lines) {
    if (!seenUids.add(line.lineUid)) {
      issues.add(KioskIssue(line.lineUid, 'DUPLICATE_LINE_UID'));
      continue;
    }
    if (line.quantity < 1 || line.quantity > profile.maxQuantityPerLine) {
      issues.add(KioskIssue(
          line.lineUid, 'QUANTITY_LIMIT', {'max': profile.maxQuantityPerLine}));
      continue;
    }
    if (!catalogueProductIds.contains(line.productId)) {
      issues.add(KioskIssue(
          line.lineUid, 'UNKNOWN_PRODUCT', {'productId': line.productId}));
      continue;
    }
    // Specific codes before handing over to the shared builder, whose
    // refusals are worded for people, not for a kiosk to switch on.
    final product = await (db.select(db.products)
          ..where((p) => p.id.equals(line.productId)))
        .getSingle();
    if (!product.isAvailable) {
      issues.add(KioskIssue(
          line.lineUid, 'PRODUCT_UNAVAILABLE', {'productId': line.productId}));
      continue;
    }
    if (line.variantId != null) {
      final variant = await (db.select(db.productVariants)
            ..where((v) =>
                v.id.equals(line.variantId!) & v.productId.equals(line.productId)))
          .getSingleOrNull();
      if (variant == null || !variant.isActive) {
        issues.add(KioskIssue(
            line.lineUid, 'VARIANT_UNAVAILABLE', {'variantId': line.variantId}));
        continue;
      }
    }
    final pickedIds = {for (final c in line.components) c.componentId};
    if (pickedIds.isNotEmpty) {
      final active = await (db.select(db.components)
            ..where((c) => c.id.isIn(pickedIds) & c.isActive.equals(true)))
          .get();
      final activeIds = {for (final c in active) c.id};
      final gone = pickedIds.difference(activeIds);
      if (gone.isNotEmpty) {
        issues.add(KioskIssue(line.lineUid, 'COMPONENT_UNAVAILABLE',
            {'componentIds': gone.toList()..sort()}));
        continue;
      }
    }

    try {
      final item = await loadRemoteLine(
        db,
        productId: line.productId,
        variantId: line.variantId,
        quantity: line.quantity.toDouble(),
        note: profile.allowLineNotes ? line.note : null,
        // Always a list: null would mean "the product's defaults" and silently
        // ignore what the customer chose.
        options: line.components,
      );
      priced.add(KioskPricedLine(line, item));
    } on RemoteCartError catch (e) {
      issues.add(KioskIssue(
        line.lineUid,
        switch (e.code) {
          'PRODUCT_NOT_FOUND' => 'UNKNOWN_PRODUCT',
          'OPTIONS_REQUIRED' => 'OPTIONS_REQUIRED',
          _ => 'LINE_INVALID',
        },
        {'message': e.message},
      ));
    }
  }

  final quote = KioskQuote(type: cart.type, lines: priced, issues: issues);
  final max = profile.maxOrderAmount;
  if (max != null && quote.total > max + 0.004) {
    issues.add(KioskIssue(null, 'ORDER_LIMIT', {'maxOrderAmount': max}));
  }
  return quote;
}
