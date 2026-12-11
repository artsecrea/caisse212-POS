import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/domain/models/sales_channel.dart';
import 'package:caisse212/services/cash_report_sections.dart';
import 'package:caisse212/services/sales_channel_pricing.dart';

SalesChannel rule(String mode, double value,
        {double? step, String rounding = 'NEAREST', bool modifiers = false}) =>
    SalesChannel(
      id: 1,
      code: 'GLOVO',
      name: 'Glovo',
      adjustMode: mode,
      adjustValue: value,
      roundingStep: step,
      roundingMode: rounding,
      adjustModifiers: modifiers,
      overrides: {
        SalesChannel.overrideKey(931, null): 55,
        SalesChannel.overrideKey(940, 1207): 89,
      },
    );

void main() {
  group('the rule matches the backend reference cases', () {
    // docs/SALES_CHANNELS_CONTRACT.md §2 — the same table is in the backend's
    // test suite, so a divergence here means the till charges a different
    // price than the back office previews.
    final cases = <(double, SalesChannel, double)>[
      (50, rule('PERCENT', 20), 60.00),
      (34.50, rule('PERCENT', 18, step: 1, rounding: 'UP'), 41.00),
      (34.50, rule('PERCENT', 18, step: 0.5, rounding: 'NEAREST'), 40.50),
      (34.50, rule('PERCENT', 18, step: 1, rounding: 'DOWN'), 40.00),
      (50, rule('FIXED', 5), 55.00),
      (3, rule('FIXED', -5), 0.00),
      (34.50, rule('NONE', 0, step: 1, rounding: 'UP'), 34.50),
      (50, rule('PERCENT', -10), 45.00),
    ];
    for (final (base, channel, expected) in cases) {
      test('$base ${channel.adjustMode} ${channel.adjustValue} '
          'step ${channel.roundingStep} ${channel.roundingMode} → $expected',
          () {
        expect(channel.applyRule(base), expected);
      });
    }

    test('exact decimals: 34.50 × 1.18 is 40.71, not a double artefact', () {
      expect(rule('PERCENT', 18).applyRule(34.50), 40.71);
    });

    test('NEAREST rounds a half away from zero', () {
      // 10.25 → step 0.5: 20.5 steps → 21 steps = 10.50.
      expect(rule('FIXED', 0.25, step: 0.5).applyRule(10), 10.50);
    });
  });

  group('overrides', () {
    final c = rule('PERCENT', 20);

    test('a product override wins over the rule', () {
      expect(c.priceFor(productId: 931, base: 40), 55);
    });

    test('a variant uses only its exact row', () {
      expect(c.priceFor(productId: 940, variantId: 1207, base: 70), 89);
    });

    test('a product-level row never prices a variant', () {
      // 931 has a product row; its variant 5 falls back to the rule.
      expect(c.priceFor(productId: 931, variantId: 5, base: 40), 48);
    });

    test('a sale in another unit takes the rule, not the override', () {
      expect(c.priceFor(productId: 931, base: 100, inBaseUnit: false), 120);
    });
  });

  group('options and offering', () {
    test('options follow the rule only with adjustModifiers', () {
      expect(rule('PERCENT', 20).optionPrice(5), 5);
      expect(rule('PERCENT', 20, modifiers: true).optionPrice(5), 6);
    });

    test('orderType filters, null offers everywhere, inactive never', () {
      const delivery = SalesChannel(
          id: 1, code: 'G', name: 'G', orderType: 'DELIVERY');
      const any = SalesChannel(id: 2, code: 'J', name: 'J');
      const off = SalesChannel(id: 3, code: 'X', name: 'X', isActive: false);
      expect(delivery.offeredFor('DELIVERY'), isTrue);
      expect(delivery.offeredFor('DINE_IN'), isFalse);
      expect(any.offeredFor('TAKE_AWAY'), isTrue);
      expect(off.offeredFor('DELIVERY'), isFalse);
    });
  });

  group('re-pricing a ticket', () {
    // Burger 931 at 40 (tva 4), pizza 940 variant 1207 at 70 (tva 7),
    // cheese 5 on the burger at 5.
    const house = HousePrices(
      products: {931: (40, 4)},
      variants: {1207: (70, 7)},
      components: {'931:5': 5},
    );
    final glovo = rule('PERCENT', 20, modifiers: true); // burger override 55
    final jumia = SalesChannel(
        id: 2, code: 'JUMIA', name: 'Jumia', adjustMode: 'FIXED',
        adjustValue: 3);

    OrderItem burger({double price = 40, double cheese = 5, int? ticketId}) =>
        OrderItem(
          productId: 931,
          productName: 'Burger',
          finalPrice: price,
          tva: 4,
          ticketId: ticketId,
          components: [
            OrderItemComponent(
                componentId: 5, name: 'Cheese', quantity: 1, price: cheese),
          ],
        );
    OrderItem pizza({double price = 70}) => OrderItem(
        productId: 940,
        productName: 'Pizza',
        variantId: 1207,
        variantName: 'L',
        finalPrice: price,
        tva: 7);

    test('house → channel: override, variant override, option rule, TVA', () {
      final out = repriceItems([burger(), pizza()],
          from: null, to: glovo, house: house);
      expect(out[0].finalPrice, 55);
      expect(out[0].components.single.price, 6);
      expect(out[0].tva, 5.5, reason: 'the 10 % rate is kept, not the amount');
      expect(out[1].finalPrice, 89);
    });

    test('channel → channel never compounds, and back to house restores', () {
      final onGlovo = repriceItems([burger()],
          from: null, to: glovo, house: house);
      final onJumia =
          repriceItems(onGlovo, from: glovo, to: jumia, house: house);
      expect(onJumia.single.finalPrice, 43, reason: 'house 40 + 3, not 55 + 3');
      expect(onJumia.single.components.single.price, 5,
          reason: 'Jumia does not adjust options');
      final back = repriceItems(onJumia, from: jumia, to: null, house: house);
      expect(back.single.finalPrice, 40);
      expect(back.single.tva, 4);
    });

    test('a hand-typed price and a free option are left alone', () {
      final out = repriceItems([burger(price: 33, cheese: 0)],
          from: null, to: glovo, house: house);
      expect(out.single.finalPrice, 33);
      expect(out.single.components.single.price, 0);
    });

    test('paid lines never move', () {
      final out = repriceItems([burger(ticketId: 7)],
          from: null, to: glovo, house: house);
      expect(out.single.finalPrice, 40);
    });

    test('a product gone from the catalogue is left alone', () {
      final gone = OrderItem(productId: 1, productName: 'Old', finalPrice: 9);
      final out =
          repriceItems([gone], from: null, to: glovo, house: house);
      expect(out.single.finalPrice, 9);
    });
  });

  group('by-channel band', () {
    Order order(int id, {int? channelId, String? name}) => Order(
          id: id,
          code: 'O$id',
          status: 'COMPLETED',
          type: 'DELIVERY',
          priority: 0,
          persons: 1,
          date: DateTime(2026, 12, 9),
          discountPercentage: 0,
          createdAt: DateTime(2026, 12, 9),
          updatedAt: DateTime(2026, 12, 9),
          isSynced: false,
          tagsSynced: true,
          salesChannelId: channelId,
          salesChannelName: name,
        );

    test('one channel per order, direct apart, biggest first', () {
      final orders = {
        1: order(1, channelId: 3, name: 'Glovo'),
        2: order(2, channelId: 3, name: 'Glovo'),
        3: order(3, channelId: 4, name: 'Jumia'),
        4: order(4),
        // Deleted channel: only the snapshot is left.
        5: order(5, name: 'Phone'),
      };
      final s = ChannelSummary.of(
          orders, {1: 50, 2: 30, 3: 100, 4: 20, 5: 10});
      expect([for (final r in s.rows) r.name], ['Jumia', 'Glovo', 'Phone']);
      expect(s.rows[1].orderCount, 2);
      expect(s.rows[1].amount, 80);
      expect(s.channelAmount, 190);
      expect(s.directOrderCount, 1);
      expect(s.directAmount, 20);
    });

    test('no order on a channel: the band stays off', () {
      expect(ChannelSummary.of({1: order(1)}, {1: 10}).isEmpty, isTrue);
    });
  });
}
