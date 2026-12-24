import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:caisse212/providers/database_providers.dart';
import 'package:caisse212/providers/settings_provider.dart';
import 'package:caisse212/services/cart_lock_remote.dart';
import 'package:caisse212/services/remote_command_service.dart';

/// get_cart_lock / set_cart_lock: the owner's mobile app drives the cart lock
/// through the remote console (docs/CART_PROTECTION_CONTRACT.md).
void main() {
  late ProviderContainer c;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    c = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)]);
  });
  tearDown(() => c.dispose());

  test('both commands are declared on SSE subscribe', () {
    expect(RemoteCommandService.capabilities,
        containsAll(['get_cart_lock', 'set_cart_lock']));
  });

  test('get_cart_lock answers the four settings, defaults first', () {
    expect(CartLockRemote.state(c.read(settingsProvider)), {
      'cartLockEnabled': false,
      'cartUndoEnabled': true,
      'cartUndoSeconds': 10,
      'cartPersistPerUser': true,
    });
  });

  test('set_cart_lock changes only the keys sent and saves them', () async {
    final changes = CartLockRemote.parse(
        {'type': 'set_cart_lock', 'requestId': 'r1', 'cartLockEnabled': true});
    expect(changes, {'cartLockEnabled': true});
    await CartLockRemote.apply(c.read(settingsProvider.notifier), changes);
    expect(CartLockRemote.state(c.read(settingsProvider)), {
      'cartLockEnabled': true,
      'cartUndoEnabled': true,
      'cartUndoSeconds': 10,
      'cartPersistPerUser': true,
    });
    // Saved like the settings screen: a fresh read of the prefs sees it.
    expect(prefs.getBool(SettingsKeys.cartLockEnabled), isTrue);
  });

  test('all four at once', () async {
    final changes = CartLockRemote.parse({
      'cartLockEnabled': true,
      'cartUndoEnabled': false,
      'cartUndoSeconds': 30,
      'cartPersistPerUser': false,
    });
    await CartLockRemote.apply(c.read(settingsProvider.notifier), changes);
    final s = c.read(settingsProvider);
    expect(s.cartLockEnabled, isTrue);
    expect(s.cartUndoEnabled, isFalse);
    expect(s.cartUndoSeconds, 30);
    expect(s.cartPersistPerUser, isFalse);
    expect(prefs.getInt(SettingsKeys.cartUndoSeconds), 30);
  });

  test('the refusal reads as the bare reason, no Dart prefix', () {
    try {
      CartLockRemote.parse({'cartUndoSeconds': 500});
      fail('should refuse');
    } catch (e) {
      expect('$e', 'cartUndoSeconds must be 1 to 120, got 500');
    }
  });

  test('a whole-number double is accepted for the seconds', () {
    expect(CartLockRemote.parse({'cartUndoSeconds': 15.0}),
        {'cartUndoSeconds': 15});
  });

  group('refused with the reason, nothing changed', () {
    for (final (label, command) in [
      ('no key at all', <String, dynamic>{'type': 'set_cart_lock'}),
      ('seconds below 1', <String, dynamic>{'cartUndoSeconds': 0}),
      ('seconds above 120', <String, dynamic>{'cartUndoSeconds': 121}),
      ('seconds not whole', <String, dynamic>{'cartUndoSeconds': 2.5}),
      ('seconds as text', <String, dynamic>{'cartUndoSeconds': '10'}),
      ('switch as text', <String, dynamic>{'cartLockEnabled': 'true'}),
      ('switch as number', <String, dynamic>{'cartPersistPerUser': 1}),
      (
        'one bad value among good ones',
        <String, dynamic>{'cartLockEnabled': true, 'cartUndoSeconds': 500},
      ),
    ]) {
      test(label, () {
        expect(() => CartLockRemote.parse(command),
            throwsA(isA<CartLockRejected>()));
        expect(c.read(settingsProvider).cartLockEnabled, isFalse);
      });
    }
  });
}
