import '../domain/models/order_models.dart';
import 'permission_service.dart' show Permissions;

/// Cart protection ("verrouillage du panier").
///
/// The hole this closes: a cashier rings articles up, shows the customer the
/// total, takes the cash, then empties the basket without saving. Nothing was
/// ever saved, so nothing reached the X/Z. From now on every change that
/// lowers what the cart is worth is decided here, inside [OrderNotifier], not
/// by hiding buttons: a path the UI forgets is still covered.
///
/// * Every value-lowering change is RECORDED (`cart_voids`), lock on or off.
/// * With the lock on, it is also REFUSED unless the person working holds the
///   matching `pos:cart:*` permission (remove / clear / discount / price), or
///   someone who does approves it (PIN / badge / password).
/// * Taking back the line just tapped, within [CartLockPolicy.undoSeconds],
///   is free (and still recorded, marked as an undo). Never for a discount or
///   a price: anything else that lowers the total always needs a permission.

/// What kind of change lowered the cart.
enum CartChangeKind {
  lineRemoved('LINE_REMOVED'),
  quantityReduced('QTY_REDUCED'),
  lineChanged('LINE_CHANGED'),
  cartCleared('CART_CLEARED'),
  cartReplaced('CART_REPLACED'),
  discount('DISCOUNT'),
  price('PRICE'),
  salesChannel('SALES_CHANNEL'),
  deliveryFee('DELIVERY_FEE');

  const CartChangeKind(this.code);

  /// Stored in `cart_voids.kind`. Never rename: old rows keep it.
  final String code;

  static CartChangeKind? fromCode(String code) {
    for (final k in values) {
      if (k.code == code) return k;
    }
    return null;
  }

  /// Taking articles off (as opposed to charging less for them).
  bool get isArticleRemoval =>
      this == lineRemoved ||
      this == quantityReduced ||
      this == cartCleared ||
      this == cartReplaced;
}

/// The admin's choice, read from settings.
class CartLockPolicy {
  /// Refuse value-lowering changes to whoever lacks the permission.
  final bool enabled;

  /// Seconds during which the line just tapped can be taken back freely.
  /// 0 = no free undo.
  final int undoSeconds;

  const CartLockPolicy({this.enabled = false, this.undoSeconds = 10});

  static const off = CartLockPolicy();
}

/// Someone who holds [permission] approved the next change of that kind.
class CartApproval {
  final String permission;
  final int? approverId;
  final String approverName;
  final DateTime at;

  const CartApproval({
    required this.permission,
    required this.approverName,
    required this.at,
    this.approverId,
  });

  /// An approval is for the change in front of the approver, not for later.
  static const validFor = Duration(seconds: 60);
}

/// Thrown by [OrderNotifier] when the lock refuses a change. The cart is left
/// exactly as it was.
class CartLockedException implements Exception {
  final CartChangeKind kind;

  /// What the approver must hold.
  final String permission;

  /// What the change would have taken off the total.
  final double amount;

  const CartLockedException(this.kind, this.permission, this.amount);

  @override
  String toString() =>
      'CartLockedException(${kind.code}, needs $permission, $amount)';
}

/// One article (or an order-level amount when [productName] is null) taken
/// off the cart's value.
class CartVoidLine {
  final int? productId;
  final String? productName;
  final String? variantName;
  final double quantity;
  final double unitPrice;
  final double amount;

  const CartVoidLine({
    this.productId,
    this.productName,
    this.variantName,
    this.quantity = 0,
    this.unitPrice = 0,
    required this.amount,
  });
}

/// One recorded change: who, what, how much, and on whose authority.
class CartVoidEvent {
  final CartChangeKind kind;
  final List<CartVoidLine> lines;

  /// Taken back inside the undo window.
  final bool undo;
  final CartApproval? approval;
  final int? orderId;
  final String? orderCode;

  const CartVoidEvent({
    required this.kind,
    required this.lines,
    this.undo = false,
    this.approval,
    this.orderId,
    this.orderCode,
  });

  double get amount => lines.fold(0.0, (s, l) => s + l.amount);
}

/// What the notifier needs from the app. Swapped for a fake in tests.
abstract class CartGuardHooks {
  CartLockPolicy get policy;
  bool hasPermission(String permission);
  DateTime now();
  void record(CartVoidEvent event);

  /// Put [cart] on the held list instead of dropping it.
  void park(CurrentOrder cart);
}

/// The line most recently put on the cart, for the free undo.
class LastCartAdd {
  /// The exact object in the cart after the add. Any later edit of the line
  /// replaces the object, which ends the undo for it.
  final OrderItem line;
  final double quantity;
  final DateTime at;

  const LastCartAdd(this.line, this.quantity, this.at);
}

const double _eps = 0.0001;

/// Units of [item] not in the database yet: the whole line when it was never
/// saved, else what was added on top of the saved quantity.
double unsavedQuantity(OrderItem item) {
  if (item.id == null) return item.quantity;
  final saved = item.savedQuantity ?? item.quantity;
  final extra = item.quantity - saved;
  return extra > _eps ? extra : 0.0;
}

/// What one unit of [item] adds to the total.
double unitValue(OrderItem item) =>
    item.quantity.abs() < _eps ? 0.0 : item.totalPrice / item.quantity;

/// The money in [order] that exists only on screen: lost for good if the
/// cart is thrown away.
double unsavedValue(CurrentOrder order) => order.items
    .where((i) => i.ticketId == null)
    .fold(0.0, (s, i) => s + unsavedQuantity(i) * unitValue(i));

/// [item]'s unsaved units as a void line, or null when it has none.
CartVoidLine? unsavedVoidLine(OrderItem item) {
  final q = unsavedQuantity(item);
  final unit = unitValue(item);
  if (q < _eps || unit.abs() < _eps) return null;
  return CartVoidLine(
    productId: item.productId,
    productName: item.productName,
    variantName: item.variantName,
    quantity: q,
    unitPrice: unit,
    amount: q * unit,
  );
}

/// [quantity] units of [item] taken off, as a void line.
CartVoidLine articleVoidLine(OrderItem item, double quantity) {
  final unit = unitValue(item);
  return CartVoidLine(
    productId: item.productId,
    productName: item.productName,
    variantName: item.variantName,
    quantity: quantity,
    unitPrice: unit,
    amount: quantity * unit,
  );
}

/// An order-level amount (discount, channel, fee) as a void line.
CartVoidLine amountVoidLine(double amount) => CartVoidLine(amount: amount);

/// The permission an edit of a line needs when it lowers the line's value:
/// a bigger discount is a discount, a lower unit price is a price change,
/// anything else (fewer units, a paid extra taken off) is a removal.
String permissionForLineEdit(OrderItem before, OrderItem after) {
  if (after.manualDiscount > before.manualDiscount + _eps ||
      after.discount > before.discount + _eps) {
    return Permissions.cartDiscount;
  }
  if (after.finalPrice < before.finalPrice - _eps) {
    return Permissions.cartPrice;
  }
  return Permissions.cartRemove;
}

/// Whether taking [quantity] units off [target] is the free undo of [last].
bool isFreeUndo({
  required LastCartAdd? last,
  required OrderItem target,
  required double quantity,
  required DateTime now,
  required int undoSeconds,
}) {
  if (last == null || undoSeconds <= 0) return false;
  if (!identical(last.line, target)) return false;
  if (quantity > last.quantity + _eps) return false;
  final age = now.difference(last.at);
  return !age.isNegative && age <= Duration(seconds: undoSeconds);
}
