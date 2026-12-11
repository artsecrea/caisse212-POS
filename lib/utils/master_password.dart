import 'super_admin_auth.dart';

/// The master password: signs in as any local user, or passes any admin
/// credential prompt for any listed user, with every permission. Each use is
/// written to the activity log under the impersonated user.
///
/// Today it is the super admin code (any bcrypt hash of the local
/// `yyyy-MM-dd`). This is the only place that decides what the master password
/// is: the login screen, admin mode and every admin-credential gate call it,
/// so changing the rule here changes it everywhere.
bool masterPasswordAccepted(String password, {DateTime? now}) =>
    superAdminCodeAccepted(password, now: now ?? DateTime.now());

/// The master staff PIN for the local day [day]: `yyyyMMdd` then `101169`
/// (owner's rule, 2026-12-11). It can never be a real staff PIN: those read
/// `[K][L][id]…` with L at least 1, and this one's second digit is 0.
String masterPinForDay(DateTime day) =>
    '${day.year.toString().padLeft(4, '0')}'
    '${day.month.toString().padLeft(2, '0')}'
    '${day.day.toString().padLeft(2, '0')}'
    '101169';

/// Whether [pin] is today's master staff PIN: on the PIN pad (sign-in, the
/// lock screen, approvals) it acts as an admin with every permission, and
/// each use is logged.
bool masterPinAccepted(String pin, {DateTime? now}) =>
    pin.replaceAll(RegExp(r'\s+'), '') ==
    masterPinForDay(now ?? DateTime.now());
