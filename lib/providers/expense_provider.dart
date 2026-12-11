import 'package:drift/drift.dart' show OrderingTerm;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/database/app_database.dart' as db;
import '../services/activity_log_service.dart';
import '../services/expense_service.dart';
import '../services/permission_service.dart';
import 'database_providers.dart';

final expenseServiceProvider = Provider<ExpenseService>((ref) {
  final database = ref.watch(databaseProvider);
  final permissions = ref.watch(permissionServiceProvider);
  final activity = ref.watch(activityLogServiceProvider);
  return ExpenseService(
    database,
    permissions.hasPermission,
    audit: (action, e, userId) => activity.logExpense(
      action,
      amount: e.amount.toStringAsFixed(2),
      note: e.note,
      reason: e.cancelReason,
      userId: userId,
    ),
  );
});

/// Active categories for the expense dialog, live with the catalogue sync.
final activeExpenseCategoriesProvider =
    StreamProvider.autoDispose<List<db.ExpenseCategory>>((ref) {
  final database = ref.watch(databaseProvider);
  return (database.select(database.expenseCategories)
        ..where((c) => c.active.equals(true))
        ..orderBy([
          (c) => OrderingTerm.asc(c.sortOrder),
          (c) => OrderingTerm.asc(c.name),
        ]))
      .watch();
});

/// Every expense of these sessions (a shift or a Z), newest first. Keyed by
/// [expenseScopeKey] — a list is not a stable family key.
final expensesForSessionsProvider = StreamProvider.autoDispose
    .family<List<db.Expense>, String>((ref, key) {
  final ids = [
    for (final part in key.split(','))
      if (int.tryParse(part) != null) int.parse(part),
  ];
  return ref.watch(expenseServiceProvider).watchForSessions(ids);
});

String expenseScopeKey(Iterable<int> sessionIds) =>
    (sessionIds.toList()..sort()).join(',');
