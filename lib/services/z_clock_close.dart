import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:loggecrea/loggecrea.dart';

import '../data/database/app_database.dart' as db;
import '../data/database/tables/activity_log_table.dart';
import '../providers/database_providers.dart';
import '../providers/order_provider.dart';
import '../providers/settings_provider.dart';
import 'activity_log_service.dart';
import 'z_actions.dart';
import 'z_rules.dart';
import 'z_service.dart';

/// Z ids closed by the clock whose paper is still owed to the next sign-in.
const String kZClockPendingPrintKey = 'z_clock_close_pending_print';

/// Why a due clock close did not happen (null result = nothing was due).
enum ZClockCloseOutcome { closed, cartInUse, unpaidBlocked, tooEarly }

bool _running = false;
int? _warnedUnpaidZ;

/// The admin's opt-in clock close (`zClockCloseEnabled`): closes the open Z
/// once the first `zClockCloseTime` after it opened has passed.
///
/// Runs from [ZClockCloseWatcher] every minute while the app is up, and from
/// the login before the Z step, which catches up a till that was switched off
/// at the close time. Returns null when nothing was due.
///
/// [atLogin]: the person signing in is not yet on the till, so no cart can be
/// in the way.
Future<ZClockCloseOutcome?> runZClockClose(
  WidgetRef ref, {
  required bool atLogin,
}) async {
  final settings = ref.read(settingsProvider);
  if (!settings.zClockCloseEnabled || _running) return null;
  _running = true;
  try {
    final zService = ref.read(zServiceProvider);
    final z = await zService.getOpenZ();
    if (z == null) return null;
    if (!zClockCloseDue(
      now: DateTime.now(),
      zStartedAt: z.startedAt,
      hhmm: settings.zClockCloseTime,
    )) {
      return null;
    }

    // The back-office's earliest-close rule still holds: the clock is not a
    // person holding pos:z:override.
    if (zCloseNeedsOverride(ref, z)) return ZClockCloseOutcome.tooEarly;

    // Someone mid-order: wait for the cart to empty, never close under them.
    if (!atLogin &&
        ref.read(currentUserProvider) != null &&
        ref.read(orderProvider).items.isNotEmpty) {
      return ZClockCloseOutcome.cartInUse;
    }

    final unpaid = await _unpaidCount(ref, z);
    if (unpaid > 0 && !settings.allowZCloseWithUnpaid) {
      // The admin said a Z never closes with unpaid orders; the clock obeys.
      if (_warnedUnpaidZ != z.id) {
        _warnedUnpaidZ = z.id;
        Logger.instance.warning(
            'Z clock close skipped: ${ZService.displayName(z)} has $unpaid '
            'unpaid order(s) and closing with unpaid orders is not allowed');
      }
      return ZClockCloseOutcome.unpaidBlocked;
    }

    final log = ref.read(activityLogServiceProvider);
    if (unpaid > 0) {
      await log.log(
          ActivityAction.zClosed, 'audit_z_close_unpaid', ['$unpaid']);
    }
    await closeZNow(ref, z, closeMode: ZService.closeAuto);
    await log.log(ActivityAction.zClosed, 'audit_z_clock_closed',
        [ZService.displayName(z), settings.zClockCloseTime]);
    Logger.instance
        .info('Z ${ZService.displayName(z)} closed by the clock close');

    if (settings.zClockClosePrintAtLogin) {
      final prefs = ref.read(sharedPreferencesProvider);
      final pending = prefs.getStringList(kZClockPendingPrintKey) ?? [];
      await prefs.setStringList(
          kZClockPendingPrintKey, {...pending, '${z.id}'}.toList());
    }
    return ZClockCloseOutcome.closed;
  } catch (e) {
    Logger.instance.error('Z clock close failed: $e');
    return null;
  } finally {
    _running = false;
  }
}

Future<int> _unpaidCount(WidgetRef ref, db.Z z) async {
  final sessions = await ref.read(zServiceProvider).sessionsForZ(z.id);
  if (sessions.isEmpty) return 0;
  final res = await ref.read(orderRepositoryProvider).getPaginatedOrdersWithFullDetails(
        page: 0,
        pageSize: 500,
        sessionIds: sessions.map((s) => s.id).toList(),
        unpaidOnly: true,
      );
  return res.orders.where((o) => (o.total - o.totalPaid) > 0.005).length;
}

/// Prints the Z reports the clock closed since the last sign-in. One attempt
/// each: the list is cleared first so a till without a printer does not retry
/// at every login (the Z stays reprintable from Z management). Returns how
/// many failed.
Future<int> printPendingClockZs(WidgetRef ref) async {
  final prefs = ref.read(sharedPreferencesProvider);
  final pending = prefs.getStringList(kZClockPendingPrintKey) ?? const [];
  if (pending.isEmpty) return 0;
  await prefs.remove(kZClockPendingPrintKey);
  var failed = 0;
  for (final raw in pending) {
    final id = int.tryParse(raw);
    if (id == null) continue;
    try {
      final ok = await printZReport(ref, id, isX: false)
          .timeout(const Duration(seconds: 20));
      if (!ok) failed++;
    } catch (e) {
      Logger.instance.warning('Clock-closed Z $id did not print: $e');
      failed++;
    }
  }
  return failed;
}
