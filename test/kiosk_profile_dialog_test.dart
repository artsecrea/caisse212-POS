import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/presentation/widgets/kiosk_profile_dialog.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/services/kiosk/kiosk_media_store.dart';
import 'package:caisse212/services/kiosk/kiosk_profile.dart';
import 'package:caisse212/utils/app_localizations.dart';

/// The kiosk settings dialog: every page lays out on a till screen in each
/// language, and picking a template then saving stores its look.
void main() {
  Future<ProviderContainer> pump(WidgetTester tester, {required String locale, required Size size}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final mediaDir = Directory.systemTemp.createTempSync('kiosk_dialog_test');
    addTearDown(() => mediaDir.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(overrides: [
      sharedPreferencesProvider.overrideWithValue(prefs),
      // Saving prunes this folder: never point it at a shared one.
      kioskMediaStoreProvider.overrideWithValue(KioskMediaStore(() async => mediaDir)),
    ]);
    addTearDown(container.dispose);
    await container.read(kioskProfileProvider.notifier).save(const KioskProfile(
          enabled: true,
          media: [KioskMedia(type: 'video', url: '/kiosk/v1/assets/media/0123456789abcdef.mp4')],
        ));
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
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: FilledButton(
                onPressed: () => showDialog<void>(context: context, builder: (_) => const KioskProfileDialog()),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    // The translations load asynchronously.
    await tester.pumpAndSettle();
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return container;
  }

  for (final size in const [Size(1366, 768), Size(1920, 1080)]) {
    for (final locale in const ['fr', 'en', 'ar']) {
      testWidgets('every page lays out at $size in $locale', (tester) async {
        await pump(tester, locale: locale, size: size);
        final l = await AppLocalizations.delegate.load(Locale(locale));
        for (final key in const [
          'kiosk_section_ordering',
          'kiosk_section_appearance',
          'kiosk_section_brand',
          'kiosk_section_order_type_photos',
          'kiosk_section_languages',
        ]) {
          await tester.tap(find.text(l.translate(key)).first);
          await tester.pumpAndSettle();
          // Scroll the page to its end so every row is built and laid out.
          await tester.drag(find.byType(ListView).last, const Offset(0, -4000));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: key);
        }
      });
    }
  }

  testWidgets('picking a template and saving stores its look', (tester) async {
    final container = await pump(tester, locale: 'fr', size: const Size(1366, 768));
    final l = await AppLocalizations.delegate.load(const Locale('fr'));
    await tester.tap(find.text(l.translate('kiosk_tpl_signature')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.save));
    await tester.pumpAndSettle();
    final saved = container.read(kioskProfileProvider);
    expect(saved.template, 'signature');
    expect(saved.themeMode, 'dark');
    expect(saved.primaryColor, '#C8A96A');
    expect(saved.accentColor, '#C8A96A');
    expect(saved.media, hasLength(1));
  });
}
