import 'package:drift/drift.dart';

import '../data/database/app_database.dart';
import 'expense_service.dart';

/// What one push cycle did, for the log and the pending-sync view.
class ExpenseSyncResult {
  const ExpenseSyncResult({
    this.acknowledged = 0,
    this.retry = 0,
    this.rejected = 0,
    this.stopped = false,
  });
  final int acknowledged;
  final int retry;
  final int rejected;

  /// The connection failed: nothing more was tried this cycle.
  final bool stopped;
}

/// Pushes queued expenses and applies the server's per-item answer
/// (docs/EXPENSES_CONTRACT.md §5).
///
/// Only an acknowledged item leaves the queue. Everything the server did not
/// answer for — a missing result, a RETRY, a failed transport — stays PENDING
/// and goes again next cycle; the uuid makes a resend harmless. A REJECTED
/// item is parked with its message instead of being re-sent forever.
class ExpenseSync {
  ExpenseSync(
    this._db, {
    required this.pushBulk,
    required this.putOne,
    required this.isNetworkFailure,
  });

  final AppDatabase _db;

  /// Null result = the server has no bulk route; fall back to [putOne].
  final Future<List<Map<String, dynamic>>?> Function(
      List<Map<String, dynamic>> items) pushBulk;
  final Future<Map<String, dynamic>> Function(
      String uuid, Map<String, dynamic> item) putOne;
  final bool Function(Object error) isNetworkFailure;

  Future<List<Expense>> pending({int? limit}) {
    final q = _db.select(_db.expenses)
      ..where((e) => e.syncState.equals(ExpenseService.syncPending))
      ..orderBy([(e) => OrderingTerm.asc(e.createdAt)]);
    if (limit != null) q.limit(limit);
    return q.get();
  }

  Future<ExpenseSyncResult> run({int batchSize = 50}) async {
    final batch = await pending(limit: batchSize);
    if (batch.isEmpty) return const ExpenseSyncResult();

    // The version each item carried when it left. If the cashier edits it
    // while the push is in flight, the ack is for the older version and the
    // row must stay queued for the newer one.
    final sentVersion = {for (final e in batch) e.uuid: e.version};
    final bodies = [for (final e in batch) ExpenseService.toWire(e)];

    List<Map<String, dynamic>>? results;
    try {
      results = await pushBulk(bodies);
    } catch (e) {
      await _bumpAttempts(batch.map((e) => e.uuid), '$e');
      return ExpenseSyncResult(retry: batch.length, stopped: true);
    }

    if (results == null) {
      // Older server: one PUT each, stopping at the first dead connection.
      results = [];
      for (var i = 0; i < batch.length; i++) {
        try {
          results.add(await putOne(batch[i].uuid, bodies[i]));
        } catch (e) {
          if (isNetworkFailure(e)) {
            final rest = batch.skip(i).map((e) => e.uuid);
            await _bumpAttempts(rest, '$e');
            final partial = await _apply(results, sentVersion, skip: rest);
            return ExpenseSyncResult(
              acknowledged: partial.acknowledged,
              retry: partial.retry + rest.length,
              rejected: partial.rejected,
              stopped: true,
            );
          }
          results.add({
            'uuid': batch[i].uuid,
            'status': 'RETRY',
            'error': {'message': '$e'},
          });
        }
      }
    }
    return _apply(results, sentVersion);
  }

  Future<ExpenseSyncResult> _apply(
    List<Map<String, dynamic>> results,
    Map<String, int> sentVersion, {
    Iterable<String> skip = const [],
  }) async {
    var acked = 0, retry = 0, rejected = 0;
    final answered = <String>{};
    for (final r in results) {
      final uuid = r['uuid']?.toString();
      final version = uuid == null ? null : sentVersion[uuid];
      if (uuid == null || version == null) continue;
      answered.add(uuid);
      final error = r['error'] is Map ? r['error'] as Map : const {};
      final message =
          '${error['code'] ?? ''}${error['message'] == null ? '' : ': ${error['message']}'}';
      switch ('${r['status']}'.toUpperCase()) {
        case 'CREATED':
        case 'UPDATED':
        case 'DUPLICATE':
          await _markSynced(uuid, version);
          acked++;
        case 'STALE':
          // The server holds a newer state (a back-office cancel): take it.
          // Written only over the version that was sent: one edited
          // meanwhile stays queued and the next push settles it.
          final server = r['expense'];
          await _sameVersion(uuid, version).write(
            server is Map
                ? ExpenseService.fromWire(Map<String, dynamic>.from(server))
                    .copyWith(
                    syncState: const Value(ExpenseService.syncSynced),
                    lastError: const Value(null),
                  )
                : const ExpensesCompanion(
                    syncState: Value(ExpenseService.syncSynced),
                    lastError: Value(null),
                  ),
          );
          acked++;
        case 'REJECTED':
          await _sameVersion(uuid, version).write(ExpensesCompanion(
            syncState: const Value(ExpenseService.syncRejected),
            lastError: Value(message.isEmpty ? 'REJECTED' : message),
          ));
          rejected++;
        default: // RETRY or anything unknown: keep it queued.
          await _bumpAttempts([uuid], message.isEmpty ? 'RETRY' : message);
          retry++;
      }
    }
    final skipped = skip.toSet();
    final missing = sentVersion.keys
        .where((u) => !answered.contains(u) && !skipped.contains(u))
        .toList();
    if (missing.isNotEmpty) {
      await _bumpAttempts(missing, 'NO_RESULT');
      retry += missing.length;
    }
    return ExpenseSyncResult(
        acknowledged: acked, retry: retry, rejected: rejected);
  }

  UpdateStatement<$ExpensesTable, Expense> _sameVersion(
          String uuid, int version) =>
      _db.update(_db.expenses)
        ..where((e) => e.uuid.equals(uuid) & e.version.equals(version));

  Future<void> _markSynced(String uuid, int version) =>
      _sameVersion(uuid, version).write(const ExpensesCompanion(
        syncState: Value(ExpenseService.syncSynced),
        lastError: Value(null),
      ));

  Future<void> _bumpAttempts(Iterable<String> uuids, String error) async {
    final list = uuids.toList();
    if (list.isEmpty) return;
    await _db.customUpdate(
      'UPDATE expenses SET attempts = attempts + 1, last_error = ? '
      'WHERE uuid IN (${List.filled(list.length, '?').join(',')})',
      variables: [
        Variable.withString(error),
        for (final u in list) Variable.withString(u),
      ],
      updates: {_db.expenses},
    );
  }

  /// A server state learned outside a push (the SSE `expense_updated`).
  /// Applied only over a newer version and only when this till has nothing
  /// queued for it — if it has, the push settles it and a STALE brings the
  /// server's state back. A pull never removes an expense.
  Future<bool> applyServerState(Map<String, dynamic> server) async {
    final uuid = server['uuid']?.toString();
    final version = server['version'] is int
        ? server['version'] as int
        : int.tryParse('${server['version']}');
    if (uuid == null || version == null) return false;
    final local = await (_db.select(_db.expenses)
          ..where((e) => e.uuid.equals(uuid)))
        .getSingleOrNull();
    if (local == null ||
        local.syncState == ExpenseService.syncPending ||
        version <= local.version) {
      return false;
    }
    await (_db.update(_db.expenses)..where((e) => e.uuid.equals(uuid))).write(
      ExpenseService.fromWire(server).copyWith(
        syncState: const Value(ExpenseService.syncSynced),
        lastError: const Value(null),
      ),
    );
    return true;
  }
}
