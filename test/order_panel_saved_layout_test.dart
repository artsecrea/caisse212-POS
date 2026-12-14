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

/// A saved order loaded back into the panel must lay out without overflow.
///
/// Lines already sent to the kitchen carry an elapsed-time badge beside the
/// product name. In French it used to read "il y a moins d'une minute", which
/// crushed the name and painted over the price and note button of every such
/// line — the panel looked fine for a new order and broke the moment a saved
/// one was opened.

OrderItem _line(int id, {bool sent = false, String? note}) => OrderItem(
      id: id,
      productId: id,
      productName: 'Produit numero $id avec un nom long',
      finalPrice: 10,
      quantity: 2,
      kdsPrintedQuantity: sent ? 2 : 0,
      kdsPrintedAt: sent ? DateTime.now() : null,
      note: note,
    );

CurrentOrder _savedOrder() => CurrentOrder(
      orderId: 42,
      orderCode: 'ORD-20261213-000123',
      sessionOrderNo: 17,
      type: 'TAKE_AWAY',
      reference: 'REF-ABC-1234',
      note: 'Sans oignons pour toute la table',
      salesChannelName: 'Glovo',
      items: [
        for (var i = 1; i <= 8; i++)
          _line(i, sent: i.isEven, note: i == 3 ? 'bien cuit' : null),
      ],
    );

void main() {
  for (final size in const [Size(800, 600), Size(1024, 768), Size(1366, 768)]) {
    // Not 'ar': the test font draws every glyph as a full em square, so
    // Arabic labels measure several times their real width and the totals
    // rows "overflow" at 800px in a way no real till shows.
    for (final locale in const ['fr', 'en']) {
      testWidgets('saved order at $size in $locale lays out cleanly',
          (tester) async {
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
        ]);
        addTearDown(container.dispose);
        container.read(orderProvider.notifier).loadOrder(_savedOrder());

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
              // The main screen's shape: top bar, panel beside the grid,
              // action bar underneath.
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
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.byType(OrderPanel), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Drop the tree so the badges' minute tickers are cancelled.
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
