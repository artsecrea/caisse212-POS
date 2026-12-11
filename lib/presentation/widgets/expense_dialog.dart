import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../data/database/app_database.dart' as db;
import '../../providers/database_providers.dart';
import '../../providers/expense_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/expense_service.dart';
import '../../services/permission_service.dart';
import '../../utils/app_localizations.dart';
import '../../utils/currency_formatter.dart';
import '../../utils/snackbar_helper.dart';
import './adaptive_text_field.dart';

/// The main-screen Expense button: the shift's list for whoever may see it
/// (it has its own "New expense" button), straight to a new expense
/// otherwise. Contract: docs/EXPENSES_CONTRACT.md.
Future<void> openExpenses({
  required BuildContext context,
  required WidgetRef ref,
}) async {
  final permissions = ref.read(permissionServiceProvider);
  if (permissions.hasPermission(Permissions.expenseView)) {
    await showExpensesListDialog(context: context, ref: ref);
  } else {
    await showExpenseDialog(context: context, ref: ref);
  }
}

String _errorText(AppLocalizations l10n, Object e) =>
    e is ExpenseException ? l10n.translate(e.l10nKey) : '$e';

Future<void> _printSlip(
  WidgetRef ref,
  db.Expense e, {
  required String kind,
  double? previousAmount,
  bool openDrawer = false,
}) async {
  final user = ref.read(currentUserProvider);
  final ok = await ref.read(printingServiceProvider).printExpenseSlip(
        expense: e,
        kind: kind,
        previousAmount: previousAmount,
        cashierName: user?.firstName,
        currency: ref.read(settingsProvider).currency,
        openDrawer: openDrawer,
      );
  if (!ok) {
    SnackBarHelper.showToast(
        AppLocalizations(Locale(ref.read(settingsProvider).language))
            .translate('expense_print_failed'),
        kind: ToastKind.warning);
  }
}

/// New expense, or [existing] to modify one. Returns the saved row, or null
/// when the cashier backed out.
Future<db.Expense?> showExpenseDialog({
  required BuildContext context,
  required WidgetRef ref,
  db.Expense? existing,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final session = ref.read(currentSessionProvider);
  if (existing == null && session == null) {
    SnackBarHelper.error(context, l10n.translate('expense_needs_session'));
    return null;
  }

  return showDialog<db.Expense>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ExpenseForm(existing: existing),
  );
}

class _ExpenseForm extends ConsumerStatefulWidget {
  const _ExpenseForm({this.existing});
  final db.Expense? existing;

  @override
  ConsumerState<_ExpenseForm> createState() => _ExpenseFormState();
}

class _ExpenseFormState extends ConsumerState<_ExpenseForm> {
  late final TextEditingController _amount;
  late final TextEditingController _note;
  int? _categoryId;
  String? _amountError;
  String? _noteError;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _amount = TextEditingController(
        text: e == null ? '' : e.amount.toStringAsFixed(2));
    _note = TextEditingController(text: e?.note ?? '');
    _categoryId = e?.categoryId;
  }

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final l10n = AppLocalizations.of(context)!;
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', '.'));
    setState(() {
      _amountError = amount == null || amount <= 0
          ? l10n.translate('expense_amount_invalid')
          : null;
      _noteError = _note.text.trim().isEmpty
          ? l10n.translate('expense_note_required')
          : null;
    });
    if (_amountError != null || _noteError != null) return;

    setState(() => _busy = true);
    final service = ref.read(expenseServiceProvider);
    final userId = ref.read(currentUserProvider)?.id;
    final existing = widget.existing;
    try {
      final db.Expense saved;
      if (existing == null) {
        saved = await service.record(
          amount: amount!,
          categoryId: _categoryId,
          note: _note.text,
          session: ref.read(currentSessionProvider)!,
          zDay: ref.read(currentZDayProvider),
          userId: userId,
        );
        // The cash leaves the drawer now: open it with the slip.
        await _printSlip(ref, saved, kind: 'created', openDrawer: true);
      } else {
        saved = await service.modify(
          existing.uuid,
          amount: amount!,
          categoryId: _categoryId,
          note: _note.text,
          userId: userId,
        );
        if (saved.version != existing.version) {
          await _printSlip(ref, saved,
              kind: 'modified',
              previousAmount: existing.amount,
              openDrawer: saved.amount != existing.amount);
        }
      }
      // Pushed by the sync job; nudged here so an online till sends it now.
      ref.read(dataSyncServiceProvider).syncExpensesBulk();
      if (!mounted) return;
      SnackBarHelper.success(context, l10n.translate('expense_saved'));
      Navigator.of(context).pop(saved);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      SnackBarHelper.error(context, _errorText(l10n, e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final categories =
        ref.watch(activeExpenseCategoriesProvider).valueOrNull ?? const [];
    final existing = widget.existing;
    // An expense keeps the category it was entered with even after the back
    // office archived it; it just can't be picked for a new one.
    final keepsArchived = existing?.categoryId != null &&
        !categories.any((c) => c.id == existing!.categoryId);

    Widget chip(int? id, String label) => ChoiceChip(
          label: Text(label),
          selected: _categoryId == id,
          onSelected: _busy ? null : (_) => setState(() => _categoryId = id),
        );

    return AlertDialog(
      title: Row(children: [
        Icon(Icons.outbound_outlined, color: cs.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(l10n.translate(
              existing == null ? 'new_expense' : 'modify_expense')),
        ),
      ]),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(l10n.translate('expense_hint'),
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant)),
              const SizedBox(height: 12),
              AdaptiveKeyboardTextField(
                controller: _amount,
                autofocus: existing == null,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                decoration: InputDecoration(
                  labelText: l10n.translate('amount'),
                  errorText: _amountError,
                  prefixIcon: Icon(Icons.remove, color: cs.error),
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 14),
              Text(l10n.translate('category'),
                  style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  chip(null, l10n.translate('expense_uncategorized')),
                  for (final c in categories) chip(c.id, c.name),
                  if (keepsArchived)
                    chip(existing!.categoryId,
                        existing.categoryName ?? '#${existing.categoryId}'),
                ],
              ),
              const SizedBox(height: 14),
              AdaptiveKeyboardTextField(
                controller: _note,
                maxLines: 3,
                maxLength: ExpenseService.maxNoteLength,
                decoration: InputDecoration(
                  labelText: l10n.translate('expense_note'),
                  hintText: l10n.translate('expense_note_hint'),
                  errorText: _noteError,
                  prefixIcon: const Icon(Icons.notes),
                  border: const OutlineInputBorder(),
                ),
                onChanged: (_) {
                  if (_noteError != null) setState(() => _noteError = null);
                },
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.translate('cancel')),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : _submit,
          icon: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.check),
          label: Text(l10n.translate('save')),
        ),
      ],
    );
  }
}

/// Asks for the required cancel reason. Null when backed out.
Future<String?> _askCancelReason(BuildContext context) {
  final l10n = AppLocalizations.of(context)!;
  final ctrl = TextEditingController();
  String? error;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
      return AlertDialog(
        title: Text(l10n.translate('cancel_expense')),
        content: SizedBox(
          width: 420,
          child: AdaptiveKeyboardTextField(
            controller: ctrl,
            autofocus: true,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: l10n.translate('reason'),
              errorText: error,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(l10n.translate('back')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () {
              if (ctrl.text.trim().isEmpty) {
                setLocal(() => error =
                    l10n.translate('expense_cancel_reason_required'));
                return;
              }
              Navigator.of(ctx).pop(ctrl.text.trim());
            },
            child: Text(l10n.translate('cancel_expense')),
          ),
        ],
      );
    }),
  );
}

/// The expenses of the current shift, or of the whole open Z.
Future<void> showExpensesListDialog({
  required BuildContext context,
  required WidgetRef ref,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final session = ref.read(currentSessionProvider);
  if (session == null) {
    SnackBarHelper.error(context, l10n.translate('expense_needs_session'));
    return;
  }
  final database = ref.read(databaseProvider);
  final zSessionIds = session.zId == null
      ? [session.id]
      : (await (database.select(database.cashSessions)
                ..where((s) => s.zId.equals(session.zId!)))
              .get())
          .map((s) => s.id)
          .toList();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _ExpensesList(
      shiftIds: [session.id],
      zIds: zSessionIds,
    ),
  );
}

class _ExpensesList extends ConsumerStatefulWidget {
  const _ExpensesList({required this.shiftIds, required this.zIds});
  final List<int> shiftIds;
  final List<int> zIds;

  @override
  ConsumerState<_ExpensesList> createState() => _ExpensesListState();
}

class _ExpensesListState extends ConsumerState<_ExpensesList> {
  bool _wholeZ = false;
  final Set<String> _locked = {};

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final cs = Theme.of(context).colorScheme;
    final fmt = ref.watch(currencyFormatterProvider);
    final permissions = ref.watch(permissionServiceProvider);
    final ids = _wholeZ ? widget.zIds : widget.shiftIds;
    final rows =
        ref.watch(expensesForSessionsProvider(expenseScopeKey(ids)));
    final list = rows.valueOrNull ?? const <db.Expense>[];
    final summary = ExpenseSummary.of(list);
    final time = DateFormat('HH:mm');

    return AlertDialog(
      title: Row(children: [
        Icon(Icons.outbound_outlined, color: cs.primary),
        const SizedBox(width: 8),
        Expanded(child: Text(l10n.translate('expenses'))),
        if (permissions.hasPermission(Permissions.expenseCreate))
          FilledButton.icon(
            onPressed: () =>
                showExpenseDialog(context: context, ref: ref),
            icon: const Icon(Icons.add),
            label: Text(l10n.translate('new_expense')),
          ),
      ]),
      content: SizedBox(
        width: 640,
        height: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                    value: false, label: Text(l10n.translate('this_shift'))),
                ButtonSegment(
                    value: true, label: Text(l10n.translate('this_z'))),
              ],
              selected: {_wholeZ},
              onSelectionChanged: (s) => setState(() => _wholeZ = s.first),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: list.isEmpty
                  ? Center(
                      child: Text(l10n.translate('no_expenses'),
                          style: TextStyle(color: cs.onSurfaceVariant)))
                  : ListView.separated(
                      itemCount: list.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) => _row(list[i], l10n, cs, fmt,
                          permissions, time),
                    ),
            ),
            const Divider(),
            Row(children: [
              Expanded(
                child: Text(
                  '${l10n.translate('total')} (${summary.count})',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              Text('-${fmt.format(summary.total)}',
                  style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                      color: cs.error)),
            ]),
            if (summary.canceledCount > 0)
              Text(
                '${l10n.translate('expenses_canceled')} (${summary.canceledCount}): '
                '${fmt.format(summary.canceledTotal)}',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.translate('close')),
        ),
      ],
    );
  }

  Widget _row(db.Expense e, AppLocalizations l10n, ColorScheme cs,
      CurrencyFormatter fmt, PermissionService permissions, DateFormat time) {
    final isCanceled = e.status == ExpenseService.canceled;
    final service = ref.read(expenseServiceProvider);
    // Resolved once per row; a Z closing while the list is open is rare and
    // the service refuses the action anyway.
    if (!isCanceled && !_locked.contains(e.uuid)) {
      service.isLocked(e).then((locked) {
        if (locked && mounted) setState(() => _locked.add(e.uuid));
      });
    }
    final editable = !isCanceled && !_locked.contains(e.uuid);
    final syncIcon = switch (e.syncState) {
      ExpenseService.syncSynced => Icon(Icons.cloud_done_outlined,
          size: 16, color: cs.primary),
      ExpenseService.syncRejected => Tooltip(
          message: e.lastError ?? '',
          child: Icon(Icons.cloud_off, size: 16, color: cs.error)),
      _ => Icon(Icons.cloud_upload_outlined,
          size: 16, color: cs.onSurfaceVariant),
    };

    return ListTile(
      leading: Text(time.format(e.createdAt),
          style: const TextStyle(fontWeight: FontWeight.w600)),
      title: Text(
        e.note,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
            decoration: isCanceled ? TextDecoration.lineThrough : null),
      ),
      subtitle: Row(children: [
        syncIcon,
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            [
              e.categoryName ?? l10n.translate('expense_uncategorized'),
              if (isCanceled)
                '${l10n.translate('canceled')}: ${e.cancelReason ?? ''}',
            ].join(' · '),
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        Text(
          '-${fmt.format(e.amount)}',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: isCanceled ? cs.onSurfaceVariant : cs.error,
            decoration: isCanceled ? TextDecoration.lineThrough : null,
          ),
        ),
        PopupMenuButton<String>(
          onSelected: (action) => _act(action, e),
          itemBuilder: (_) => [
            if (editable && permissions.hasPermission(Permissions.expenseUpdate))
              PopupMenuItem(
                  value: 'modify', child: Text(l10n.translate('modify_expense'))),
            if (editable && permissions.hasPermission(Permissions.expenseCancel))
              PopupMenuItem(
                  value: 'cancel', child: Text(l10n.translate('cancel_expense'))),
            PopupMenuItem(value: 'reprint', child: Text(l10n.translate('reprint'))),
          ],
        ),
      ]),
    );
  }

  Future<void> _act(String action, db.Expense e) async {
    final l10n = AppLocalizations.of(context)!;
    switch (action) {
      case 'modify':
        await showExpenseDialog(context: context, ref: ref, existing: e);
      case 'cancel':
        final reason = await _askCancelReason(context);
        if (reason == null) return;
        try {
          final saved = await ref.read(expenseServiceProvider).cancel(e.uuid,
              reason: reason, userId: ref.read(currentUserProvider)?.id);
          // The cash goes back in: open the drawer with the slip.
          await _printSlip(ref, saved, kind: 'canceled', openDrawer: true);
          ref.read(dataSyncServiceProvider).syncExpensesBulk();
        } catch (err) {
          if (mounted) SnackBarHelper.error(context, _errorText(l10n, err));
        }
      case 'reprint':
        await _printSlip(ref, e,
            kind: e.status == ExpenseService.canceled ? 'canceled' : 'created');
    }
  }
}
