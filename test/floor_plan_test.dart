import 'package:dio/dio.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/floor_plan.dart';
import 'package:caisse212/presentation/widgets/floor_plan_view.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/services/api_service.dart';
import 'package:caisse212/services/data_sync_service.dart';
import 'package:caisse212/utils/app_localizations.dart';

/// Floor plans for the table picker (GET /api/pos/floor-plans): parsed from
/// the back office's contract, cached for offline use, drawn read-only with
/// the till's own table states on top.

/// The contract's example entry, plus a shared area with no floor.
final _reply = <Map<String, dynamic>>[
  {
    'areaId': 12,
    'areaName': 'Salle',
    'floor': 0,
    'background': {'url': 'https://x/plan.png', 'width': 1600, 'height': 900},
    'decor': [
      {
        'kind': 'BAR',
        'label': 'Bar',
        'color': '#8B5A2B',
        'layout': {
          'shape': 'RECT', 'x': 0.05, 'y': 0.1, 'w': 0.3, 'h': 0.08,
          'rotation': 0, 'z': 0
        }
      }
    ],
    'tables': [
      {
        'tableId': 31, 'name': 'T1', 'capacity': 4, 'state': 'FREE',
        'isReservable': true,
        'layout': {
          'shape': 'CIRCLE', 'x': 0.1, 'y': 0.2, 'w': 0.1, 'h': 0.1,
          'rotation': 0, 'z': 1
        }
      }
    ],
    'unplacedTableIds': [32, 33],
  },
  {
    'areaId': 40,
    'areaName': 'Terrasse',
    'floor': null,
    'background': null,
    'decor': [],
    'tables': [],
    'unplacedTableIds': [],
  },
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the contract', () {
    test('the example entry reads in full', () {
      final plans = FloorPlan.listFromJson(_reply);
      expect(plans.map((p) => p.areaId), [12, 40]);
      final salle = plans.first;
      expect(salle.floor, 0);
      expect(salle.background!.url, 'https://x/plan.png');
      expect(salle.aspectRatio, closeTo(16 / 9, 1e-9));
      expect(salle.decor.single.kind, 'BAR');
      expect(parsePlanColor(salle.decor.single.color), 0xFF8B5A2B);
      final t1 = salle.tables.single;
      expect(t1.tableId, 31);
      expect(t1.layout.shape, PlanShape.circle);
      expect(t1.layout.z, 1);
      expect(salle.unplacedTableIds, [32, 33]);
    });

    test('an area with no image and no placed table still appears', () {
      final terrasse = FloorPlan.listFromJson(_reply).last;
      expect(terrasse.floor, isNull);
      expect(terrasse.background, isNull);
      expect(terrasse.hasDrawing, isFalse);
    });

    test('a malformed shape costs only itself', () {
      final plan = FloorPlan.fromJson({
        'areaId': 1,
        'areaName': 'A',
        'tables': [
          {'tableId': 1, 'name': 'ok',
            'layout': {'x': 0, 'y': 0, 'w': 0.1, 'h': 0.1}},
          {'tableId': 2, 'name': 'no layout'},
          {'tableId': 3, 'name': 'zero size',
            'layout': {'x': 0, 'y': 0, 'w': 0, 'h': 0.1}},
          'garbage',
        ],
        'decor': [{'kind': 'WALL'}],
        'unplacedTableIds': [4, 'x', null],
      })!;
      expect(plan.tables.map((t) => t.tableId), [1]);
      expect(plan.tables.single.layout.shape, PlanShape.rect,
          reason: 'an unknown or missing shape draws as a rectangle');
      expect(plan.decor, isEmpty);
      expect(plan.unplacedTableIds, [4]);
      expect(FloorPlan.fromJson({'areaName': 'no id'}), isNull);
    });

    test('floors in order, "no floor" last', () {
      FloorPlan at(int? floor) =>
          FloorPlan(areaId: floor ?? -1, areaName: '', floor: floor);
      expect(floorsOf([at(null), at(2), at(0), at(2)]), [0, 2, null]);
    });

    test('colours: #RRGGBB, #AARRGGBB, or nothing', () {
      expect(parsePlanColor('#00FF00'), 0xFF00FF00);
      expect(parsePlanColor('80112233'), 0x80112233);
      expect(parsePlanColor('red'), isNull);
      expect(parsePlanColor(null), isNull);
    });
  });

  group('letterboxing', () {
    test('a wide plan in a tall box is centred vertically', () {
      final r = letterbox(const Size(800, 800), 16 / 9);
      expect(r.width, 800);
      expect(r.height, closeTo(450, 1e-9));
      expect(r.top, closeTo(175, 1e-9));
      expect(r.left, 0);
    });

    test('a tall plan in a wide box is centred horizontally', () {
      final r = letterbox(const Size(1000, 500), 1);
      expect(r, const Rect.fromLTWH(250, 0, 500, 500));
    });
  });

  group('the sync', () {
    late AppDatabase db;
    late _PlanApi api;
    late DataSyncService sync;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      api = _PlanApi(prefs);
      sync = DataSyncService(db, api, prefs);
    });
    tearDown(() => db.close());

    Future<List<int>> cached() async => [
          for (final r in await (db.select(db.floorPlans)
                ..orderBy([(t) => OrderingTerm(expression: t.sortIndex)]))
              .get())
            r.areaId
        ];

    test('stores every area in the server order', () async {
      api.reply = _reply;
      await sync.syncFloorPlans();
      expect(await cached(), [12, 40]);
    });

    test('a newer pull replaces the old one, deletions included', () async {
      api.reply = _reply;
      await sync.syncFloorPlans();
      api.reply = [_reply.last];
      await sync.syncFloorPlans();
      expect(await cached(), [40]);
    });

    test('an older backend (404) or a failure keeps the last plans',
        () async {
      api.reply = _reply;
      await sync.syncFloorPlans();
      api.reply = null;
      await sync.syncFloorPlans();
      expect(await cached(), [12, 40]);
      api.fail = true;
      await sync.syncFloorPlans(); // never throws
      expect(await cached(), [12, 40]);
    });

    test('a suspicious empty reply never wipes the plans', () async {
      api.reply = _reply;
      await sync.syncFloorPlans();
      api.reply = [];
      await sync.syncFloorPlans();
      expect(await cached(), [12, 40]);
    });
  });

  group('the plan view', () {
    testWidgets('draws the till\'s state, lists unplaced tables, picks on tap',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final picked = <int>[];

      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        floorPlansProvider.overrideWith(
            (ref) => Stream.value(FloorPlan.listFromJson(_reply))),
        areaTablesProvider.overrideWith((ref) => Stream.value([
              // T1 is occupied on THIS till, whatever the server says.
              AreaTable(id: 31, name: 'T1', capacity: 4, areaId: 12,
                  orderId: 7, tableState: 'FREE',
                  createdAt: DateTime(2026), updatedAt: DateTime(2026)),
              AreaTable(id: 32, name: 'T2', capacity: 2, areaId: 12,
                  tableState: 'FREE',
                  createdAt: DateTime(2026), updatedAt: DateTime(2026)),
            ])),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: Scaffold(
            body: FloorPlanView(
              initialAreaId: 12,
              matches: (_) => true,
              onSelect: (t) => picked.add(t.id),
            ),
          ),
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(tester.takeException(), isNull);

      // Floors: "Floor 0" and "No floor"; the plan of Salle is shown.
      expect(find.text('Floor 0'), findsOneWidget);
      expect(find.text('No floor'), findsOneWidget);
      // Decor is drawn but cannot be tapped.
      expect(find.text('Bar'), findsOneWidget);
      // T2 has no position: listed beside the plan. T33 is unknown to the
      // till, so it is not offered at all.
      expect(find.text('Not on the plan'), findsOneWidget);

      await tester.tap(find.text('T1'));
      await tester.tap(find.text('T2'));
      expect(picked, [31, 32]);

      // The area with nothing drawn explains itself rather than going blank.
      await tester.tap(find.text('No floor'));
      await tester.pump();
      expect(find.textContaining('no plan yet'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('zooms with the buttons, moves with one finger, still picks',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final picked = <int>[];
      final container = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        floorPlansProvider.overrideWith(
            (ref) => Stream.value(FloorPlan.listFromJson(_reply))),
        areaTablesProvider.overrideWith((ref) => Stream.value([
              AreaTable(id: 31, name: 'T1', capacity: 4, areaId: 12,
                  tableState: 'FREE',
                  createdAt: DateTime(2026), updatedAt: DateTime(2026)),
            ])),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [Locale('en')],
          home: Scaffold(
            body: FloorPlanView(
              initialAreaId: 12,
              matches: (_) => true,
              onSelect: (t) => picked.add(t.id),
            ),
          ),
        ),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      // On screen, after the zoom transform (getSize would be pre-zoom).
      Size tableSize() => tester.getRect(find.text('T1')).size;
      Offset tableAt() => tester.getCenter(find.text('T1'));

      final before = tableSize();
      // Nothing to fit or zoom out of yet.
      expect(find.text('100%  ·  drag to move'), findsNothing);

      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.add));
      await tester.pumpAndSettle();
      expect(find.textContaining('225%'), findsOneWidget);
      expect(tableSize().width, greaterThan(before.width * 2));

      // One finger moves the zoomed plan: T1 (top-left) comes into view.
      final start = tableAt();
      await tester.dragFrom(const Offset(600, 400), const Offset(400, 300));
      await tester.pumpAndSettle();
      final moved = tableAt();
      expect(moved.dx, greaterThan(start.dx));
      expect(moved.dy, greaterThan(start.dy));

      // A table is still a tap away while zoomed.
      await tester.tap(find.text('T1'));
      expect(picked, [31]);

      // Fit puts it back.
      await tester.tap(find.byIcon(Icons.fit_screen));
      await tester.pumpAndSettle();
      expect(find.textContaining('%  ·'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

class _PlanApi extends ApiService {
  _PlanApi(super.prefs);
  List<dynamic>? reply;
  bool fail = false;

  @override
  Future<List<dynamic>?> fetchFloorPlans() async {
    if (fail) {
      throw DioException(requestOptions: RequestOptions(path: '/x'));
    }
    return reply;
  }
}
