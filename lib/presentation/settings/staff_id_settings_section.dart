import 'package:drift/drift.dart' show Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../domain/models/staff_id_settings.dart';
import '../../providers/database_providers.dart';
import '../../providers/staff_id_provider.dart';
import '../../services/activity_log_service.dart';
import '../../services/api_service.dart';
import '../../services/permission_service.dart';
import '../../services/staff_identity.dart';
import '../../utils/app_localizations.dart';
import '../../utils/permission_descriptions.dart';
import '../../utils/snackbar_helper.dart';
import '../widgets/staff_lock.dart';
import '../widgets/users_management_screen.dart' show kPermissionGroups;

/// Settings → Staff PIN & badge (docs/STAFF_ID_CONTRACT.md).
class StaffIdSettingsSection extends ConsumerWidget {
  const StaffIdSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context)!;
    final s = ref.watch(staffIdSettingsProvider);
    final notifier = ref.read(staffIdSettingsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    void set(StaffIdSettings next) => notifier.update(next);

    Widget sw({
      required String titleKey,
      required String hintKey,
      required bool value,
      required ValueChanged<bool> onChanged,
      bool enabled = true,
    }) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.translate(titleKey),
              style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(l10n.translate(hintKey),
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          value: value,
          onChanged: enabled ? onChanged : null,
        );

    const idleChoices = [0, 30, 60, 120, 300, 600];
    String idleLabel(int secs) => secs == 0
        ? l10n.translate('staff_idle_never')
        : secs < 60
            ? '$secs s'
            : '${secs ~/ 60} min';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.translate('staff_id_settings'),
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Text(l10n.translate('staff_id_settings_subtitle'),
            style: TextStyle(color: scheme.onSurfaceVariant)),
        const SizedBox(height: 16),

        sw(
          titleKey: 'staff_pin_login',
          hintKey: 'staff_pin_login_hint',
          value: s.pinLogin,
          onChanged: (v) => set(s.copyWith(pinLogin: v)),
        ),
        const Divider(),
        sw(
          titleKey: 'staff_lock_mode',
          hintKey: 'staff_lock_mode_hint',
          value: s.lockMode,
          onChanged: (v) => set(s.copyWith(lockMode: v)),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              Text(l10n.translate('staff_idle_lock'),
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(l10n.translate('staff_idle_lock_hint'),
                  style:
                      TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final secs in {...idleChoices, s.idleLockSeconds}.toList()
                    ..sort())
                    ChoiceChip(
                      label: Text(idleLabel(secs)),
                      selected: s.idleLockSeconds == secs,
                      onSelected: s.lockMode
                          ? (_) => set(s.copyWith(idleLockSeconds: secs))
                          : null,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              sw(
                titleKey: 'staff_lock_after_order',
                hintKey: 'staff_lock_after_order_hint',
                value: s.lockAfterOrder,
                enabled: s.lockMode,
                onChanged: (v) => set(s.copyWith(lockAfterOrder: v)),
              ),
              sw(
                titleKey: 'staff_assign_waiter',
                hintKey: 'staff_assign_waiter_hint',
                value: s.assignWaiter,
                enabled: s.lockMode,
                onChanged: (v) => set(s.copyWith(assignWaiter: v)),
              ),
            ],
          ),
        ),
        const Divider(),
        sw(
          titleKey: 'staff_badge_only',
          hintKey: 'staff_badge_only_hint',
          value: s.badgeOnly,
          onChanged: (v) => set(s.copyWith(badgeOnly: v)),
        ),
        sw(
          titleKey: 'staff_approvals_pin',
          hintKey: 'staff_approvals_pin_hint',
          value: s.approvalsAcceptPin,
          onChanged: (v) => set(s.copyWith(approvalsAcceptPin: v)),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.contactless_rounded),
            label: Text(l10n.translate('staff_test_reader')),
            onPressed: () => _testReader(context, ref),
          ),
        ),

        const SizedBox(height: 24),
        Text(l10n.translate('staff_waiter_permissions'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(l10n.translate('staff_waiter_permissions_hint'),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        _WaiterPermissions(settings: s, onChanged: set),

        const SizedBox(height: 24),
        Text(l10n.translate('staff_people'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(l10n.translate('staff_people_hint'),
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
        const SizedBox(height: 8),
        const _StaffList(),
      ],
    );
  }

  Future<void> _testReader(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context)!;
    final who = await showStaffIdentifyDialog(context, ref,
        title: l10n.translate('staff_test_reader'));
    if (who == null || !context.mounted) return;
    final perms = staffPermissionUser(who, ref.read(staffIdSettingsProvider));
    SnackBarHelper.showToast(
        l10n
            .translate('staff_test_result')
            .replaceAll('{0}', who.name)
            .replaceAll(
                '{1}',
                who.isWaiter
                    ? (who.user == null
                        ? l10n.translate('staff_waiter_defaults')
                        : (who.user!.displayName ?? who.user!.username))
                    : perms.type),
        kind: ToastKind.success);
  }
}

class _WaiterPermissions extends StatelessWidget {
  final StaffIdSettings settings;
  final ValueChanged<StaffIdSettings> onChanged;
  const _WaiterPermissions({required this.settings, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final granted = settings.waiterDefaultPermissions.toSet();
    return Column(
      children: [
        for (final entry in kPermissionGroups.entries)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ExpansionTile(
              title: Text(entry.key,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                  '${entry.value.where(granted.contains).length} / ${entry.value.length}',
                  style: const TextStyle(fontSize: 12)),
              children: [
                for (final token in entry.value)
                  Builder(builder: (context) {
                    final desc = describePermission(token, l10n);
                    return SwitchListTile(
                      dense: true,
                      title: Text(desc.title),
                      subtitle:
                          desc.subtitle.isEmpty ? null : Text(desc.subtitle),
                      value: granted.contains(token),
                      onChanged: (v) {
                        final next = {...granted};
                        v ? next.add(token) : next.remove(token);
                        onChanged(settings.copyWith(
                            waiterDefaultPermissions: next.toList()..sort()));
                      },
                    );
                  }),
              ],
            ),
          ),
      ],
    );
  }
}

/// Everyone who can identify at the till, with their PIN / badge status and
/// the badge assign / remove actions.
class _StaffList extends ConsumerStatefulWidget {
  const _StaffList();

  @override
  ConsumerState<_StaffList> createState() => _StaffListState();
}

class _StaffListState extends ConsumerState<_StaffList> {
  late Future<(List<User>, List<Waiter>)> _load = _fetch();

  Future<(List<User>, List<Waiter>)> _fetch() async {
    final db = ref.read(databaseProvider);
    final users = await db.select(db.users).get();
    final waiters = await (db.select(db.waiters)
          ..where((w) => w.isActive.equals(true)))
        .get();
    return (users, waiters);
  }

  void _reload() => setState(() => _load = _fetch());

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final canBadge = ref
        .watch(permissionServiceProvider)
        .hasPermission(Permissions.staffBadge);
    return FutureBuilder<(List<User>, List<Waiter>)>(
      future: _load,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()));
        }
        final (users, waiters) = snap.data!;
        final byId = {for (final u in users) u.id: u};
        return Card(
          child: Column(
            children: [
              for (final u in users)
                _row(
                  context,
                  icon: Icons.person_rounded,
                  name: u.displayName?.isNotEmpty == true
                      ? u.displayName!
                      : '${u.firstName} ${u.lastName}'.trim(),
                  detail: u.type,
                  hasPin: u.staffPin != null,
                  hasBadge: u.staffBadge != null,
                  canBadge: canBadge,
                  onAssign: () => _assign(StaffKind.user, u.id,
                      u.displayName ?? u.username, u.staffBadge != null),
                  onRemove: () =>
                      _remove(StaffKind.user, u.id, u.displayName ?? u.username),
                ),
              for (final w in waiters)
                _row(
                  context,
                  icon: Icons.room_service_rounded,
                  name: '${w.firstName} ${w.lastName ?? ''}'.trim(),
                  detail: w.userId == null
                      ? '${l10n.translate('waiter')} · ${l10n.translate('staff_waiter_defaults')}'
                      : '${l10n.translate('waiter')} · ${l10n.translate('staff_works_as').replaceAll('{0}', byId[w.userId]?.username ?? '#${w.userId}')}',
                  hasPin: w.staffPin != null,
                  hasBadge: w.staffBadge != null,
                  canBadge: canBadge,
                  onAssign: () => _assign(StaffKind.waiter, w.id,
                      w.firstName, w.staffBadge != null),
                  onRemove: () => _remove(StaffKind.waiter, w.id, w.firstName),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _row(
    BuildContext context, {
    required IconData icon,
    required String name,
    required String detail,
    required bool hasPin,
    required bool hasBadge,
    required bool canBadge,
    required VoidCallback onAssign,
    required VoidCallback onRemove,
  }) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    Widget flag(String key, bool on) => Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: Chip(
            visualDensity: VisualDensity.compact,
            avatar: Icon(on ? Icons.check_circle : Icons.remove_circle_outline,
                size: 16, color: on ? Colors.green : scheme.outline),
            label: Text(l10n.translate(key), style: const TextStyle(fontSize: 12)),
          ),
        );
    return ListTile(
      leading: Icon(icon),
      title: Text(name),
      subtitle: Text(detail, style: const TextStyle(fontSize: 12)),
      trailing: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          flag('staff_pin', hasPin),
          flag('staff_badge', hasBadge),
          if (canBadge) ...[
            IconButton(
              tooltip: l10n.translate(hasBadge ? 'staff_badge_replace' : 'staff_badge_assign'),
              icon: const Icon(Icons.contactless_rounded),
              onPressed: onAssign,
            ),
            if (hasBadge)
              IconButton(
                tooltip: l10n.translate('staff_badge_remove'),
                icon: const Icon(Icons.delete_outline),
                onPressed: onRemove,
              ),
          ],
        ],
      ),
    );
  }

  String _wire(StaffKind kind) => kind == StaffKind.user ? 'USER' : 'WAITER';

  /// Who gives the badge, for the server's permission check: the person
  /// working the till, else the signed-in user. A waiter with no linked user
  /// has no user id, so the server falls back to trusting the till.
  int? _enrollerId() {
    final who = ref.read(currentStaffProvider);
    if (who != null) return who.user?.id;
    return ref.read(currentUserProvider)?.id;
  }

  Future<void> _assign(StaffKind kind, int id, String name, bool replacing) async {
    final l10n = AppLocalizations.of(context)!;
    final badge = await _readBadge(name);
    if (badge == null || !mounted) return;
    if (!isValidStaffBadge(badge)) {
      SnackBarHelper.showToast(l10n.translate('staff_badge_invalid'),
          kind: ToastKind.error);
      return;
    }
    try {
      final stored = await ref.read(apiServiceProvider).assignStaffBadge(
          kind: _wire(kind),
          id: id,
          badge: badge,
          byUserId: _enrollerId());
      await _store(kind, id, normalizeStaffSecret(stored));
      final owner = ref.read(currentUserProvider);
      await ref.read(activityLogServiceProvider).logStaffBadge(
          userId: owner?.id,
          username: owner?.effectiveDisplayName,
          staffName: name,
          removed: false);
      SnackBarHelper.showToast(
          l10n.translate('staff_badge_saved').replaceAll('{0}', name),
          kind: ToastKind.success);
    } on StaffBadgeException catch (e) {
      SnackBarHelper.showToast(
          l10n.translate(e.key).replaceAll('{0}', e.holderName ?? ''),
          kind: ToastKind.error);
    } catch (e) {
      SnackBarHelper.showToast(l10n.translate('staff_badge_offline'),
          kind: ToastKind.error);
    }
    _reload();
  }

  Future<void> _remove(StaffKind kind, int id, String name) async {
    final l10n = AppLocalizations.of(context)!;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.translate('staff_badge_remove')),
        content: Text(
            l10n.translate('staff_badge_remove_confirm').replaceAll('{0}', name)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(l10n.translate('cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(l10n.translate('confirm'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await ref
          .read(apiServiceProvider)
          .removeStaffBadge(kind: _wire(kind), id: id, byUserId: _enrollerId());
      await _store(kind, id, null);
      final owner = ref.read(currentUserProvider);
      await ref.read(activityLogServiceProvider).logStaffBadge(
          userId: owner?.id,
          username: owner?.effectiveDisplayName,
          staffName: name,
          removed: true);
    } on StaffBadgeException catch (e) {
      SnackBarHelper.showToast(l10n.translate(e.key), kind: ToastKind.error);
    } catch (_) {
      SnackBarHelper.showToast(l10n.translate('staff_badge_offline'),
          kind: ToastKind.error);
    }
    _reload();
  }

  /// Saves what the server answered, so the badge opens this till at once
  /// (the next staff sync brings the same values).
  Future<void> _store(StaffKind kind, int id, String? badge) async {
    final db = ref.read(databaseProvider);
    final table = kind == StaffKind.user ? 'users' : 'waiters';
    await db.customUpdate(
      'UPDATE $table SET staff_badge = ? WHERE id = ?',
      variables: [
        Variable<String>(badge),
        Variable<int>(id),
      ],
      updates: {kind == StaffKind.user ? db.users : db.waiters},
    );
  }

  /// Waits for the card on the reader (a keyboard wedge: UID + Enter).
  Future<String?> _readBadge(String name) {
    final l10n = AppLocalizations.of(context)!;
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.translate('staff_badge_assign')),
        content: SizedBox(
          width: 340,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.contactless_rounded, size: 48),
              const SizedBox(height: 8),
              Text(l10n.translate('staff_badge_tap_for').replaceAll('{0}', name),
                  textAlign: TextAlign.center),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: true,
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  labelText: l10n.translate('staff_badge'),
                ),
                onSubmitted: (v) {
                  final badge = normalizeStaffSecret(v);
                  if (badge.isNotEmpty) Navigator.pop(ctx, badge);
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l10n.translate('cancel'))),
        ],
      ),
    ).whenComplete(controller.dispose);
  }
}
