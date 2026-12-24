import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../domain/models/order_models.dart';
import '../../providers/order_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/cart_lock.dart';
import '../../utils/app_localizations.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/snackbar_helper.dart';
import 'staff_lock.dart' show showStaffIdentifyDialog;

/// Runs a cart change; when the cart lock refuses it, asks for someone who
/// holds the permission (PIN, badge, or user + password — the master code
/// works too) and runs it again on their approval.
///
/// The approver does not take over the till: they approve this one change,
/// and their name goes on the record (`cart_voids.approved_by_name`).
///
/// Returns true when the change went through.
Future<bool> runCartChange(
  BuildContext context,
  WidgetRef ref,
  FutureOr<void> Function() change,
) async {
  try {
    await change();
    return true;
  } on CartLockedException catch (e) {
    if (!context.mounted) return false;
    final l10n = AppLocalizations.of(context)!;
    final currency = ref.read(settingsProvider).currency;
    final who = await showStaffIdentifyDialog(
      context,
      ref,
      title: l10n.translate('cart_lock_title'),
      message: l10n
          .translate('cart_lock_message')
          .replaceAll(
              '{0}', CurrencyFormatter.formatWithCurrency(e.amount, currency)),
      permission: e.permission,
    );
    if (who == null) return false;
    ref.read(orderProvider.notifier).approveNext(CartApproval(
          permission: e.permission,
          approverId: who.user?.id ?? who.id,
          approverName: who.name,
          at: DateTime.now(),
        ));
    try {
      await change();
      return true;
    } on CartLockedException {
      if (context.mounted) {
        SnackBarHelper.error(context, l10n.translate('no_permission'));
      }
      return false;
    }
  }
}

/// The cashier opens [order] over the cart. With the lock on, unsaved work
/// on the cart is parked on the held list (and the cashier told so) instead
/// of being thrown away.
void switchCartToOrder(
    BuildContext context, WidgetRef ref, CurrentOrder order) {
  final parked = ref.read(orderProvider.notifier).switchToOrder(order);
  if (parked && context.mounted) {
    SnackBarHelper.showToast(
      AppLocalizations.of(context)!.translate('cart_parked'),
      kind: ToastKind.info,
    );
  }
}

/// Whether the cart lock is on: the order panel then leaves removals to
/// [runCartChange] instead of refusing them up front.
bool cartLockOn(WidgetRef ref) => ref.read(settingsProvider).cartLockEnabled;
