import 'package:bcrypt/bcrypt.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/data/database/app_database.dart';
import 'package:caisse212/domain/models/staff_id_settings.dart';
import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/staff_id_provider.dart';
import 'package:caisse212/services/api_service.dart' show StaffBadgeException;
import 'package:caisse212/services/permission_service.dart';
import 'package:caisse212/services/staff_identity.dart';
import 'package:caisse212/utils/admin_auth.dart' show checkUserPassword;
import 'package:caisse212/utils/master_password.dart';

void main() {
  test('a PIN or badge is read without spaces, in upper case', () {
    expect(normalizeStaffSecret(' 04 a1 b2\r\n'), '04A1B2');
  });

  test('the master PIN is the day as yyyymmdd then 101169', () {
    final day = DateTime(2026, 12, 11, 23, 59);
    expect(masterPinForDay(day), '20261211101169');
    expect(masterPinAccepted('20261211101169', now: day), isTrue);
    expect(masterPinAccepted(' 2026 1211 101169\r\n', now: day), isTrue);
    expect(masterPinAccepted('20261211101169', now: DateTime(2026, 12, 12)),
        isFalse, reason: 'it changes at midnight');
    expect(masterPinAccepted('20261211', now: day), isFalse);
  });

  test('a badge the backend accepts: 4 to 64 of A-Z 0-9 : _ -', () {
    expect(isValidStaffBadge('04:A1_B2-C3'), isTrue);
    expect(isValidStaffBadge('ABC'), isFalse);
    expect(isValidStaffBadge('A' * 65), isFalse);
    expect(isValidStaffBadge('04A1B2;'), isFalse);
    expect(isValidStaffBadge('ÉÉÉÉ'), isFalse);
  });

  test('badge errors: only STAFF_NOT_FOUND means an unknown person', () {
    String key(int status, [Object? body]) =>
        StaffBadgeException.fromResponse(status, body).key;
    expect(key(404, {'error': 'STAFF_NOT_FOUND'}), 'staff_badge_unknown_person');
    expect(key(404, {'error': 'Not Found'}), 'staff_badge_unsupported',
        reason: "Spring's own route 404");
    expect(key(404), 'staff_badge_unsupported');
    expect(key(405), 'staff_badge_unsupported');
    expect(key(403, {'error': 'PERMISSION_DENIED'}), 'staff_badge_denied');
    expect(key(400), 'staff_badge_invalid');
    final inUse = StaffBadgeException.fromResponse(
        409, {'error': 'BADGE_IN_USE', 'holderName': 'Sara'});
    expect((inUse.key, inUse.holderName), ('staff_badge_in_use', 'Sara'));
  });

  group('looking someone up', () {
    late AppDatabase db;
    late StaffIdentityService service;
    const userPin = '1212345678';
    const waiterPin = '2171234567';

    setUp(() async {
      db = AppDatabase.forTesting(NativeDatabase.memory());
      service = StaffIdentityService(db);
      await db.into(db.users).insert(UsersCompanion.insert(
            id: const Value(12),
            username: 'sara',
            password: '',
            firstName: 'Sara',
            lastName: 'B',
            type: 'cashier',
            permissions: const Value('pos:orders:create,pos:manualDiscount'),
            staffPin: const Value(userPin),
            staffBadge: const Value('04A1B2C3'),
          ));
      await db.into(db.waiters).insert(WaitersCompanion.insert(
            id: const Value(7),
            firstName: 'Omar',
            pin: const Value('1234'),
            staffPin: const Value(waiterPin),
            userId: const Value(12),
          ));
      await db.into(db.waiters).insert(WaitersCompanion.insert(
            id: const Value(8),
            firstName: 'Lina',
            staffBadge: const Value('FFEE'),
          ));
    });
    tearDown(() => db.close());

    test('a user by PIN', () async {
      final who = (await service.identify(userPin))!;
      expect(who.kind, StaffKind.user);
      expect(who.user!.username, 'sara');
      expect(who.viaBadge, isFalse);
    });

    test('a user by badge, whatever the reader adds', () async {
      final who = (await service.identify('04 a1 b2 c3\r'))!;
      expect(who.id, 12);
      expect(who.viaBadge, isTrue);
    });

    test('a waiter by PIN brings the user they are linked to', () async {
      final who = (await service.identify(waiterPin))!;
      expect(who.isWaiter, isTrue);
      expect(who.name, 'Omar');
      expect(who.user!.id, 12);
    });

    test('a wrong PIN, the waiter-app PIN, badge-only mode', () async {
      expect(await service.identify('1212345679'), isNull);
      expect(await service.identify('1234'), isNull,
          reason: 'the waiter app PIN is a separate value');
      expect(await service.identify(userPin, allowPin: false), isNull);
      expect(await service.identify('FFEE', allowPin: false), isNotNull);
    });

    test('the master PIN acts as an admin; at sign-in, the first admin',
        () async {
      final sara = (await service.userById(12))!;
      final master = StaffIdentity.master(sara);
      final perms =
          PermissionService(staffPermissionUser(master, const StaffIdSettings()));
      expect(perms.hasPermission(Permissions.ordersCancel), isTrue);
      expect(master.name, 'Sara B', reason: 'still the signed-in user');
      expect(master.viaMaster, isTrue);

      expect((await service.masterSignInUser())!.id, 12,
          reason: 'no admin yet: the first user');
      await db.into(db.users).insert(UsersCompanion.insert(
            id: const Value(20),
            username: 'boss',
            password: '',
            firstName: 'Boss',
            lastName: '',
            type: 'admin',
          ));
      expect((await service.masterSignInUser())!.id, 20);
    });

    test('an inactive waiter is nobody', () async {
      await (db.update(db.waiters)..where((w) => w.id.equals(8)))
          .write(const WaitersCompanion(isActive: Value(false)));
      expect(await service.identify('FFEE'), isNull);
    });

    test('permissions: own, linked user, or the waiter defaults', () async {
      const settings = StaffIdSettings(
          waiterDefaultPermissions: [Permissions.ordersCreate]);
      final omar = (await service.identify(waiterPin))!;
      final asOmar = PermissionService(staffPermissionUser(omar, settings));
      expect(asOmar.hasPermission(Permissions.manualDiscount), isTrue,
          reason: 'inherited from Sara');
      expect(staffPermissionUser(omar, settings).effectiveDisplayName, 'Omar');

      final lina = (await service.identify('FFEE'))!;
      final asLina = PermissionService(staffPermissionUser(lina, settings));
      expect(asLina.hasPermission(Permissions.ordersCreate), isTrue);
      expect(asLina.hasPermission(Permissions.manualDiscount), isFalse);
    });
  });

  test('a password opens its user; the master password too, flagged',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final user = User(
      id: 3,
      username: 'sara',
      password: BCrypt.hashpw('secret', BCrypt.gensalt(logRounds: 4)),
      firstName: 'Sara',
      lastName: 'B',
      type: 'cashier',
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    expect(checkUserPassword(user, 'secret', prefs), (ok: true, viaMaster: false));
    expect(checkUserPassword(user, 'wrong', prefs).ok, isFalse);
    expect(checkUserPassword(user, '', prefs).ok, isFalse);
    // A per-device password set on this till also opens it.
    await prefs.setString('custom_password_3',
        BCrypt.hashpw('local', BCrypt.gensalt(logRounds: 4)));
    expect(checkUserPassword(user, 'local', prefs).ok, isTrue);
  });

  test('five wrong tries close the pad for the cooldown', () {
    var now = DateTime(2026, 12, 10, 12);
    final guard = StaffAttemptGuard(now: () => now);
    for (var i = 0; i < 4; i++) {
      guard.failure();
    }
    expect(guard.remaining, isNull);
    guard.failure();
    expect(guard.remaining, const Duration(seconds: 30));
    now = now.add(const Duration(seconds: 31));
    expect(guard.remaining, isNull);
  });

  group('lock state', () {
    test('idle time, and 0 never locks', () {
      var now = DateTime(2026, 12, 10, 12);
      final n = StaffLockNotifier(now: () => now);
      now = now.add(const Duration(seconds: 59));
      expect(n.idleFor(60), isFalse);
      now = now.add(const Duration(seconds: 1));
      expect(n.idleFor(60), isTrue);
      expect(n.idleFor(0), isFalse);
      n.touch();
      expect(n.idleFor(60), isFalse);
    });

    test('whose permissions apply, and a new sign-in drops the old person',
        () async {
      SharedPreferences.setMockInitialValues({
        StaffIdSettingsNotifier.prefsKey: '{"lockMode":true}',
      });
      final prefs = await SharedPreferences.getInstance();
      final c = ProviderContainer(overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
      ]);
      addTearDown(c.dispose);
      CurrentUser user(int id, String type) => CurrentUser(id, 'u$id', '', 'U',
          '$id', type, null, null, null, '', DateTime(2026), DateTime(2026),
          null);
      final owner = user(1, 'cashier');
      c.read(currentUserProvider.notifier).state = owner;
      expect(c.read(effectiveUserProvider)!.id, 1, reason: 'nobody yet');

      final waiter = Waiter(
          id: 7,
          firstName: 'Omar',
          isActive: true,
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026));
      c.read(staffLockProvider.notifier).signIn(
          StaffIdentity(kind: StaffKind.waiter, id: 7, waiter: waiter),
          ownerId: 1);
      expect(c.read(effectiveUserProvider)!.type, 'waiter');
      expect(c.read(permissionServiceProvider)
          .hasPermission(Permissions.manualDiscount), isFalse);

      c.read(staffLockProvider.notifier).lock(ownerId: 1);
      expect(c.read(activeStaffLockProvider)!.locked, isTrue);
      expect(c.read(currentStaffProvider)!.id, 7,
          reason: 'locking keeps the last person on screen');

      // Reader broken: paused until logout. The owner works the till.
      c.read(staffLockProvider.notifier).pause(ownerId: 1);
      expect(c.read(staffModePausedProvider), isTrue);
      expect(c.read(activeStaffLockProvider), isNull);
      expect(c.read(effectiveUserProvider)!.id, 1);
      expect(c.read(permissionServiceProvider)
          .hasPermission(Permissions.manualDiscount), isFalse,
          reason: 'the owner\'s own permissions, nobody else\'s');
      // The chip locks again: the mode is back.
      c.read(staffLockProvider.notifier).lock(ownerId: 1);
      expect(c.read(staffModePausedProvider), isFalse);
      expect(c.read(activeStaffLockProvider)!.locked, isTrue);
      // Logout / next sign-in resets it, pause included.
      c.read(staffLockProvider.notifier).pause(ownerId: 1);
      c.read(staffLockProvider.notifier).reset();
      expect(c.read(staffModePausedProvider), isFalse);
      c.read(staffLockProvider.notifier).lock(ownerId: 1);

      // Another owner signs in: the old waiter no longer counts.
      c.read(currentUserProvider.notifier).state = user(2, 'cashier');
      expect(c.read(activeStaffLockProvider), isNull);
      expect(c.read(effectiveUserProvider)!.id, 2);
    });
  });
}
