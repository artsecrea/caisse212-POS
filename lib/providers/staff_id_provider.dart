import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/models/staff_id_settings.dart';
import '../services/staff_identity.dart';
import 'database_providers.dart';

/// Staff PIN / badge settings (docs/STAFF_ID_CONTRACT.md), one JSON blob per
/// terminal.
class StaffIdSettingsNotifier extends StateNotifier<StaffIdSettings> {
  static const prefsKey = 'staff_id_settings';
  final SharedPreferences _prefs;

  StaffIdSettingsNotifier(this._prefs) : super(_load(_prefs));

  static StaffIdSettings _load(SharedPreferences prefs) {
    final raw = prefs.getString(prefsKey);
    if (raw == null) return const StaffIdSettings();
    try {
      return StaffIdSettings.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map));
    } catch (_) {
      return const StaffIdSettings();
    }
  }

  Future<void> update(StaffIdSettings next) async {
    state = next;
    await _prefs.setString(prefsKey, jsonEncode(next.toJson()));
  }
}

final staffIdSettingsProvider =
    StateNotifierProvider<StaffIdSettingsNotifier, StaffIdSettings>((ref) {
  return StaffIdSettingsNotifier(ref.watch(sharedPreferencesProvider));
});

final staffIdentityServiceProvider = Provider<StaffIdentityService>((ref) {
  return StaffIdentityService(ref.watch(databaseProvider));
});

/// The permissions [identity] works with: their own as a user, their linked
/// user's as a waiter, else the terminal's waiter defaults. Built from the
/// settings each time, so changing the defaults applies at once.
CurrentUser staffPermissionUser(
    StaffIdentity identity, StaffIdSettings settings) {
  final linked = identity.user;
  if (linked != null) {
    final u = CurrentUser.fromUser(linked);
    // A waiter keeps their own name on screen; the user lends permissions.
    return identity.isWaiter ? u.copyWith(displayName: identity.name) : u;
  }
  final w = identity.waiter!;
  return CurrentUser(
    // Negative: never mistaken for a users-table id.
    -w.id,
    'waiter:${w.id}',
    '',
    w.firstName,
    w.lastName ?? '',
    'waiter',
    w.imageUrl,
    null,
    null,
    settings.waiterDefaultPermissions.join(','),
    w.createdAt,
    w.updatedAt,
    null,
  );
}

/// Who is working the till right now, in "identify to work" mode.
class StaffLockState {
  /// The last person who identified. Null until someone has.
  final StaffIdentity? operator;

  /// The till is covered by the lock screen, waiting for a PIN or a badge.
  final bool locked;

  /// The signed-in session owner when [operator] identified. A new sign-in
  /// (another owner) makes this state stale without anyone resetting it.
  final int? ownerId;

  /// The mode is paused until the owner logs out (the badge reader broke,
  /// someone forgot their PIN): the owner works the till as without the mode.
  final bool paused;

  const StaffLockState(
      {this.operator, this.locked = false, this.ownerId, this.paused = false});
}

class StaffLockNotifier extends StateNotifier<StaffLockState> {
  final DateTime Function() _now;
  DateTime _lastActivity;

  StaffLockNotifier({DateTime Function()? now})
      : _now = now ?? DateTime.now,
        _lastActivity = (now ?? DateTime.now)(),
        super(const StaffLockState());

  DateTime get lastActivity => _lastActivity;

  /// A touch or a key on the till.
  void touch() => _lastActivity = _now();

  /// Whether the till has sat untouched for [seconds] (0 = never locks).
  bool idleFor(int seconds) =>
      seconds > 0 &&
      _now().difference(_lastActivity) >= Duration(seconds: seconds);

  void lock({required int ownerId}) {
    if (state.locked && state.ownerId == ownerId) return;
    state = StaffLockState(
        operator: state.ownerId == ownerId ? state.operator : null,
        locked: true,
        ownerId: ownerId);
  }

  /// Stops the mode for [ownerId] until the next sign-in or logout, which
  /// [reset] it. Locking again, or anyone identifying, resumes it.
  void pause({required int ownerId}) {
    _lastActivity = _now();
    state = StaffLockState(ownerId: ownerId, paused: true);
  }

  void signIn(StaffIdentity who, {required int ownerId}) {
    _lastActivity = _now();
    state = StaffLockState(operator: who, locked: false, ownerId: ownerId);
  }

  void reset() => state = const StaffLockState();
}

final staffLockProvider =
    StateNotifierProvider<StaffLockNotifier, StaffLockState>(
        (ref) => StaffLockNotifier());

/// The lock state, if it belongs to the session owner signed in now and the
/// mode is on; else null.
final activeStaffLockProvider = Provider<StaffLockState?>((ref) {
  final owner = ref.watch(currentUserProvider);
  if (owner == null) return null;
  if (!ref.watch(staffIdSettingsProvider.select((s) => s.lockMode))) {
    return null;
  }
  final lock = ref.watch(staffLockProvider);
  return lock.ownerId == owner.id && !lock.paused ? lock : null;
});

/// The mode is on but paused until logout for the owner signed in now.
final staffModePausedProvider = Provider<bool>((ref) {
  final owner = ref.watch(currentUserProvider);
  if (owner == null) return false;
  if (!ref.watch(staffIdSettingsProvider.select((s) => s.lockMode))) {
    return false;
  }
  final lock = ref.watch(staffLockProvider);
  return lock.paused && lock.ownerId == owner.id;
});

/// The person who identified last, in "identify to work" mode.
final currentStaffProvider = Provider<StaffIdentity?>(
    (ref) => ref.watch(activeStaffLockProvider)?.operator);

/// Whose permissions apply: the person who identified at the till, or —
/// mode off, or nobody identified yet — the signed-in user.
final effectiveUserProvider = Provider<CurrentUser?>((ref) {
  final owner = ref.watch(currentUserProvider);
  final who = ref.watch(currentStaffProvider);
  if (owner == null || who == null) return owner;
  return staffPermissionUser(who, ref.watch(staffIdSettingsProvider));
});
