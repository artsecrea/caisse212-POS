import '../domain/models/app_settings.dart';
import '../providers/settings_provider.dart';

/// A refused `set_cart_lock`. Prints the bare reason: the remote console
/// sends `'$e'` back to the owner's app, and an ArgumentError would prefix it
/// with Dart's "Invalid argument(s): ".
class CartLockRejected implements Exception {
  final String reason;
  const CartLockRejected(this.reason);

  @override
  String toString() => reason;
}

/// `get_cart_lock` / `set_cart_lock`: the owner's mobile app reads and
/// changes the cart lock settings (services/cart_lock.dart) through the
/// remote console. Contract: docs/CART_PROTECTION_CONTRACT.md.
///
/// The settings belong to the till, not to a user, so this works at the login
/// screen too. The sender was authorised by the back office (owner,
/// super-admin or `pos:commands`): no PIN on the till.
class CartLockRemote {
  CartLockRemote._();

  static const keys = [
    'cartLockEnabled',
    'cartUndoEnabled',
    'cartUndoSeconds',
    'cartPersistPerUser',
  ];

  /// The four settings as the reply carries them.
  static Map<String, dynamic> state(AppSettings s) => {
        'cartLockEnabled': s.cartLockEnabled,
        'cartUndoEnabled': s.cartUndoEnabled,
        'cartUndoSeconds': s.cartUndoSeconds,
        'cartPersistPerUser': s.cartPersistPerUser,
      };

  /// The keys of [command] to change, checked. All or nothing: one bad value
  /// refuses the whole command, so the owner never ends up with half of what
  /// they sent. Keys other than the four (`type`, `requestId`…) are ignored.
  static Map<String, Object> parse(Map<String, dynamic> command) {
    final out = <String, Object>{};
    for (final key in keys) {
      if (!command.containsKey(key)) continue;
      final v = command[key];
      if (key == 'cartUndoSeconds') {
        if (v is! num || v != v.roundToDouble()) {
          throw CartLockRejected('cartUndoSeconds must be a whole number');
        }
        final n = v.toInt();
        if (n < 1 || n > 120) {
          throw CartLockRejected('cartUndoSeconds must be 1 to 120, got $n');
        }
        out[key] = n;
      } else {
        if (v is! bool) throw CartLockRejected('$key must be true or false');
        out[key] = v;
      }
    }
    if (out.isEmpty) {
      throw CartLockRejected('nothing to change: send at least one of '
          '${keys.join(', ')}');
    }
    return out;
  }

  /// Saves [changes] exactly as the settings screen would.
  static Future<void> apply(
      SettingsNotifier notifier, Map<String, Object> changes) async {
    for (final e in changes.entries) {
      switch (e.key) {
        case 'cartLockEnabled':
          await notifier.setCartLockEnabled(e.value as bool);
        case 'cartUndoEnabled':
          await notifier.setCartUndoEnabled(e.value as bool);
        case 'cartUndoSeconds':
          await notifier.setCartUndoSeconds(e.value as int);
        case 'cartPersistPerUser':
          await notifier.setCartPersistPerUser(e.value as bool);
      }
    }
  }
}
