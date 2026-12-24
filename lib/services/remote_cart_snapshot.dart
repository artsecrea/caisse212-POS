import '../domain/models/order_models.dart';
import 'remote_screen.dart';

/// The body of `PUT /pos/remote-cart` and the `snapshot` in every
/// `cart_action` reply: the cart on the till's screen as the owner's phone
/// renders it. Field names are bms's contract (docs/CART_PROTECTION_CONTRACT.md);
/// amounts are the till's own TTC figures, rounded to cents.
Map<String, dynamic> remoteCartBody({
  required int revision,
  required RemoteScreen screen,
  required ({int id, String name})? cashier,
  required CurrentOrder? cart,
  required String currency,
}) =>
    {
      'revision': revision,
      'screen': screen.code,
      'cashier':
          cashier == null ? null : {'id': cashier.id, 'name': cashier.name},
      'cart': cart == null ? null : remoteCartJson(cart, currency),
    };

double _r2(double v) => (v * 100).round() / 100;

Map<String, dynamic> remoteCartJson(CurrentOrder o, String currency) {
  final lineDiscounts =
      o.items.fold(0.0, (s, i) => s + i.manualDiscount * i.quantity);
  return {
    'orderCode': o.orderCode,
    'saved': o.orderId != null,
    'orderType': o.type,
    'table': o.tableId == null ? null : {'id': o.tableId, 'name': o.tableName},
    'customer': o.customerId == null && o.customerName == null
        ? null
        : {
            'id': o.customerId,
            'name': o.customerName,
            'phone': o.customerPhone,
          },
    'salesChannel': o.salesChannelId == null
        ? null
        : {'id': o.salesChannelId, 'name': o.salesChannelName},
    'note': o.note,
    'lines': [for (final i in o.items) remoteLineJson(i)],
    'itemCount': _r2(o.items.fold(0.0, (s, i) => s + i.quantity)),
    'subtotal': _r2(o.totalBeforeDiscount),
    'discountPct': o.discountPercentage,
    'discountTotal': _r2(lineDiscounts + o.discountAmount),
    'deliveryFee': _r2(o.deliveryFeeAmount),
    'total': _r2(o.amountDue),
    'currency': currency,
  };
}

Map<String, dynamic> remoteLineJson(OrderItem i) {
  final base = i.finalPrice + i.componentTotal;
  return {
    'lineUid': i.remoteLineUid,
    'productId': i.productId,
    'variantId': i.variantId,
    'name': i.productName,
    'variantName': i.variantName,
    'quantity': i.quantity,
    'unitPrice': _r2(i.finalPrice),
    'options': [
      for (final c in i.components)
        if (c.quantity > 0)
          {
            'componentId': c.componentId,
            'name': c.name,
            'quantity': c.quantity,
            'price': _r2(c.price),
            if (c.removalCharge) 'removalCharge': true,
          },
    ],
    'discountPct': base.abs() < 0.0001 ? 0 : _r2(i.manualDiscount / base * 100),
    'discountAmount': _r2(i.manualDiscount * i.quantity),
    'note': (i.note == null || i.note!.isEmpty) ? null : i.note,
    'total': _r2(i.totalPrice),
    'sentToKitchen':
        i.quantity > 0 && i.kdsPrintedQuantity >= i.quantity - 0.0001,
    // Extra, not in bms's list: the app may grey these out.
    'paid': i.ticketId != null,
    'saved': i.id != null,
  };
}
