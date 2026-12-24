import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/admin_elevation_provider.dart';
import '../../providers/database_providers.dart';
import '../../providers/order_provider.dart';
import '../../providers/settings_provider.dart';
import '../../services/z_clock_close.dart';
import '../../utils/app_localizations.dart';
import '../../utils/snackbar_helper.dart';

/// Checks the admin's opt-in clock close once a minute, whatever screen is up
/// (at 05:00 the till usually sits on the login screen). Invisible, mounted
/// once above the Navigator like UpdateWatcher.
///
/// When the close happens while someone is signed in (with an empty cart —
/// [runZClockClose] waits otherwise), their session ended with the Z, so they
/// go back to the login screen; the next sign-in prints the Z and opens a new
/// one.
class ZClockCloseWatcher extends ConsumerStatefulWidget {
  final GlobalKey<NavigatorState> navigatorKey;

  const ZClockCloseWatcher({super.key, required this.navigatorKey});

  @override
  ConsumerState<ZClockCloseWatcher> createState() => _ZClockCloseWatcherState();
}

class _ZClockCloseWatcherState extends ConsumerState<ZClockCloseWatcher> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _check() async {
    if (!mounted || !ref.read(settingsProvider).zClockCloseEnabled) return;
    final wasSignedIn = ref.read(currentUserProvider) != null;
    final outcome = await runZClockClose(ref, atLogin: false);
    if (!mounted || outcome != ZClockCloseOutcome.closed || !wasSignedIn) {
      return;
    }
    ref.read(currentUserProvider.notifier).state = null;
    ref.read(currentSessionProvider.notifier).state = null;
    ref.read(adminElevationProvider.notifier).state = null;
    ref.read(orderProvider.notifier).clearOrder();
    FocusManager.instance.primaryFocus?.unfocus();
    widget.navigatorKey.currentState
        ?.pushNamedAndRemoveUntil('/login', (route) => false);
    final ctx = widget.navigatorKey.currentContext;
    final l10n =
        ctx == null || !ctx.mounted ? null : AppLocalizations.of(ctx);
    if (l10n != null) {
      SnackBarHelper.showToast(
        l10n
            .translate('z_clock_closed_toast')
            .replaceAll('{0}', ref.read(settingsProvider).zClockCloseTime),
        kind: ToastKind.info,
      );
    }
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
