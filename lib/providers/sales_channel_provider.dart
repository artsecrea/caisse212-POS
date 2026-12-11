import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database/app_database.dart';
import '../domain/models/sales_channel.dart';
import 'database_providers.dart';
import 'order_provider.dart';

/// Every synced channel with its overrides, sorted for the picker (sortOrder,
/// then name). Live: a `sales_channels_updated` pull refreshes it at once.
/// Kept alive because the cart prices from it synchronously.
final salesChannelsProvider = StreamProvider<List<SalesChannel>>((ref) {
  final database = ref.watch(databaseProvider);
  return database
      .customSelect('SELECT 1',
          readsFrom: {database.salesChannels, database.salesChannelPrices})
      .watch()
      .asyncMap((_) => loadSalesChannels(database));
});

Future<List<SalesChannel>> loadSalesChannels(AppDatabase database) async {
  final channels = await database.select(database.salesChannels).get();
  final prices = await database.select(database.salesChannelPrices).get();
  final byChannel = <int, Map<String, double>>{};
  for (final p in prices) {
    (byChannel[p.channelId] ??= {})[
        SalesChannel.overrideKey(p.productId, p.variantId)] = p.price;
  }
  final list = [
    for (final c in channels)
      SalesChannel(
        id: c.id,
        code: c.code,
        name: c.name,
        color: c.color,
        orderType: c.orderType,
        adjustMode: c.adjustMode,
        adjustValue: c.adjustValue,
        roundingStep: c.roundingStep,
        roundingMode: c.roundingMode,
        adjustModifiers: c.adjustModifiers,
        sortOrder: c.sortOrder,
        isActive: c.isActive,
        overrides: byChannel[c.id] ?? const {},
      ),
  ]..sort((a, b) {
      final bySort = a.sortOrder.compareTo(b.sortOrder);
      return bySort != 0
          ? bySort
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
  return list;
}

/// The channel an open ticket is priced on, or null for house prices. A
/// channel deleted since it was picked resolves to null here; the ticket
/// keeps its prices and its name snapshot.
final salesChannelByIdProvider =
    Provider.family<SalesChannel?, int?>((ref, id) {
  if (id == null) return null;
  final list = ref.watch(salesChannelsProvider).valueOrNull ?? const [];
  for (final c in list) {
    if (c.id == id) return c;
  }
  return null;
});

/// The channel the open ticket is priced on (null = house prices).
final currentSalesChannelProvider = Provider<SalesChannel?>((ref) {
  final id = ref.watch(orderProvider.select((o) => o.salesChannelId));
  return ref.watch(salesChannelByIdProvider(id));
});

/// [productComponentsProvider] with each `defaultPrice` moved to the open
/// ticket's channel. Everything downstream (the dialog's totals, the free
/// allowance, the grid's tile price) reads that one number, so converting it
/// here prices the whole picker.
final pricedProductComponentsProvider = Provider.autoDispose
    .family<AsyncValue<List<Map<String, dynamic>>>, int>((ref, productId) {
  final raw = ref.watch(productComponentsProvider(productId));
  final channel = ref.watch(currentSalesChannelProvider);
  if (channel == null || !channel.adjustModifiers) return raw;
  return raw.whenData((rows) => [
        for (final row in rows)
          {
            ...row,
            'defaultPrice':
                channel.optionPrice((row['defaultPrice'] as double?) ?? 0.0),
          },
      ]);
});
