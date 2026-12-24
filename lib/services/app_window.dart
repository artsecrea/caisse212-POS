
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../platform/process_exit.dart';
import '../platform/app_platform.dart';

/// Fullscreen and process exit for the desktop till.
///
/// On Windows both go around window_manager: its fullscreen desynced the
/// Flutter view from the window (the till stopped answering taps), and a plain
/// `exit(0)` can hang in DLL teardown while plugin threads (printers, mDNS,
/// audio) are still alive — the "frozen on exit" report.
class AppWindow {
  AppWindow._();

  static const _channel = MethodChannel('caisse212/window');

  static bool get _isDesktop =>
      !kIsWeb && (AppPlatform.isLinux || AppPlatform.isWindows || AppPlatform.isMacOS);

  static Future<bool> isFullScreen() async {
    if (!_isDesktop) return false;
    if (AppPlatform.isWindows) {
      try {
        return await _channel.invokeMethod<bool>('isFullScreen') ?? false;
      } on MissingPluginException {
        // Runner built before the channel existed.
      }
    }
    return windowManager.isFullScreen();
  }

  /// Returns the state the window ended up in.
  static Future<bool> setFullScreen(bool on) async {
    if (!_isDesktop) return false;
    if (AppPlatform.isWindows) {
      try {
        return await _channel.invokeMethod<bool>('setFullScreen', on) ?? on;
      } on MissingPluginException {
        // Runner built before the channel existed.
      }
    }
    await windowManager.setFullScreen(on);
    return on;
  }

  /// Ends the process now. Callers have already flushed what matters: every
  /// database write the app awaited is committed, and unsynced rows stay
  /// queued for the next launch.
  static Never terminate() => terminateProcessNow();

}
