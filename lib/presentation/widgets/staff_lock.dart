import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart' show User;
import '../../providers/admin_elevation_provider.dart';
import '../../providers/database_providers.dart';
import '../../providers/order_provider.dart';
import '../../providers/settings_provider.dart';
import '../../providers/staff_id_provider.dart';
import '../../services/activity_log_service.dart';
import '../../services/permission_service.dart';
import '../../services/staff_identity.dart';
import '../../utils/app_localizations.dart';
import '../../utils/master_password.dart';
import '../../utils/admin_auth.dart' show checkUserPassword;
import '../../utils/snackbar_helper.dart';
import 'adaptive_text_field.dart';

/// PIN keypad that also reads RFID badges.
///
/// USB badge readers are keyboard wedges: they type the card's UID and press
/// Enter. So the pad takes keys from the physical keyboard as well as taps,
/// and submits on Enter or on OK. What was typed is never shown, only dots.
class StaffPinPad extends StatefulWidget {
  /// Checks the PIN or badge; returns an error to show, or null on success.
  final Future<String?> Function(String secret) onSubmit;

  /// Hide the keypad: only a badge read (or a keyboard) gets through.
  final bool badgeOnly;

  /// Seconds the guard still refuses entry, shown instead of the pad.
  final Duration? Function()? blockedFor;

  const StaffPinPad({
    super.key,
    required this.onSubmit,
    this.badgeOnly = false,
    this.blockedFor,
  });

  @override
  State<StaffPinPad> createState() => _StaffPinPadState();
}

class _StaffPinPadState extends State<StaffPinPad> {
  final _focus = FocusNode(debugLabel: 'staff-pin-pad');
  String _buffer = '';
  String? _error;
  bool _busy = false;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // Repaint the cooldown countdown.
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.blockedFor?.call() != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _buffer.isEmpty) return;
    if (widget.blockedFor?.call() != null) {
      setState(() => _buffer = '');
      return;
    }
    final secret = _buffer;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await widget.onSubmit(secret);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _buffer = '';
      _error = error;
    });
    _focus.requestFocus();
  }

  void _append(String s) {
    if (_busy) return;
    setState(() {
      _buffer += s;
      _error = null;
    });
  }

  void _backspace() {
    if (_busy || _buffer.isEmpty) return;
    setState(() => _buffer = _buffer.substring(0, _buffer.length - 1));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      unawaited(_submit());
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      setState(() => _buffer = '');
      return KeyEventResult.handled;
    }
    final ch = event.character;
    if (ch != null && ch.length == 1 && ch.trim().isNotEmpty) {
      _append(ch);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final blocked = widget.blockedFor?.call();

    final dots = Container(
      height: 52,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: _busy
          ? const SizedBox(
              width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
          : Text(
              _buffer.isEmpty
                  ? l10n.translate(widget.badgeOnly
                      ? 'staff_tap_badge'
                      : 'staff_pin_or_badge')
                  : '•' * _buffer.length.clamp(0, 24),
              style: TextStyle(
                fontSize: _buffer.isEmpty ? 15 : 24,
                letterSpacing: _buffer.isEmpty ? 0 : 4,
                color: _buffer.isEmpty ? scheme.onSurfaceVariant : null,
              ),
            ),
    );

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: GestureDetector(
        // A tap anywhere on the pad takes the keyboard back (a reader types
        // into whatever has focus).
        onTap: _focus.requestFocus,
        behavior: HitTestBehavior.translucent,
        child: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.contactless_rounded, size: 40, color: scheme.primary),
              const SizedBox(height: 12),
              dots,
              const SizedBox(height: 8),
              SizedBox(
                height: 20,
                child: blocked != null
                    ? Text(
                        l10n
                            .translate('staff_too_many_tries')
                            .replaceAll('{0}', '${blocked.inSeconds + 1}'),
                        style: TextStyle(color: scheme.error),
                      )
                    : (_error == null
                        ? null
                        : Text(_error!,
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.error))),
              ),
              if (!widget.badgeOnly) ...[
                const SizedBox(height: 8),
                for (final row in const [
                  ['1', '2', '3'],
                  ['4', '5', '6'],
                  ['7', '8', '9'],
                ])
                  Row(children: [for (final d in row) _key(d, () => _append(d))]),
                Row(children: [
                  _key('⌫', _backspace, icon: Icons.backspace_outlined),
                  _key('0', () => _append('0')),
                  _key('OK', _submit,
                      icon: Icons.check_rounded, filled: true),
                ]),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _key(String label, VoidCallback onTap,
      {IconData? icon, bool filled = false}) {
    final child = icon != null
        ? Icon(icon, size: 26)
        : Text(label,
            style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600));
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: SizedBox(
          height: 60,
          child: filled
              ? FilledButton(
                  onPressed: _busy ? null : onTap,
                  style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: child)
              : OutlinedButton(
                  onPressed: _busy ? null : onTap,
                  style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12))),
                  child: child),
        ),
      ),
    );
  }
}

/// One guard per till: wrong tries on the lock screen and in the dialogs add
/// up together.
final staffAttemptGuardProvider =
    Provider<StaffAttemptGuard>((ref) => StaffAttemptGuard());

/// Looks up [secret] and, when [permission] is given, checks the person holds
/// it. Returns the person, or an error key in `error`.
Future<({StaffIdentity? who, String? error})> identifyStaff(
  WidgetRef ref,
  String secret, {
  String? permission,
}) async {
  final guard = ref.read(staffAttemptGuardProvider);
  if (guard.remaining != null) return (who: null, error: null);
  final settings = ref.read(staffIdSettingsProvider);
  if (masterPinAccepted(secret)) {
    final owner = ref.read(currentUserProvider);
    final row = owner == null
        ? null
        : await ref.read(staffIdentityServiceProvider).userById(owner.id);
    if (row != null) {
      guard.success();
      unawaited(ref.read(activityLogServiceProvider).logMasterPasswordElevation(
            userId: owner!.id,
            username: owner.effectiveDisplayName,
            adminUsername: owner.username,
          ));
      return (who: StaffIdentity.master(row), error: null);
    }
  }
  final who = await ref
      .read(staffIdentityServiceProvider)
      .identify(secret, allowPin: !settings.badgeOnly);
  if (who == null) {
    guard.failure();
    return (who: null, error: 'staff_unknown');
  }
  guard.success();
  if (permission != null) {
    final perms = PermissionService(
      staffPermissionUser(who, settings),
      cashierDefaults: ref.read(settingsProvider).cashierDefaultPermissions,
    );
    if (!perms.hasPermission(permission)) {
      return (who: null, error: 'staff_not_allowed');
    }
  }
  return (who: who, error: null);
}

/// Makes [who] the person working the till: their permissions apply from now
/// on, and any admin mode the previous person had ends with them.
void switchStaff(WidgetRef ref, StaffIdentity who) {
  final owner = ref.read(currentUserProvider);
  if (owner == null) return;
  final previous = ref.read(currentStaffProvider);
  ref.read(staffLockProvider.notifier).signIn(who, ownerId: owner.id);
  if (previous == null ||
      previous.kind != who.kind ||
      previous.id != who.id) {
    ref.read(adminElevationProvider.notifier).state = null;
  }
  // A waiter picking up a fresh ticket: it is theirs. A ticket someone
  // already named keeps its waiter.
  final order = ref.read(orderProvider);
  if (who.isWaiter &&
      ref.read(staffIdSettingsProvider).assignWaiter &&
      order.orderId == null &&
      order.waiterId == null) {
    ref.read(orderProvider.notifier).setWaiter(who.id, who.name);
  }
  unawaited(ref.read(activityLogServiceProvider).logStaffSwitch(
        userId: owner.id,
        username: owner.effectiveDisplayName,
        staffName: who.name,
        viaBadge: who.viaBadge,
      ));
}

/// Asks for a PIN or a badge in a dialog. With [permission], only someone who
/// holds it gets through. Returns the person (not yet switched to).
Future<StaffIdentity?> showStaffIdentifyDialog(
  BuildContext context,
  WidgetRef ref, {
  String? title,
  String? message,
  String? permission,
}) {
  final l10n = AppLocalizations.of(context)!;
  final settings = ref.read(staffIdSettingsProvider);
  final guard = ref.read(staffAttemptGuardProvider);
  return showDialog<StaffIdentity>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title ?? l10n.translate('staff_switch')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (message != null) ...[
            SizedBox(
              width: 320,
              child: Text(message,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
            ),
            const SizedBox(height: 12),
          ],
          StaffPinPad(
            badgeOnly: settings.badgeOnly,
            blockedFor: () => guard.remaining,
            onSubmit: (secret) async {
              final r = await identifyStaff(ref, secret, permission: permission);
              if (r.who != null) {
                if (ctx.mounted) Navigator.of(ctx).pop(r.who);
                return null;
              }
              return r.error == null ? null : l10n.translate(r.error!);
            },
          ),
          _PadFallbacks(onUsePassword: () async {
            final who = await showStaffPasswordDialog(ctx, ref,
                permission: permission);
            if (who != null && ctx.mounted) Navigator.of(ctx).pop(who);
          }),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(l10n.translate('cancel')),
        ),
      ],
    ),
  );
}

/// The way round a broken badge reader or a forgotten PIN: pick a user and
/// type their password (the master password works too). Shown on every PIN
/// pad, badge-only mode included, so the till never locks everyone out. With
/// [permission], only someone who holds it gets through. [onlyOwnerOrAdmin]
/// limits it to the signed-in user or an admin — what pausing the mode takes.
Future<StaffIdentity?> showStaffPasswordDialog(
  BuildContext context,
  WidgetRef ref, {
  String? title,
  String? permission,
  bool onlyOwnerOrAdmin = false,
}) async {
  final l10n = AppLocalizations.of(context)!;
  final users = await ref.read(staffIdentityServiceProvider).allUsers();
  if (!context.mounted || users.isEmpty) return null;
  final owner = ref.read(currentUserProvider);
  final guard = ref.read(staffAttemptGuardProvider);
  final controller = TextEditingController();
  var selected = users.firstWhere((u) => u.id == owner?.id,
      orElse: () => users.first);
  String? error;
  var busy = false;

  String label(User u) {
    final display = u.displayName;
    if (display != null && display.isNotEmpty) return display;
    final full = '${u.firstName} ${u.lastName}'.trim();
    return full.isEmpty ? u.username : full;
  }

  bool isAdmin(User u) => u.type.toLowerCase().replaceAll('pos_', '') == 'admin';

  final result = await showDialog<StaffIdentity>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        Future<void> submit() async {
          if (busy) return;
          final left = guard.remaining;
          if (left != null) {
            setLocal(() => error = l10n
                .translate('staff_too_many_tries')
                .replaceAll('{0}', '${left.inSeconds + 1}'));
            return;
          }
          setLocal(() => busy = true);
          final check = checkUserPassword(selected, controller.text,
              ref.read(sharedPreferencesProvider));
          if (!check.ok) {
            guard.failure();
            controller.clear();
            setLocal(() {
              busy = false;
              error = l10n.translate('invalid_password_try_again');
            });
            return;
          }
          guard.success();
          final who = check.viaMaster
              ? StaffIdentity.master(selected)
              : StaffIdentity(
                  kind: StaffKind.user, id: selected.id, user: selected);
          final settings = ref.read(staffIdSettingsProvider);
          final allowed = onlyOwnerOrAdmin
              ? who.viaMaster || selected.id == owner?.id || isAdmin(selected)
              : permission == null ||
                  PermissionService(
                    staffPermissionUser(who, settings),
                    cashierDefaults:
                        ref.read(settingsProvider).cashierDefaultPermissions,
                  ).hasPermission(permission);
          if (!allowed) {
            setLocal(() {
              busy = false;
              error = l10n.translate('staff_not_allowed');
            });
            return;
          }
          if (who.viaMaster && owner != null) {
            unawaited(ref
                .read(activityLogServiceProvider)
                .logMasterPasswordElevation(
                  userId: owner.id,
                  username: owner.effectiveDisplayName,
                  adminUsername: selected.username,
                ));
          }
          if (ctx.mounted) Navigator.of(ctx).pop(who);
        }

        return AlertDialog(
          title: Text(title ?? l10n.translate('staff_use_password')),
          content: SizedBox(
            width: 340,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  value: selected.id,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: l10n.translate('user'),
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    for (final u in users)
                      DropdownMenuItem(value: u.id, child: Text(label(u))),
                  ],
                  onChanged: busy
                      ? null
                      : (id) => setLocal(() {
                            selected = users.firstWhere((u) => u.id == id);
                            error = null;
                          }),
                ),
                const SizedBox(height: 12),
                AdaptiveKeyboardTextField(
                  controller: controller,
                  autofocus: true,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: l10n.translate('password'),
                    border: const OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => submit(),
                ),
                if (error != null) ...[
                  const SizedBox(height: 10),
                  Text(error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(l10n.translate('cancel')),
            ),
            FilledButton(
              onPressed: busy ? null : submit,
              child: Text(l10n.translate('confirm')),
            ),
          ],
        );
      },
    ),
  );
  controller.dispose();
  return result;
}

/// "Reader broken? Pause until logout": once the signed-in user or an admin
/// gives their password, the mode stops for this sign-in. The signed-in user
/// works the till without it; logging out, the chip, or anyone identifying
/// brings it back.
Future<void> pauseStaffModeUntilLogout(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context)!;
  final owner = ref.read(currentUserProvider);
  if (owner == null) return;
  final who = await showStaffPasswordDialog(context, ref,
      title: l10n.translate('staff_pause_title'), onlyOwnerOrAdmin: true);
  if (who == null) return;
  ref.read(staffLockProvider.notifier).pause(ownerId: owner.id);
  ref.read(adminElevationProvider.notifier).state = null;
  unawaited(ref.read(activityLogServiceProvider).logStaffModePaused(
        userId: owner.id,
        username: owner.effectiveDisplayName,
        byName: who.name,
      ));
}

/// The two ways round the PIN pad, under it: a password, and on the lock
/// screen pausing the mode.
class _PadFallbacks extends StatelessWidget {
  const _PadFallbacks({required this.onUsePassword, this.onPause});

  final VoidCallback onUsePassword;
  final VoidCallback? onPause;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      children: [
        TextButton.icon(
          icon: const Icon(Icons.password_rounded),
          label: Text(l10n.translate('staff_use_password')),
          onPressed: onUsePassword,
        ),
        if (onPause != null)
          TextButton.icon(
            icon: const Icon(Icons.pause_circle_outline_rounded),
            label: Text(l10n.translate('staff_pause_button')),
            onPressed: onPause,
          ),
      ],
    );
  }
}

/// The till refused [permission] to whoever is working it. In "identify to
/// work" mode, offers to switch to someone who holds it (Toast's manager
/// swipe, but the new person stays on the till); otherwise just says no.
///
/// Returns true when the action may go ahead now.
Future<bool> requestPermissionOrSwitch(
  BuildContext context,
  WidgetRef ref,
  String permission,
) async {
  if (ref.read(permissionServiceProvider).hasPermission(permission)) {
    return true;
  }
  final l10n = AppLocalizations.of(context)!;
  if (ref.read(activeStaffLockProvider) == null) {
    SnackBarHelper.error(context, l10n.translate('no_permission'));
    return false;
  }
  final who = await showStaffIdentifyDialog(
    context,
    ref,
    title: l10n.translate('staff_switch'),
    message: l10n.translate('staff_not_allowed_switch').replaceAll(
        '{0}', ref.read(currentStaffProvider)?.name ?? ''),
    permission: permission,
  );
  if (who == null) return false;
  switchStaff(ref, who);
  SnackBarHelper.showToast(
      l10n.translate('staff_now_working').replaceAll('{0}', who.name),
      kind: ToastKind.success);
  return true;
}

/// Only the denial of [requestPermissionOrSwitch], for callers that already
/// checked and just need to say no — in lock mode it offers the switch.
Future<void> denyOrOfferSwitch(
    BuildContext context, WidgetRef ref, String? permission) async {
  final l10n = AppLocalizations.of(context)!;
  if (ref.read(activeStaffLockProvider) == null) {
    SnackBarHelper.error(context, l10n.translate('no_permission'));
    return;
  }
  final who = await showStaffIdentifyDialog(
    context,
    ref,
    message: l10n.translate('staff_not_allowed_switch').replaceAll(
        '{0}', ref.read(currentStaffProvider)?.name ?? ''),
    permission: permission,
  );
  if (who == null) return;
  switchStaff(ref, who);
  SnackBarHelper.showToast(
      l10n.translate('staff_now_working_retry').replaceAll('{0}', who.name),
      kind: ToastKind.success);
}

/// Wraps the till: notices every touch and key, locks after the idle time,
/// and puts the lock screen over everything while locked.
class StaffLockHost extends ConsumerStatefulWidget {
  final Widget child;
  const StaffLockHost({super.key, required this.child});

  @override
  ConsumerState<StaffLockHost> createState() => _StaffLockHostState();
}

class _StaffLockHostState extends ConsumerState<StaffLockHost> {
  Timer? _timer;
  Route<void>? _lockRoute;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _checkIdle());
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onKey);
    _timer?.cancel();
    super.dispose();
  }

  bool _onKey(KeyEvent event) {
    ref.read(staffLockProvider.notifier).touch();
    return false; // only watching
  }

  void _checkIdle() {
    if (!mounted) return;
    final owner = ref.read(currentUserProvider);
    final settings = ref.read(staffIdSettingsProvider);
    if (owner == null || !settings.lockMode) return;
    final lock = ref.read(staffLockProvider);
    if (lock.locked && lock.ownerId == owner.id) return;
    if (lock.paused && lock.ownerId == owner.id) return;
    if (ref.read(staffLockProvider.notifier).idleFor(settings.idleLockSeconds)) {
      ref.read(staffLockProvider.notifier).lock(ownerId: owner.id);
    }
  }

  /// Shows or removes the lock screen to match the state.
  void _sync() {
    if (!mounted) return;
    final locked = ref.read(activeStaffLockProvider)?.locked ?? false;
    if (locked && _lockRoute == null) {
      final route = PageRouteBuilder<void>(
        opaque: true,
        settings: const RouteSettings(name: '/staff-lock'),
        pageBuilder: (_, __, ___) => const _StaffLockPage(),
        transitionsBuilder: (_, a, __, child) =>
            FadeTransition(opacity: a, child: child),
      );
      _lockRoute = route;
      // Close the keyboard focus of whatever was open; it stays underneath.
      FocusManager.instance.primaryFocus?.unfocus();
      Navigator.of(context, rootNavigator: true)
          .push(route)
          .whenComplete(() => _lockRoute = null);
    } else if (!locked && _lockRoute != null) {
      final route = _lockRoute!;
      _lockRoute = null;
      if (route.isActive) {
        Navigator.of(context, rootNavigator: true).removeRoute(route);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<StaffLockState?>(activeStaffLockProvider, (_, __) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    });
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => ref.read(staffLockProvider.notifier).touch(),
      onPointerMove: (_) => ref.read(staffLockProvider.notifier).touch(),
      child: widget.child,
    );
  }
}

class _StaffLockPage extends ConsumerWidget {
  const _StaffLockPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final settings = ref.watch(staffIdSettingsProvider);
    final last = ref.watch(currentStaffProvider);
    final guard = ref.read(staffAttemptGuardProvider);

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.lock_rounded, size: 48, color: scheme.primary),
                const SizedBox(height: 12),
                Text(l10n.translate('staff_till_locked'),
                    style: const TextStyle(
                        fontSize: 26, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text(
                  l10n.translate(settings.badgeOnly
                      ? 'staff_locked_hint_badge'
                      : 'staff_locked_hint'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: scheme.onSurfaceVariant),
                ),
                if (last != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    l10n.translate('staff_last_user').replaceAll('{0}', last.name),
                    style: TextStyle(
                        fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
                const SizedBox(height: 24),
                StaffPinPad(
                  badgeOnly: settings.badgeOnly,
                  blockedFor: () => guard.remaining,
                  onSubmit: (secret) async {
                    final r = await identifyStaff(ref, secret);
                    if (r.who == null) {
                      return r.error == null ? null : l10n.translate(r.error!);
                    }
                    switchStaff(ref, r.who!);
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                _PadFallbacks(
                  onUsePassword: () async {
                    final who = await showStaffPasswordDialog(context, ref);
                    if (who != null) switchStaff(ref, who);
                  },
                  onPause: () => pauseStaffModeUntilLogout(context, ref),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Top-bar chip in "identify to work" mode: who is working the till. Tap to
/// lock it now and hand over.
class StaffChip extends ConsumerWidget {
  const StaffChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lock = ref.watch(activeStaffLockProvider);
    final owner = ref.watch(currentUserProvider);
    if (lock == null || owner == null) {
      // Mode on but nobody identified yet (switched on mid-shift): still
      // offer the lock, under the session owner's name.
      final on = ref.watch(staffIdSettingsProvider.select((s) => s.lockMode));
      if (!on || owner == null) return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context)!;
    if (ref.watch(staffModePausedProvider)) {
      // Paused until logout: say so, and tapping brings the mode back.
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
        child: Tooltip(
          message: l10n.translate('staff_resume_tooltip'),
          child: ActionChip(
            avatar: const Icon(Icons.pause_circle_rounded, size: 18),
            label: Text(l10n.translate('staff_paused_chip')),
            onPressed: () =>
                ref.read(staffLockProvider.notifier).lock(ownerId: owner.id),
          ),
        ),
      );
    }
    final who = lock?.operator;
    final name = who?.name ?? owner.effectiveDisplayName;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      child: Tooltip(
        message: l10n.translate('staff_lock_now'),
        child: ActionChip(
          avatar: Icon(
              who?.isWaiter == true
                  ? Icons.room_service_rounded
                  : Icons.badge_rounded,
              size: 18),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(name, overflow: TextOverflow.ellipsis),
              const SizedBox(width: 6),
              const Icon(Icons.lock_outline_rounded, size: 16),
            ],
          ),
          onPressed: () =>
              ref.read(staffLockProvider.notifier).lock(ownerId: owner.id),
        ),
      ),
    );
  }
}

/// "Lock after each order": call when an order was sent, saved or paid.
void lockTillAfterOrder(WidgetRef ref) {
  final owner = ref.read(currentUserProvider);
  final settings = ref.read(staffIdSettingsProvider);
  if (owner == null || !settings.lockMode || !settings.lockAfterOrder) return;
  if (ref.read(staffModePausedProvider)) return;
  ref.read(staffLockProvider.notifier).lock(ownerId: owner.id);
}
