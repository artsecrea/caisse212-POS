import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:loggecrea/loggecrea.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/database/app_database.dart';
import '../providers/settings_provider.dart';
import '../utils/pos_log.dart';
import 'demo_catalogue.dart';
import 'page_reload.dart';

/// The browser build is always the demo: no server, no printers, sample data
/// in the visitor's own browser storage.
const bool kWebDemo = kIsWeb;

abstract final class WebDemo {
  static const _seededKey = 'web_demo_seeded';

  /// Runs once per launch, before the app is built: marks the terminal as a
  /// demo (so every server call is skipped) and fills an empty database.
  static Future<void> prepare(SharedPreferences prefs, AppDatabase db) async {
    await _loadMonospace();
    await prefs.setBool('is_demo_mode', true);
    await prefs.remove('api_base_url');
    await prefs.remove('server_access_token');

    final hasUsers =
        (await (db.select(db.users)..limit(1)).get()).isNotEmpty;
    if (hasUsers && (prefs.getBool(_seededKey) ?? false)) return;

    posLog('Web demo: seeding sample restaurant');
    await prefs.setString('pos_name', 'DEMO-WEB');
    await prefs.setInt('tenant_id', 0);
    await prefs.setString('business_name', 'Café Démo');
    await prefs.setString(SettingsKeys.language, 'fr');
    await prefs.setString(SettingsKeys.currency, 'DH');
    await prefs.setString('printer_language', 'fr');
    // A visitor has a real keyboard; the on-screen one only gets in the way.
    await prefs.setBool(SettingsKeys.showOnscreenKeyboard, false);
    if (!hasUsers) await DemoCatalogue(db).seed();
    await prefs.setBool(_seededKey, true);
  }

  /// Tickets, X/Z reports and codes ask for the 'monospace' family, which
  /// the browser's renderer does not have: without it their columns drift.
  static Future<void> _loadMonospace() async {
    try {
      final font = await rootBundle.load('assets/fonts/RobotoMono.ttf');
      await (FontLoader('monospace')..addFont(Future.value(font))).load();
      Logger.instance.info('Web demo: monospace font loaded (${font.lengthInBytes} bytes)');
    } catch (e) {
      Logger.instance.warning('Web demo: monospace font not loaded: $e');
    }
  }

  /// Starts the visitor over: an empty database and default settings, then
  /// a reload, which seeds the sample restaurant again.
  static Future<void> reset(SharedPreferences prefs) async {
    startFreshDemoDatabase();
    await prefs.clear();
    reloadPage();
  }
}
