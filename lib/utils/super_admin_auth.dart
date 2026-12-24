import 'dart:io' show Platform;
import '../platform/app_platform.dart';

/// Taps on the caisse logo that open the super admin prompt.
const int kSuperAdminTapCount = 20;

/// A pause longer than this between taps starts the count again, so twenty
/// idle taps spread over a shift never add up to an unlock.
const Duration kSuperAdminTapWindow = Duration(seconds: 2);

/// Super admin mode exists on the desktop tills only.
bool get superAdminPlatformSupported =>
    AppPlatform.isWindows || AppPlatform.isLinux;

/// Today's code: the local date as `yyyyMMdd` followed by `101169` (owner's
/// rule, 2026-12-12). It is at once the super admin code, the master password
/// and the master staff PIN, and it changes at midnight.
String masterCodeForDay(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}'
    '${day.month.toString().padLeft(2, '0')}'
    '${day.day.toString().padLeft(2, '0')}'
    '101169';

/// Whether [code] is today's code. Spaces and line breaks are ignored.
bool superAdminCodeAccepted(String code, {required DateTime now}) =>
    code.replaceAll(RegExp(r'\s+'), '') == masterCodeForDay(now);
