import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/floor_plan.dart';
import 'package:caisse212/presentation/widgets/table_selection_dialog.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/utils/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The table picker is the whole screen: its bars must fit a small till, and
/// the plan must get the space under them rather than a strip at the bottom.

final _plans = FloorPlan.listFromJson([
  {
    'areaId': 1,
    'areaName': 'Salle',
    'floor': 0,
    'background': {'url': 'https://example.invalid/p.png', 'width': 1600, 'height': 900},
    'tables': [
      {
        'tableId': 11,
        'name': 'T1',
        'layout': {'shape': 'RECT', 'x': 0.1, 'y': 0.1, 'w': 0.1, 'h': 0.15},
      },
    ],
  },
]);

AreaTable _table(int id, int areaId, {int? orderId}) => AreaTable(
      id: id,
      name: 'T${id - 10}',
      capacity: 4,
      areaId: areaId,
      orderId: orderId,
      tableState: 'FREE',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

Future<void> _pump(WidgetTester tester, Size size, String locale) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    databaseProvider.overrideWithValue(db),
    floorPlansProvider.overrideWith((ref) => Stream.value(_plans)),
    areasProvider.overrideWith((ref) => Stream.value([
          Area(id: 1, name: 'Salle', createdAt: DateTime(2026), updatedAt: DateTime(2026)),
          Area(id: 2, name: 'Terrasse', createdAt: DateTime(2026), updatedAt: DateTime(2026)),
        ])),
    areaTablesProvider.overrideWith((ref) => Stream.value([
          _table(11, 1, orderId: 5),
          for (var i = 12; i < 30; i++) _table(i, i.isEven ? 1 : 2),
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
      supportedLocales: [Locale(locale)],
      locale: Locale(locale),
      home: const Scaffold(body: TableSelectionDialog()),
    ),
  ));
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  for (final size in const [Size(1024, 768), Size(1366, 768), Size(1920, 1080)]) {
    for (final locale in const ['fr', 'en']) {
      testWidgets('picker fits at $size in $locale, grid and plan',
          (tester) async {
        await _pump(tester, size, locale);
        // The picker remembers its view for the run: start from the grid.
        await tester.tap(find.byIcon(Icons.grid_view));
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        // Area tabs carry their occupancy.
        expect(find.textContaining('Salle'), findsWidgets);

        // Switch to the plan: it must take the screen under the bars.
        await tester.tap(find.byIcon(Icons.map_outlined));
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(tester.takeException(), isNull);
        final canvas = tester.getRect(find.byType(InteractiveViewer));
        expect(canvas.height, greaterThan(size.height * 0.6),
            reason: 'the plan gets most of the screen, not a strip');
        expect(find.text('T1'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
