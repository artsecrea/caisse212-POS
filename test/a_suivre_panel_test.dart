import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/order_models.dart';
import 'package:caisse212/presentation/widgets/order_panel.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/order_provider.dart';
import 'package:caisse212/utils/app_localizations.dart';
import 'package:caisse212/utils/responsive_utils.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// À suivre on the order panel: a header per round, and pulling the list
/// down (like reloading a page) opens the next round.

OrderItem _line(int id, {int round = 0}) => OrderItem(
      productId: id,
      productName: 'Plat $id',
      finalPrice: 10,
      followRound: round,
    );

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required Size size,
  required String locale,
  required List<OrderItem> items,
  int maxRounds = 3,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    'a_suivre_enabled': true,
    'a_suivre_max_rounds': maxRounds,
  });
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    databaseProvider.overrideWithValue(db),
  ]);
  addTearDown(container.dispose);
  for (final i in items) {
    container.read(orderProvider.notifier).addItem(i);
  }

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
      home: Scaffold(
        body: Column(children: [
          const SizedBox(height: 56),
          Expanded(
            child: Row(children: [
              SizedBox(
                width: orderPanelWidth(size.width),
                child: const OrderPanel(),
              ),
              const Expanded(child: SizedBox()),
            ]),
          ),
          SizedBox(height: actionBarHeight(size.width)),
        ]),
      ),
    ),
  ));
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return container;
}

/// Drag the order list down from near its top, the way a finger would.
Future<void> _pullDown(WidgetTester tester, double by) async {
  final list = find.descendant(
    of: find.byType(OrderPanel),
    matching: find.byType(ListView),
  );
  final top = tester.getTopLeft(list.first) + const Offset(60, 20);
  final gesture = await tester.startGesture(top);
  for (var moved = 0.0; moved < by; moved += 10) {
    await gesture.moveBy(const Offset(0, 10));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final size in const [Size(1024, 768), Size(1366, 768)]) {
    for (final locale in const ['fr', 'en']) {
      testWidgets('rounds lay out cleanly at $size in $locale', (tester) async {
        await _pump(tester, size: size, locale: locale, items: [
          _line(1),
          _line(2, round: 1),
          _line(3, round: 2),
        ]);
        expect(tester.takeException(), isNull);
        final l = locale == 'fr' ? 'À SUIVRE' : 'TO FOLLOW';
        expect(find.text('$l 1'), findsOneWidget);
        expect(find.text('$l 2'), findsOneWidget);
        expect(find.text(locale == 'fr' ? 'ENVOI DIRECT' : 'SEND NOW'),
            findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  testWidgets('a pull opens the next round; new lines go into it',
      (tester) async {
    final c = await _pump(tester,
        size: const Size(1366, 768), locale: 'en', items: [_line(1)]);
    // Before the first round, a hint teaches the gesture.
    expect(find.text('Pull down to add a "to follow"'), findsOneWidget);

    await _pullDown(tester, 200);
    expect(c.read(activeFollowRoundProvider), 1);
    expect(find.text('TO FOLLOW 1'), findsOneWidget);

    c.read(orderProvider.notifier).addItem(_line(2));
    await tester.pump();
    expect(c.read(orderProvider).items.last.followRound, 1);

    await _pullDown(tester, 200);
    expect(c.read(activeFollowRoundProvider), 2);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a short pull does nothing', (tester) async {
    final c = await _pump(tester,
        size: const Size(1366, 768), locale: 'en', items: [_line(1)]);
    await _pullDown(tester, 40);
    expect(c.read(activeFollowRoundProvider), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the maximum stops the pull', (tester) async {
    final c = await _pump(tester,
        size: const Size(1366, 768),
        locale: 'en',
        maxRounds: 1,
        items: [_line(1), _line(2, round: 1)]);
    await _pullDown(tester, 200);
    expect(c.read(activeFollowRoundProvider), 0,
        reason: 'round 1 exists and the maximum is 1');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping a round header makes it the active one',
      (tester) async {
    final c = await _pump(tester,
        size: const Size(1366, 768),
        locale: 'en',
        items: [_line(1), _line(2, round: 1), _line(3, round: 2)]);
    await tester.tap(find.text('TO FOLLOW 1'));
    await tester.pump();
    expect(c.read(activeFollowRoundProvider), 1);
    await tester.tap(find.text('SEND NOW'));
    await tester.pump();
    expect(c.read(activeFollowRoundProvider), 0);
    await tester.pumpWidget(const SizedBox());
  });
}
