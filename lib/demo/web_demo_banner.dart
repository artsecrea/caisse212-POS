import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/database_providers.dart';
import '../utils/app_localizations.dart';
import 'page_reload.dart';
import 'web_demo.dart';

/// Thin strip above every screen of the web demo: says the data is fake and
/// local, and offers a fresh start.
class WebDemoBanner extends ConsumerWidget {
  const WebDemoBanner({super.key, required this.navigatorKey});

  /// The banner sits above the Navigator, so dialogs go through this key.
  final GlobalKey<NavigatorState> navigatorKey;

  Future<void> _confirmReset(WidgetRef ref) async {
    final ctx = navigatorKey.currentContext;
    if (ctx == null) return;
    final l10n = AppLocalizations.of(ctx)!;
    final ok = await showDialog<bool>(
      context: ctx,
      builder: (c) => AlertDialog(
        title: Text(l10n.translate('web_demo_reset')),
        content: Text(l10n.translate('web_demo_reset_confirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(c).pop(false),
            child: Text(l10n.translate('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(c).pop(true),
            child: Text(l10n.translate('web_demo_reset')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await WebDemo.reset(ref.read(sharedPreferencesProvider));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context);
    return Material(
      color: scheme.tertiaryContainer,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 30,
          child: Row(
            children: [
              const SizedBox(width: 12),
              Icon(Icons.science_outlined,
                  size: 16, color: scheme.onTertiaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // Phones get the till's cramped layout: say so up front.
                  l10n?.translate(MediaQuery.sizeOf(context).width < 700
                          ? 'web_demo_banner_short'
                          : 'web_demo_banner') ??
                      'Demo',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12, color: scheme.onTertiaryContainer),
                ),
              ),
              TextButton.icon(
                onPressed: () => _confirmReset(ref),
                icon: const Icon(Icons.restart_alt, size: 16),
                label: Text(
                    MediaQuery.sizeOf(context).width < 700
                        ? ''
                        : l10n?.translate('web_demo_reset') ?? 'Reset',
                    style: const TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  foregroundColor: scheme.onTertiaryContainer,
                  visualDensity: VisualDensity.compact,
                ),
              ),
              const SizedBox(width: 4),
            ],
          ),
        ),
      ),
    );
  }
}

/// Stands in for the server-selection screen in the web demo: a full logout
/// starts the demo over, on a fresh database.
class WebDemoRestart extends StatefulWidget {
  const WebDemoRestart({super.key});

  @override
  State<WebDemoRestart> createState() => _WebDemoRestartState();
}

class _WebDemoRestartState extends State<WebDemoRestart> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      startFreshDemoDatabase();
      reloadPage();
    });
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}
