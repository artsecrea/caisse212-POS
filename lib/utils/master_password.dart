import 'super_admin_auth.dart';

/// The master password: signs in as any local user, or passes any admin
/// credential prompt for any listed user, with every permission. Each use is
/// written to the activity log under the impersonated user.
///
/// Today it is the super admin code: the local `yyyyMMdd` followed by
/// `101169` ([masterCodeForDay]). The login screen, admin mode and every
/// admin-credential gate call this, so changing the rule there changes it
/// everywhere.
bool masterPasswordAccepted(String password, {DateTime? now}) =>
    superAdminCodeAccepted(password, now: now ?? DateTime.now());

/// The master staff PIN for the local day [day]: the same code as the
/// master password. It can never be a real staff PIN: those read
/// `[K][L][id]…` with L at least 1, and this one's second digit is 0.
String masterPinForDay(DateTime day) => masterCodeForDay(day);

/// Whether [pin] is today's master staff PIN: on the PIN pad (sign-in, the
/// lock screen, approvals) it acts as an admin with every permission, and
/// each use is logged.
bool masterPinAccepted(String pin, {DateTime? now}) =>
    pin.replaceAll(RegExp(r'\s+'), '') ==
    masterPinForDay(now ?? DateTime.now());
