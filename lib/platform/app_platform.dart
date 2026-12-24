import 'dart:io' as io;

import 'package:flutter/foundation.dart' show kIsWeb;

/// `dart:io`'s [io.Platform], safe to call in the browser: there every
/// `Platform` getter throws, so the web demo answers "no OS" instead — every
/// is* is false, and the strings and the environment are empty. On a till
/// each getter is exactly `Platform`'s.
abstract final class AppPlatform {
  static bool get isWeb => kIsWeb;
  static bool get isWindows => !kIsWeb && io.Platform.isWindows;
  static bool get isLinux => !kIsWeb && io.Platform.isLinux;
  static bool get isMacOS => !kIsWeb && io.Platform.isMacOS;
  static bool get isAndroid => !kIsWeb && io.Platform.isAndroid;
  static bool get isIOS => !kIsWeb && io.Platform.isIOS;

  static String get operatingSystem =>
      kIsWeb ? 'web' : io.Platform.operatingSystem;
  static String get operatingSystemVersion =>
      kIsWeb ? 'web' : io.Platform.operatingSystemVersion;
  static String get localHostname =>
      kIsWeb ? 'web-demo' : io.Platform.localHostname;
  static String get resolvedExecutable =>
      kIsWeb ? '' : io.Platform.resolvedExecutable;
  static String get pathSeparator => kIsWeb ? '/' : io.Platform.pathSeparator;
  static Map<String, String> get environment =>
      kIsWeb ? const {} : io.Platform.environment;
}
