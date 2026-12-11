/// A delivery provider we sell through without an integration (Glovo, Jumia,
/// a phone line), with its own prices. See docs/SALES_CHANNELS_CONTRACT.md.
///
/// The till computes the channel price itself; the server stores whatever
/// line prices it is sent.
class SalesChannel {
  final int id;
  final String code;
  final String name;
  final String? color;

  /// DINE_IN / TAKE_AWAY / DELIVERY, or null for every type. Only filters
  /// which channels are offered — it never forces the order type.
  final String? orderType;

  /// NONE / PERCENT / FIXED.
  final String adjustMode;
  final double adjustValue;

  /// Null = round to cents.
  final double? roundingStep;

  /// NEAREST / UP / DOWN.
  final String roundingMode;
  final bool adjustModifiers;
  final int sortOrder;
  final bool isActive;

  /// Explicit prices keyed by [overrideKey]. They replace the rule for that
  /// product (variantId null) or that exact variant.
  final Map<String, double> overrides;

  const SalesChannel({
    required this.id,
    required this.code,
    required this.name,
    this.color,
    this.orderType,
    this.adjustMode = 'NONE',
    this.adjustValue = 0,
    this.roundingStep,
    this.roundingMode = 'NEAREST',
    this.adjustModifiers = false,
    this.sortOrder = 0,
    this.isActive = true,
    this.overrides = const {},
  });

  static String overrideKey(int productId, int? variantId) =>
      '$productId:${variantId ?? ''}';

  /// Whether the picker offers this channel on a ticket of [type].
  bool offeredFor(String? type) =>
      isActive && (orderType == null || orderType == 'ANY' || orderType == type);

  /// The unit price of a product line on this channel. [base] is what the till
  /// charges without a channel: the variant price, else the product price, or
  /// the sale unit's price. An override applies only in the base unit and only
  /// to the exact (product, variant) pair — a product-level row never prices
  /// a variant.
  double priceFor({
    required int productId,
    int? variantId,
    required double base,
    bool inBaseUnit = true,
  }) {
    if (inBaseUnit) {
      final o = overrides[overrideKey(productId, variantId)];
      if (o != null) return o;
    }
    return applyRule(base);
  }

  /// The unit price of a component/option. The rule applies only when the
  /// channel says so; there are no per-option overrides.
  double optionPrice(double base) => adjustModifiers ? applyRule(base) : base;

  /// The channel rule on one unit price: adjust, then round, never below 0.
  ///
  /// Exact arithmetic on integers: the contract's reference cases (34.50 ×
  /// 1.18 = 40.71) fail on doubles.
  double applyRule(double base) {
    if (adjustMode != 'PERCENT' && adjustMode != 'FIXED') {
      return _toCents(base) / 100;
    }
    final baseCents = BigInt.from(_toCents(base));
    final value = BigInt.from((adjustValue * 100).round()); // hundredths
    // adjusted = num / den, in currency units.
    BigInt num;
    BigInt den;
    if (adjustMode == 'PERCENT') {
      // base × (1 + v/100) = cents/100 × (10000 + v×100)/10000
      num = baseCents * (BigInt.from(10000) + value);
      den = BigInt.from(1000000);
    } else {
      num = baseCents + value;
      den = BigInt.from(100);
    }
    final stepCents = roundingStep == null || roundingStep! <= 0
        ? null
        : (roundingStep! * 100).round();
    int cents;
    if (stepCents == null || stepCents <= 0) {
      cents = _roundDiv(num * BigInt.from(100), den, 'NEAREST').toInt();
    } else {
      final steps = _roundDiv(
          num * BigInt.from(100), den * BigInt.from(stepCents), roundingMode);
      cents = (steps * BigInt.from(stepCents)).toInt();
    }
    if (cents < 0) cents = 0;
    return cents / 100;
  }

  static int _toCents(double v) => (v * 100).round();

  /// n / d rounded to an integer: NEAREST = HALF_UP (away from zero on .5),
  /// UP = ceiling, DOWN = floor — Java's BigDecimal modes the backend uses.
  static BigInt _roundDiv(BigInt n, BigInt d, String mode) {
    if (d.isNegative) {
      n = -n;
      d = -d;
    }
    var q = n ~/ d; // truncates toward zero
    final r = n - q * d;
    if (r == BigInt.zero) return q;
    switch (mode) {
      case 'UP':
        return n.isNegative ? q : q + BigInt.one;
      case 'DOWN':
        return n.isNegative ? q - BigInt.one : q;
      default:
        final twice = r.abs() * BigInt.two;
        if (twice >= d) q += n.isNegative ? -BigInt.one : BigInt.one;
        return q;
    }
  }
}
