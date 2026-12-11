import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/services/cash_report_sections.dart';
import 'package:caisse212/services/data_sync_service.dart';
import 'package:caisse212/services/expense_service.dart';
import 'package:caisse212/services/expense_sync.dart';
import 'package:caisse212/services/permission_service.dart';
import 'package:caisse212/services/session_service.dart';

/// Expenses: docs/EXPENSES_CONTRACT.md.
void main() {
  late AppDatabase db;
  late Set<String> granted;
  late ExpenseService svc;
  late CashSession session;
  late int zId;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    granted = {
      Permissions.expenseCreate,
      Permissions.expenseUpdate,
      Permissions.expenseCancel,
    };
    svc = ExpenseService(db, granted.contains);
    zId = await db.into(db.zs).insert(ZsCompanion.insert(
          code: 'Z-1',
          createdBy: 1,
          zDay: const Value('2026-12-08'),
        ));
    final sid = await db.into(db.cashSessions).insert(CashSessionsCompanion.insert(
          code: 'S1',
          cashierId: 1,
          moneyAtStart: 100,
          zId: Value(zId),
        ));
    session = await (db.select(db.cashSessions)..where((s) => s.id.equals(sid)))
        .getSingle();
    await db.into(db.expenseCategories).insert(ExpenseCategoriesCompanion.insert(
        id: const Value(12), name: 'Boulangerie'));
    await db.into(db.expenseCategories).insert(ExpenseCategoriesCompanion.insert(
        id: const Value(13), name: 'Old', active: const Value(false)));
  });
  tearDown(() => db.close());

  Future<Expense> record(
          {double amount = 45.5, int? categoryId = 12, String note = 'Pain'}) =>
      svc.record(
        amount: amount,
        categoryId: categoryId,
        note: note,
        session: session,
        zDay: DateTime(2026, 12, 8),
        userId: 7,
      );

  Matcher refused(String key) => throwsA(
      isA<ExpenseException>().having((e) => e.l10nKey, 'l10nKey', key));

  group('entry', () {
    test('mints a uuid v7 at entry, version 1, queued for push', () async {
      final e = await record();
      expect(e.uuid, matches(RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
      expect(e.version, 1);
      expect(e.status, ExpenseService.active);
      expect(e.syncState, ExpenseService.syncPending);
      expect(e.sessionCode, 'S1');
      expect(e.categoryName, 'Boulangerie');
      expect((await record()).uuid, isNot(e.uuid));
    });

    test('the note is required once trimmed', () async {
      await expectLater(record(note: '   '), refused('expense_note_required'));
      expect(await db.select(db.expenses).get(), isEmpty);
    });

    test('the amount must be above zero; stored to the cent', () async {
      await expectLater(record(amount: 0), refused('expense_amount_invalid'));
      await expectLater(record(amount: -5), refused('expense_amount_invalid'));
      expect((await record(amount: 10.005)).amount, closeTo(10.01, 1e-9));
    });

    test('Uncategorized is allowed; an archived category is not', () async {
      final e = await record(categoryId: null);
      expect(e.categoryId, isNull);
      expect(e.categoryName, isNull);
      await expectLater(
          record(categoryId: 13), refused('expense_category_unavailable'));
      await expectLater(
          record(categoryId: 99), refused('expense_category_unavailable'));
    });

    test('the service checks the token itself', () async {
      granted.remove(Permissions.expenseCreate);
      await expectLater(record(), refused('expense_no_permission'));
    });
  });

  group('modify and cancel', () {
    test('modify bumps the version and re-queues', () async {
      final e = await record();
      await (db.update(db.expenses)..where((x) => x.uuid.equals(e.uuid)))
          .write(const ExpensesCompanion(syncState: Value('SYNCED')));
      final m = await svc.modify(e.uuid,
          amount: 30, categoryId: null, note: ' Pain + lait ', userId: 3);
      expect(m.version, 2);
      expect(m.amount, 30);
      expect(m.categoryName, isNull);
      expect(m.note, 'Pain + lait');
      expect(m.updatedBy, 3);
      expect(m.syncState, ExpenseService.syncPending);
    });

    test('an unchanged modify is not a new version', () async {
      final e = await record();
      final m = await svc.modify(e.uuid,
          amount: e.amount, categoryId: e.categoryId, note: e.note);
      expect(m.version, 1);
    });

    test('an archived category it already has may stay', () async {
      final e = await record();
      await (db.update(db.expenseCategories)..where((c) => c.id.equals(12)))
          .write(const ExpenseCategoriesCompanion(active: Value(false)));
      final m = await svc.modify(e.uuid,
          amount: 20, categoryId: 12, note: e.note);
      expect(m.categoryName, 'Boulangerie');
    });

    test('cancel needs a reason, bumps the version, and is final', () async {
      final e = await record();
      await expectLater(svc.cancel(e.uuid, reason: ' '),
          refused('expense_cancel_reason_required'));
      final c = await svc.cancel(e.uuid, reason: 'Erreur', userId: 3);
      expect(c.status, ExpenseService.canceled);
      expect(c.version, 2);
      expect(c.cancelReason, 'Erreur');
      expect(c.canceledBy, 3);
      expect(c.canceledAt, isNotNull);
      await expectLater(svc.modify(e.uuid, amount: 1, categoryId: null, note: 'x'),
          refused('expense_already_canceled'));
      await expectLater(svc.cancel(e.uuid, reason: 'again'),
          refused('expense_already_canceled'));
    });

    test('each action has its own token', () async {
      final e = await record();
      granted.remove(Permissions.expenseUpdate);
      granted.remove(Permissions.expenseCancel);
      await expectLater(svc.modify(e.uuid, amount: 1, categoryId: null, note: 'x'),
          refused('expense_no_permission'));
      await expectLater(
          svc.cancel(e.uuid, reason: 'x'), refused('expense_no_permission'));
    });

    test('locked once its Z is closed', () async {
      final e = await record();
      await (db.update(db.zs)..where((z) => z.id.equals(zId)))
          .write(const ZsCompanion(status: Value('closed')));
      expect(await svc.isLocked(e), isTrue);
      await expectLater(svc.cancel(e.uuid, reason: 'x'), refused('expense_z_closed'));
      await expectLater(record(), refused('expense_z_closed'));
    });
  });

  group('totals', () {
    test('only active expenses count; cancelled on their own line', () async {
      await record(amount: 40);
      await record(amount: 10, categoryId: null);
      await record(amount: 5);
      final gone = await record(amount: 100);
      await svc.cancel(gone.uuid, reason: 'Erreur');

      final s = await ExpenseSummary.forSessions(db, [session.id]);
      expect(s.total, 55);
      expect(s.count, 3);
      expect(s.canceledTotal, 100);
      expect(s.canceledCount, 1);
      expect(s.byCategory.map((r) => (r.name, r.count, r.amount)).toList(), [
        ('Boulangerie', 2, 45.0),
        (null, 1, 10.0), // Uncategorized last
      ]);
      final email = s.toEmailJson();
      expect(email['total'], 55);
      expect((email['byCategory'] as List).first['categoryId'], 12);
    });

    test('expenses come off the expected cash everywhere', () async {
      final summary = SessionSummary(
        session: session,
        breakdown: const PaymentBreakdown(cash: 250),
        ticketCount: 1,
        expenses: const ExpenseSummary(total: 45.5, count: 1),
      );
      expect(summary.expectedCashAtEnd, 100 + 250 - 45.5);
      expect(summary.details['expensesTotal'], 45.5);

      expect(
          const CashMovements(
                  openingFloat: 100, cashSales: 250, cashExpenses: 45.5)
              .expectedCash,
          304.5);

      await record(amount: 45.5);
      final sections =
          await CashReportBuilder(db).build(sessionIds: [session.id]);
      expect(sections.cash.cashExpenses, 45.5);
      expect(sections.cash.expectedCash, 100 - 45.5);
      expect(sections.expenses.count, 1);
    });
  });

  group('sync', () {
    late List<List<Map<String, dynamic>>> sent;
    late Future<List<Map<String, dynamic>>?> Function(
        List<Map<String, dynamic>>) answer;

    ExpenseSync sync({
      Future<Map<String, dynamic>> Function(String, Map<String, dynamic>)?
          putOne,
    }) =>
        ExpenseSync(
          db,
          pushBulk: (items) async {
            sent.add(items);
            return answer(items);
          },
          putOne: putOne ?? (uuid, _) async => {'uuid': uuid, 'status': 'CREATED'},
          isNetworkFailure: DataSyncService.isNetworkFailure,
        );

    Future<Expense> row(String uuid) async => (await svc.byUuid(uuid))!;

    setUp(() => sent = []);

    test('sends the full state; acknowledged items leave the queue', () async {
      final a = await record(amount: 1);
      final b = await record(amount: 2);
      final c = await record(amount: 3);
      final d = await record(amount: 4);
      answer = (items) async => [
            {'uuid': a.uuid, 'status': 'CREATED', 'version': 1},
            {'uuid': b.uuid, 'status': 'DUPLICATE', 'version': 1},
            {
              'uuid': c.uuid,
              'status': 'RETRY',
              'error': {'code': 'SESSION_NOT_FOUND', 'message': 'not yet'},
            },
            // d is missing from the results.
          ];
      final r = await sync().run();
      expect(r.acknowledged, 2);
      expect(r.retry, 2);

      final body = sent.single.first;
      expect(body['uuid'], a.uuid);
      expect(body['version'], 1);
      expect(body['status'], 'ACTIVE');
      expect(body['zDay'], '2026-12-08');
      expect(body['sessionCode'], 'S1');
      expect(body['userId'], 7);
      expect(body['categoryName'], 'Boulangerie');

      expect((await row(a.uuid)).syncState, 'SYNCED');
      expect((await row(b.uuid)).syncState, 'SYNCED');
      final retried = await row(c.uuid);
      expect(retried.syncState, 'PENDING');
      expect(retried.attempts, 1);
      expect(retried.lastError, contains('SESSION_NOT_FOUND'));
      expect((await row(d.uuid)).syncState, 'PENDING');
      expect((await row(d.uuid)).lastError, 'NO_RESULT');
    });

    test('a rejected item is parked and not re-sent', () async {
      final a = await record();
      answer = (_) async => [
            {
              'uuid': a.uuid,
              'status': 'REJECTED',
              'error': {'code': 'NOTE_REQUIRED', 'message': 'blank'},
            },
          ];
      expect((await sync().run()).rejected, 1);
      final parked = await row(a.uuid);
      expect(parked.syncState, 'REJECTED');
      expect(parked.lastError, 'NOTE_REQUIRED: blank');
      await sync().run();
      expect(sent, hasLength(1));
    });

    test('a failed transport acknowledges nothing', () async {
      final a = await record();
      answer = (_) async => throw DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionError);
      final r = await sync().run();
      expect(r.stopped, isTrue);
      expect((await row(a.uuid)).syncState, 'PENDING');
    });

    test('an edit made during the push stays queued', () async {
      final a = await record();
      answer = (items) async {
        // The ack is for version 1; the cashier saved version 2 meanwhile.
        await db.customStatement(
            "UPDATE expenses SET version = 2 WHERE uuid = '${a.uuid}'");
        return [
          {'uuid': a.uuid, 'status': 'CREATED', 'version': 1},
        ];
      };
      await sync().run();
      expect((await row(a.uuid)).syncState, 'PENDING');
    });

    test('STALE takes the server state (a back-office cancel)', () async {
      final a = await record();
      final m = await svc.modify(a.uuid, amount: 10, categoryId: 12, note: 'Pain');
      answer = (_) async => [
            {
              'uuid': a.uuid,
              'status': 'STALE',
              'version': 3,
              'expense': {
                ...ExpenseService.toWire(m),
                'version': 3,
                'status': 'CANCELED',
                'canceledBy': 1,
                'canceledAtClient': '2026-12-08T14:00:00.000',
                'cancelReason': 'Back office',
              },
            },
          ];
      await sync().run();
      final local = await row(a.uuid);
      expect(local.status, 'CANCELED');
      expect(local.version, 3);
      expect(local.cancelReason, 'Back office');
      expect(local.syncState, 'SYNCED');
      expect(local.uuid, a.uuid);
    });

    test('falls back to one PUT each on a server with no bulk route', () async {
      final a = await record();
      final b = await record();
      answer = (_) async => null;
      final puts = <String>[];
      await sync(putOne: (uuid, body) async {
        puts.add(uuid);
        return {'uuid': uuid, 'status': 'CREATED'};
      }).run();
      expect(puts, [a.uuid, b.uuid]);
      expect((await row(b.uuid)).syncState, 'SYNCED');
    });

    test('a pulled server state applies only over a newer version', () async {
      final a = await record();
      await (db.update(db.expenses)..where((x) => x.uuid.equals(a.uuid)))
          .write(const ExpensesCompanion(syncState: Value('SYNCED')));
      final server = {
        ...ExpenseService.toWire(a),
        'version': 2,
        'status': 'CANCELED',
        'cancelReason': 'Back office',
      };
      expect(await sync().applyServerState(server), isTrue);
      expect((await row(a.uuid)).status, 'CANCELED');
      expect(await sync().applyServerState({...server, 'version': 1}), isFalse);
    });
  });
}
