import 'package:flutter/material.dart';
import 'cart_lock_ui.dart' show runCartChange;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../domain/models/sales_channel.dart';
import '../../providers/order_provider.dart';
import '../../providers/sales_channel_provider.dart';
import '../../utils/app_localizations.dart';
import '../../utils/snackbar_helper.dart';

/// Channels the picker offers for a ticket of [type]: active, allowed for
/// the type, in the back office's order.
List<SalesChannel> offeredSalesChannels(WidgetRef ref, String type) =>
    (ref.read(salesChannelsProvider).valueOrNull ?? const [])
        .where((c) => c.offeredFor(type))
        .toList();

/// Lets the cashier put the open ticket on a sales channel (Glovo, Jumia…)
/// or back on house prices, re-pricing the unpaid lines
/// (docs/SALES_CHANNELS_CONTRACT.md §3).
///
/// Does nothing when no channel is offered for the ticket's type, so a shop
/// without channels never sees an extra step after Delivery.
Future<void> showSalesChannelPicker(BuildContext context, WidgetRef ref) async {
  final order = ref.read(orderProvider);
  final channels = offeredSalesChannels(ref, order.type);
  if (channels.isEmpty && order.salesChannelId == null) return;
  final l10n = AppLocalizations.of(context)!;

  // A sentinel for "no channel": showDialog's null already means dismissed.
  const direct = -1;
  final picked = await showDialog<int>(
    context: context,
    builder: (ctx) => Dialog(
      shape: RoundedRectangleBorder(borderRadius: AppTheme.brLg),
      child: SizedBox(
        width: 420,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.translate('sales_channel'),
                textAlign: TextAlign.center,
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.translate('sales_channel_hint'),
                textAlign: TextAlign.center,
                style: TextStyle(
                    color: Theme.of(ctx).colorScheme.onSurfaceVariant),
              ),
              const SizedBox(height: 20),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _ChannelButton(
                        label: l10n.translate('sales_channel_direct'),
                        color: null,
                        selected: order.salesChannelId == null,
                        onTap: () => Navigator.pop(ctx, direct),
                      ),
                      for (final c in channels)
                        _ChannelButton(
                          label: c.name,
                          color: parseChannelColor(c.color),
                          selected: order.salesChannelId == c.id,
                          onTap: () => Navigator.pop(ctx, c.id),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(l10n.translate('cancel')),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  if (picked == null) return;
  SalesChannel? to;
  if (picked != direct) {
    for (final c in channels) {
      if (c.id == picked) to = c;
    }
  }
  var ok = true;
  final allowed = await runCartChange(context, ref, () async {
    ok = await ref.read(orderProvider.notifier).setSalesChannel(to);
  });
  if (!allowed) return;
  if (!ok && context.mounted) {
    SnackBarHelper.error(context, l10n.translate('sales_channel_paid_locked'));
  }
}

/// Before the order type changes: a channel that is not offered for [newType]
/// has to come off the ticket, and its lines go back to house prices. Asks
/// first. False = keep the current type (the cashier declined, or the ticket
/// is paid and its prices can no longer move).
Future<bool> confirmChannelForOrderType(
    BuildContext context, WidgetRef ref, String newType) async {
  final order = ref.read(orderProvider);
  if (order.salesChannelId == null) return true;
  final notifier = ref.read(orderProvider.notifier);
  final current = notifier.salesChannel;
  if (current != null && current.offeredFor(newType)) return true;
  final l10n = AppLocalizations.of(context)!;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.translate('sales_channel_clear_title')),
      content: Text(l10n
          .translate('sales_channel_clear_body')
          .replaceAll('{0}', order.salesChannelName ?? '')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: Text(l10n.translate('cancel')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(l10n.translate('confirm')),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) return false;
  var ok = true;
  final allowed = await runCartChange(context, ref, () async {
    ok = await notifier.setSalesChannel(null);
  });
  if (!allowed) return false;
  if (!ok && context.mounted) {
    SnackBarHelper.error(context, l10n.translate('sales_channel_paid_locked'));
  }
  return ok;
}

/// `#RRGGBB` from the back office, or null.
Color? parseChannelColor(String? hex) {
  if (hex == null) return null;
  final h = hex.replaceFirst('#', '');
  if (h.length != 6) return null;
  final v = int.tryParse(h, radix: 16);
  return v == null ? null : Color(0xFF000000 | v);
}

class _ChannelButton extends StatelessWidget {
  final String label;
  final Color? color;
  final bool selected;
  final VoidCallback onTap;

  const _ChannelButton({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SizedBox(
        height: 72,
        child: OutlinedButton(
          onPressed: onTap,
          style: OutlinedButton.styleFrom(
            backgroundColor: selected ? scheme.primaryContainer : null,
            side: BorderSide(
                color: selected ? scheme.primary : scheme.outlineVariant,
                width: selected ? 2 : 1),
            shape: RoundedRectangleBorder(borderRadius: AppTheme.brLg),
          ),
          child: Row(
            children: [
              Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  color: color ?? scheme.outline,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: scheme.onSurface),
                ),
              ),
              if (selected) Icon(Icons.check_circle, color: scheme.primary),
            ],
          ),
        ),
      ),
    );
  }
}
