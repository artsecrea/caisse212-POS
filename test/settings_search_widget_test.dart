import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/presentation/settings/settings_screen.dart';
import 'package:caisse212/providers/admin_elevation_provider.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/utils/app_localizations.dart';

void main() {
  testWidgets('search finds the automatic Z close and opens it in view',
      (t) async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    final prefs = await SharedPreferences.getInstance();
    t.view.physicalSize = const Size(1400, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);

    await t.pumpWidget(ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith((ref) => CurrentUser(
            1, 'admin', '', 'Ad', 'Min', 'admin', null, null, null, '',
            DateTime(2026), DateTime(2026), null)),
        adminElevationProvider.overrideWith(
            (ref) => const AdminElevation(adminId: 1, adminUsername: 'admin')),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        supportedLocales: const [Locale('en')],
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: const Scaffold(body: SettingsScreen()),
      ),
    ));
    await t.pump();
    expect(t.takeException(), isNull);

    await t.enterText(find.byType(TextField).first, 'close the z auto');
    await t.pump();
    final hit = find.text('Close the Z automatically');
    expect(hit, findsOneWidget, reason: 'listed as a search result');
    expect(
        find.text(AppLocalizations(const Locale('en'))
            .translate('session_close_rules')),
        findsWidgets);

    await t.tap(hit);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    // Now on the section page itself, scrolled to the switch.
    final sw = find.widgetWithText(SwitchListTile, 'Close the Z automatically');
    expect(sw, findsOneWidget);
    final y = t.getCenter(sw).dy;
    expect(y, inInclusiveRange(0, 900), reason: 'scrolled into view');
    expect(find.text('Close time'), findsOneWidget);

    // Turning it on is saved.
    await t.tap(sw);
    await t.pumpAndSettle();
    expect(prefs.getBool('z_clock_close_enabled'), isTrue);
    await t.pump(const Duration(seconds: 2)); // let the highlight fade
  });
}
