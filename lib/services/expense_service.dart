import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../data/database/app_database.dart';
import 'permission_service.dart' show Permissions;
import 'z_rules.dart' show formatZDay;

/// A refused expense action. [l10nKey] is what the dialog shows.
class ExpenseException implements Exception {
  final String l10nKey;
  const ExpenseException(this.l10nKey);
  @override
  String toString() => 'ExpenseException($l10nKey)';
}

/// Records, modifies and cancels expenses — cash taken out of the drawer — and
/// totals them for the expected-cash figure and the X/Z.
/// Contract: docs/EXPENSES_CONTRACT.md.
///
/// Every action checks its own permission token through [_can] rather than
/// trusting that the button was hidden, and every change bumps the version and
/// re-queues the push, so the server can order offline edits.
class ExpenseService {
  final AppDatabase _db;
  final bool Function(String token) _can;

  /// Called after each change with (action, expense, userId) — the activity
  /// log. Never allowed to fail the action.
  final Future<void> Function(String action, Expense e, int? userId)? _audit;

  ExpenseService(this._db, this._can,
      {Future<void> Function(String action, Expense e, int? userId)? audit})
      : _audit = audit;

  static const String active = 'ACTIVE';
  static const String canceled = 'CANCELED';
  static const String syncPending = 'PENDING';
  static const String syncSynced = 'SYNCED';
  static const String syncRejected = 'REJECTED';
  static const int maxNoteLength = 500;

  static double _money(double v) => (v * 100).roundToDouble() / 100;

  Future<Expense> record({
    required double amount,
    required int? categoryId,
    required String note,
    required CashSession session,
    required DateTime zDay,
    int? userId,
  }) async {
    if (!_can(Permissions.expenseCreate)) {
      throw const ExpenseException('expense_no_permission');
    }
    final value = _validAmount(amount);
    final text = _validNote(note);
    if (await _zClosedFor(session.id)) {
      throw const ExpenseException('expense_z_closed');
    }
    final categoryName = await _categoryNameForEntry(categoryId);

    // Minted before anything touches the network: this uuid is the expense's
    // identity on the till, the hub and the cloud, offline included.
    final uuid = const Uuid().v7();
    await _db.into(_db.expenses).insert(ExpensesCompanion.insert(
          uuid: uuid,
          amount: value,
          categoryId: Value(categoryId),
          categoryName: Value(categoryName),
          note: text,
          sessionId: Value(session.id),
          sessionCode: Value(session.code),
          zDay: Value(zDay),
          createdBy: Value(userId),
        ));
    final row = await byUuid(uuid);
    await _log('created', row!, userId);
    return row;
  }

  Future<Expense> modify(
    String uuid, {
    required double amount,
    required int? categoryId,
    required String note,
    int? userId,
  }) async {
    if (!_can(Permissions.expenseUpdate)) {
      throw const ExpenseException('expense_no_permission');
    }
    final current = await _editable(uuid);
    final value = _validAmount(amount);
    final text = _validNote(note);
    // Keeping the category it already has is fine even if the back office
    // archived it since; switching to one is not.
    final categoryName = categoryId == current.categoryId
        ? current.categoryName
        : await _categoryNameForEntry(categoryId);
    if (value == current.amount &&
        categoryId == current.categoryId &&
        text == current.note) {
      return current;
    }
    await (_db.update(_db.expenses)..where((e) => e.uuid.equals(uuid))).write(
      ExpensesCompanion(
        amount: Value(value),
        categoryId: Value(categoryId),
        categoryName: Value(categoryName),
        note: Value(text),
        version: Value(current.version + 1),
        updatedBy: Value(userId),
        updatedAt: Value(DateTime.now()),
        syncState: const Value(syncPending),
        lastError: const Value(null),
      ),
    );
    final row = (await byUuid(uuid))!;
    await _log('modified', row, userId);
    return row;
  }

  Future<Expense> cancel(String uuid,
      {required String reason, int? userId}) async {
    if (!_can(Permissions.expenseCancel)) {
      throw const ExpenseException('expense_no_permission');
    }
    final current = await _editable(uuid);
    final why = reason.trim();
    if (why.isEmpty) throw const ExpenseException('expense_cancel_reason_required');
    final now = DateTime.now();
    await (_db.update(_db.expenses)..where((e) => e.uuid.equals(uuid))).write(
      ExpensesCompanion(
        status: const Value(canceled),
        version: Value(current.version + 1),
        canceledBy: Value(userId),
        canceledAt: Value(now),
        cancelReason: Value(why),
        updatedBy: Value(userId),
        updatedAt: Value(now),
        syncState: const Value(syncPending),
        lastError: const Value(null),
      ),
    );
    final row = (await byUuid(uuid))!;
    await _log('canceled', row, userId);
    return row;
  }

  Future<Expense?> byUuid(String uuid) =>
      (_db.select(_db.expenses)..where((e) => e.uuid.equals(uuid)))
          .getSingleOrNull();

  /// Every expense of these sessions, cancelled ones included, newest first.
  Future<List<Expense>> forSessions(List<int> sessionIds) async {
    if (sessionIds.isEmpty) return const [];
    return (_db.select(_db.expenses)
          ..where((e) => e.sessionId.isIn(sessionIds))
          ..orderBy([(e) => OrderingTerm.desc(e.createdAt)]))
        .get();
  }

  Stream<List<Expense>> watchForSessions(List<int> sessionIds) =>
      (_db.select(_db.expenses)
            ..where((e) => e.sessionId.isIn(sessionIds))
            ..orderBy([(e) => OrderingTerm.desc(e.createdAt)]))
          .watch();

  Future<ExpenseSummary> summaryForSessions(List<int> sessionIds) async =>
      ExpenseSummary.of(await forSessions(sessionIds));

  /// Whether the till may still modify or cancel [e]: not once its Z is
  /// closed. The back office can; the till cannot.
  Future<bool> isLocked(Expense e) async =>
      e.sessionId != null && await _zClosedFor(e.sessionId!);

  /// Active categories for the dialog, in back-office order.
  Future<List<ExpenseCategory>> activeCategories() =>
      (_db.select(_db.expenseCategories)
            ..where((c) => c.active.equals(true))
            ..orderBy([
              (c) => OrderingTerm.asc(c.sortOrder),
              (c) => OrderingTerm.asc(c.name),
            ]))
          .get();

  // ── internals ──────────────────────────────────────────────────────────

  Future<Expense> _editable(String uuid) async {
    final current = await byUuid(uuid);
    if (current == null) throw const ExpenseException('expense_not_found');
    if (current.status == canceled) {
      throw const ExpenseException('expense_already_canceled');
    }
    if (await isLocked(current)) {
      throw const ExpenseException('expense_z_closed');
    }
    return current;
  }

  double _validAmount(double amount) {
    final value = _money(amount);
    if (!value.isFinite || value <= 0) {
      throw const ExpenseException('expense_amount_invalid');
    }
    return value;
  }

  String _validNote(String note) {
    final text = note.trim();
    if (text.isEmpty) throw const ExpenseException('expense_note_required');
    if (text.length > maxNoteLength) {
      throw const ExpenseException('expense_note_too_long');
    }
    return text;
  }

  /// Name snapshot for a category picked now. Null = Uncategorized. Only an
  /// active category can be picked; an archived one stays on the expenses
  /// that already carry it.
  Future<String?> _categoryNameForEntry(int? categoryId) async {
    if (categoryId == null) return null;
    final c = await (_db.select(_db.expenseCategories)
          ..where((c) => c.id.equals(categoryId)))
        .getSingleOrNull();
    if (c == null || !c.active) {
      throw const ExpenseException('expense_category_unavailable');
    }
    return c.name;
  }

  /// A session's Z is closed, or — for a legacy session with no Z — the
  /// session itself has ended.
  Future<bool> _zClosedFor(int sessionId) async {
    final session = await (_db.select(_db.cashSessions)
          ..where((s) => s.id.equals(sessionId)))
        .getSingleOrNull();
    if (session == null) return false;
    final zId = session.zId;
    if (zId == null) return session.status == 'ended';
    final z = await (_db.select(_db.zs)..where((z) => z.id.equals(zId)))
        .getSingleOrNull();
    return z != null && z.status == 'closed';
  }

  Future<void> _log(String action, Expense e, int? userId) async {
    final audit = _audit;
    if (audit == null) return;
    try {
      await audit(action, e, userId);
    } catch (_) {/* the log must never undo the expense */}
  }

  // ── wire format ────────────────────────────────────────────────────────

  /// The full current state, as `PUT /pos/expenses/{uuid}` and the bulk push
  /// take it. Never a delta.
  static Map<String, dynamic> toWire(Expense e) => {
        'uuid': e.uuid,
        'version': e.version,
        'status': e.status,
        'amount': e.amount,
        'categoryId': e.categoryId,
        'categoryName': e.categoryId == null ? null : e.categoryName,
        'note': e.note,
        'sessionCode': e.sessionCode,
        'zDay': e.zDay == null ? null : formatZDay(e.zDay!),
        'userId': e.createdBy,
        'createdAtClient': e.createdAt.toIso8601String(),
        'updatedBy': e.updatedBy,
        'updatedAtClient': e.updatedAt?.toIso8601String(),
        'canceledBy': e.canceledBy,
        'canceledAtClient': e.canceledAt?.toIso8601String(),
        'cancelReason': e.cancelReason,
      };

  /// The server's state of an expense (a `STALE` answer or a pull), as the
  /// columns it may change. Identity, session and creation never move.
  static ExpensesCompanion fromWire(Map<String, dynamic> m) {
    DateTime? date(Object? v) => v == null ? null : DateTime.tryParse('$v');
    int? integer(Object? v) => v is int ? v : int.tryParse('${v ?? ''}');
    final amount = m['amount'];
    return ExpensesCompanion(
      version: Value(integer(m['version']) ?? 1),
      status: Value(m['status'] == canceled ? canceled : active),
      amount: Value(amount is num ? amount.toDouble() : 0),
      categoryId: Value(integer(m['categoryId'])),
      categoryName: Value(m['categoryName']?.toString()),
      note: Value('${m['note'] ?? ''}'),
      updatedBy: Value(integer(m['updatedBy'])),
      updatedAt: Value(date(m['updatedAtClient'])),
      canceledBy: Value(integer(m['canceledBy'])),
      canceledAt: Value(date(m['canceledAtClient'])),
      cancelReason: Value(m['cancelReason']?.toString()),
    );
  }
}

/// One category's line on the X/Z.
class ExpenseCategoryRow {
  const ExpenseCategoryRow(this.categoryId, this.name, this.count, this.amount);

  /// Both null = Uncategorized.
  final int? categoryId;
  final String? name;
  final int count;
  final double amount;
}

/// Expenses of a shift or a Z, as the drawer and the report need them.
class ExpenseSummary {
  const ExpenseSummary({
    this.total = 0,
    this.count = 0,
    this.canceledTotal = 0,
    this.canceledCount = 0,
    this.byCategory = const [],
  });

  /// ACTIVE ones only — the cash that actually left the drawer.
  final double total;
  final int count;

  /// Cancelled ones, shown on their own line for the audit; never in the cash.
  final double canceledTotal;
  final int canceledCount;

  /// Active expenses per category, biggest first, Uncategorized last.
  final List<ExpenseCategoryRow> byCategory;

  static const ExpenseSummary empty = ExpenseSummary();

  /// The `expenses` block of the session-close email payload, so the email
  /// is right even when it leaves before the expenses have synced.
  Map<String, dynamic> toEmailJson() => {
        'total': total,
        'count': count,
        'byCategory': [
          for (final r in byCategory)
            {
              'categoryId': r.categoryId,
              'categoryName': r.name,
              'count': r.count,
              'amount': r.amount,
            },
        ],
        'canceledCount': canceledCount,
        'canceledTotal': canceledTotal,
      };

  bool get isEmpty => count == 0 && canceledCount == 0;

  /// The read every report uses — no permission involved in reading figures.
  static Future<ExpenseSummary> forSessions(
      AppDatabase db, List<int> sessionIds) async {
    if (sessionIds.isEmpty) return empty;
    return of(await (db.select(db.expenses)
          ..where((e) => e.sessionId.isIn(sessionIds)))
        .get());
  }

  static ExpenseSummary of(Iterable<Expense> rows) {
    var total = 0.0, canceledTotal = 0.0;
    var count = 0, canceledCount = 0;
    final byCategory = <int?, ({String? name, int count, double amount})>{};
    for (final e in rows) {
      if (e.status == ExpenseService.canceled) {
        canceledTotal += e.amount;
        canceledCount++;
        continue;
      }
      total += e.amount;
      count++;
      final acc = byCategory[e.categoryId];
      byCategory[e.categoryId] = (
        name: e.categoryId == null ? null : (acc?.name ?? e.categoryName),
        count: (acc?.count ?? 0) + 1,
        amount: (acc?.amount ?? 0) + e.amount,
      );
    }
    final rowsOut = [
      for (final entry in byCategory.entries)
        ExpenseCategoryRow(entry.key, entry.value.name, entry.value.count,
            ExpenseService._money(entry.value.amount)),
    ]..sort((a, b) {
        if (a.categoryId == null) return 1;
        if (b.categoryId == null) return -1;
        return b.amount.compareTo(a.amount);
      });
    return ExpenseSummary(
      total: ExpenseService._money(total),
      count: count,
      canceledTotal: ExpenseService._money(canceledTotal),
      canceledCount: canceledCount,
      byCategory: rowsOut,
    );
  }
}
