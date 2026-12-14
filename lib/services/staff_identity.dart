import 'package:drift/drift.dart';

import '../data/database/app_database.dart';

/// Who a PIN or a badge belongs to: a POS user or a waiter.
enum StaffKind { user, waiter }

/// The minimum PIN length the backend generates (user ruling 2026-12-10).
const int kStaffPinMinLength = 10;

/// A PIN or a badge read as text: no spaces, upper case. Reader wedges send
/// the UID with a trailing Enter and sometimes a space every byte.
///
/// The backend generates PINs as `[K][L][id][random]` (K 1 = user,
/// 2 = waiter, L = digits in the id), so two PINs can't collide; the till
/// needs only equality (docs/STAFF_ID_CONTRACT.md).
String normalizeStaffSecret(String raw) =>
    raw.replaceAll(RegExp(r'\s+'), '').toUpperCase();

/// What the backend accepts as a badge once normalized: 4 to 64 of
/// A-Z 0-9 : _ - (it answers 400 otherwise).
bool isValidStaffBadge(String badge) =>
    RegExp(r'^[A-Z0-9:_-]{4,64}$').hasMatch(badge);

/// Someone who identified at the till.
class StaffIdentity {
  final StaffKind kind;
  final int id;

  /// The user row: the person themselves, or the user a waiter is linked to.
  /// Null for a waiter with no linked user.
  final User? user;
  final Waiter? waiter;

  /// How they identified.
  final bool viaBadge;

  /// Today's master PIN: [user] is the signed-in user made admin.
  final bool viaMaster;

  const StaffIdentity({
    required this.kind,
    required this.id,
    this.user,
    this.waiter,
    this.viaBadge = false,
    this.viaMaster = false,
  });

  /// [user] acting as an admin with every permission, by the master PIN.
  factory StaffIdentity.master(User user) => StaffIdentity(
        kind: StaffKind.user,
        id: user.id,
        user: user.copyWith(type: 'admin'),
        viaMaster: true,
      );

  bool get isWaiter => kind == StaffKind.waiter;

  String get name {
    final w = waiter;
    if (w != null) return '${w.firstName} ${w.lastName ?? ''}'.trim();
    final u = user!;
    final display = u.displayName;
    if (display != null && display.isNotEmpty) return display;
    final full = '${u.firstName} ${u.lastName}'.trim();
    return full.isEmpty ? u.username : full;
  }
}

/// Finds the person behind a PIN or a badge in the local tables.
class StaffIdentityService {
  final AppDatabase _db;

  StaffIdentityService(this._db);

  /// Every user of the till, by name — the "use a password" picker.
  Future<List<User>> allUsers() => (_db.select(_db.users)
        ..orderBy([(u) => OrderingTerm(expression: u.firstName)]))
      .get();

  Future<User?> userById(int id) =>
      (_db.select(_db.users)..where((u) => u.id.equals(id))).getSingleOrNull();

  /// Who the master PIN signs in as when nobody is signed in yet: the first
  /// admin of the till, else its first user.
  Future<User?> masterSignInUser() async {
    final users = await (_db.select(_db.users)
          ..orderBy([(u) => OrderingTerm(expression: u.id)]))
        .get();
    for (final u in users) {
      if (u.type.toLowerCase().replaceAll('pos_', '') == 'admin') return u;
    }
    return users.isEmpty ? null : users.first;
  }

  /// The person [raw] identifies, or null. The badge is tried first, then
  /// the PIN. [allowPin] false = badge only.
  Future<StaffIdentity?> identify(String raw, {bool allowPin = true}) async {
    final secret = normalizeStaffSecret(raw);
    if (secret.isEmpty) return null;
    final byBadge = await _find(secret, badge: true);
    if (byBadge != null) return byBadge;
    if (!allowPin || secret.length < kStaffPinMinLength) return null;
    return _find(secret, badge: false);
  }

  Future<StaffIdentity?> _find(String secret, {required bool badge}) async {
    final u = await (_db.select(_db.users)
          ..where((t) => (badge ? t.staffBadge : t.staffPin).equals(secret))
          ..limit(1))
        .getSingleOrNull();
    if (u != null) {
      return StaffIdentity(
          kind: StaffKind.user, id: u.id, user: u, viaBadge: badge);
    }
    final w = await (_db.select(_db.waiters)
          ..where((t) =>
              (badge ? t.staffBadge : t.staffPin).equals(secret) &
              t.isActive.equals(true))
          ..limit(1))
        .getSingleOrNull();
    if (w == null) return null;
    final linked = w.userId == null
        ? null
        : await (_db.select(_db.users)
              ..where((t) => t.id.equals(w.userId!)))
            .getSingleOrNull();
    return StaffIdentity(
        kind: StaffKind.waiter,
        id: w.id,
        waiter: w,
        user: linked,
        viaBadge: badge);
  }
}

/// Slows down guessing: after [maxFailures] wrong tries in a row the keypad
/// refuses everything for [cooldown]. A badge read counts like a PIN — a
/// stranger's card is a wrong try too.
class StaffAttemptGuard {
  final int maxFailures;
  final Duration cooldown;
  final DateTime Function() _now;

  int _failures = 0;
  DateTime? _blockedUntil;

  StaffAttemptGuard({
    this.maxFailures = 5,
    this.cooldown = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// How long entry stays refused, or null when it is open.
  Duration? get remaining {
    final until = _blockedUntil;
    if (until == null) return null;
    final left = until.difference(_now());
    if (left <= Duration.zero) {
      _blockedUntil = null;
      return null;
    }
    return left;
  }

  void success() {
    _failures = 0;
    _blockedUntil = null;
  }

  void failure() {
    _failures++;
    if (_failures >= maxFailures) {
      _failures = 0;
      _blockedUntil = _now().add(cooldown);
    }
  }
}
