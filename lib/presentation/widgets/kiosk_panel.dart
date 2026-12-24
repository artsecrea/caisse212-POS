import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../providers/device_providers.dart' show kioskListProvider;
import '../../services/kiosk/kiosk_live_service.dart';
import '../../services/kiosk/kiosk_profile.dart';
import '../../services/kiosk/kiosk_registry.dart';
import '../../utils/app_localizations.dart';
import 'kiosk_profile_dialog.dart';

/// Self-service kiosks on the Devices screen: the ordering switch, pairing
/// requests waiting for approval, and each paired kiosk's live state.
/// The kiosk panel on its own page. Devices is hidden from the menu, and the
/// panel used to live only there, so pairing a kiosk had no way in.
class KiosksScreen extends StatelessWidget {
  const KiosksScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n?.translate('kiosk_panel_title') ?? 'Self-service kiosks')),
      body: const SingleChildScrollView(child: KioskPanel()),
    );
  }
}

class KioskPanel extends ConsumerWidget {
  const KioskPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(kioskRegistryTickProvider);
    final t = AppLocalizations.of(context)!.translate;
    final scheme = Theme.of(context).colorScheme;
    final registry = ref.watch(kioskRegistryProvider);
    final profile = ref.watch(kioskProfileProvider);
    final kiosks = (ref.watch(kioskListProvider).valueOrNull ?? const <Kiosk>[])
        .where((k) => k.deviceId != null)
        .toList();
    final pending = registry.pendingRequests();

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.storefront_rounded, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(t('kiosk_panel_title'),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
              ),
              Text(t('kiosk_ordering')),
              const SizedBox(width: 8),
              Switch(
                value: profile.enabled,
                onChanged: (v) => ref
                    .read(kioskProfileProvider.notifier)
                    .save(profile.copyWith(enabled: v)),
              ),
              const SizedBox(width: 8),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.tune_rounded),
                label: Text(t('kiosk_settings')),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const KioskProfileDialog(),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(t('kiosk_ordering_hint'),
                style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13)),
          ),
          for (final request in pending) _PairingRequestCard(request: request),
          if (kiosks.isEmpty && pending.isEmpty)
            Text(t('kiosk_none'), style: TextStyle(color: scheme.onSurfaceVariant)),
          if (kiosks.isNotEmpty)
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [for (final k in kiosks) _KioskChip(kiosk: k)],
            ),
        ],
      ),
    );
  }
}

class _PairingRequestCard extends ConsumerWidget {
  final KioskPairingRequest request;

  const _PairingRequestCard({required this.request});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context)!.translate;
    final scheme = Theme.of(context).colorScheme;
    final registry = ref.read(kioskRegistryProvider);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(Icons.link_rounded, color: scheme.onPrimaryContainer, size: 32),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${t('kiosk_pairing_request')} · ${request.deviceName}',
                    style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimaryContainer)),
                Text(
                  [
                    t('kiosk_pairing_hint'),
                    if (request.address != null) request.address!,
                    if (request.platform != null) request.platform!,
                  ].join(' · '),
                  style: TextStyle(
                      fontSize: 12, color: scheme.onPrimaryContainer),
                ),
              ],
            ),
          ),
          Text(request.code,
              style: TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 3,
                  color: scheme.onPrimaryContainer,
                  fontFeatures: const [FontFeature.tabularFigures()])),
          const SizedBox(width: 16),
          TextButton(
              onPressed: () => registry.reject(request.id),
              child: Text(t('kiosk_reject'))),
          const SizedBox(width: 6),
          FilledButton.icon(
            icon: const Icon(Icons.check_rounded),
            label: Text(t('kiosk_approve')),
            onPressed: () => registry.approve(request.id),
          ),
        ],
      ),
    );
  }
}

class _KioskChip extends ConsumerWidget {
  final Kiosk kiosk;

  const _KioskChip({required this.kiosk});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = AppLocalizations.of(context)!.translate;
    final scheme = Theme.of(context).colorScheme;
    final registry = ref.read(kioskRegistryProvider);
    final presence = registry.presenceOf(kiosk.id);
    final paired = kiosk.tokenHash != null;
    final online = paired && registry.isOnline(kiosk.id);
    final Color color;
    final String state;
    if (!paired) {
      color = scheme.onSurfaceVariant;
      state = t('kiosk_not_paired');
    } else if (!kiosk.isActive) {
      color = scheme.error;
      state = t('kiosk_disabled');
    } else if (online) {
      color = Colors.green;
      state = _screenLabel(t, presence?.screen) ?? t('kiosk_online');
    } else {
      color = scheme.onSurfaceVariant;
      state = t('kiosk_offline');
    }
    final printer = presence?.printerStatus;
    final printerProblem = online && printer != null && printer != 'OK';

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(online ? Icons.bolt_rounded : Icons.storefront_outlined,
              size: 18, color: color),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(kiosk.name, style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(
                [
                  state,
                  if (presence?.address ?? kiosk.ip case final ip?) ip,
                  if (presence?.appVersion ?? kiosk.appVersion case final v?) 'v$v',
                ].join(' · '),
                style: TextStyle(fontSize: 12, color: color),
              ),
              if (printerProblem)
                Text(t('kiosk_printer_status').replaceAll('{status}', printer),
                    style: TextStyle(
                        fontSize: 12,
                        color: scheme.error,
                        fontWeight: FontWeight.w600)),
            ],
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (action) async {
              switch (action) {
                case 'toggle':
                  await registry.setEnabled(kiosk.id, !kiosk.isActive);
                case 'unpair':
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      content: Text(t('kiosk_unpair_confirm')
                          .replaceAll('{name}', kiosk.name)),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(ctx, false),
                            child: Text(AppLocalizations.of(ctx)!.cancel)),
                        FilledButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: Text(t('kiosk_unpair'))),
                      ],
                    ),
                  );
                  if (ok == true) {
                    ref.read(kioskLiveServiceProvider).publishRevoked(kiosk.id);
                    await registry.unpair(kiosk.id);
                  }
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: 'toggle',
                  child: Text(kiosk.isActive ? t('kiosk_disable') : t('kiosk_enable'))),
              if (paired)
                PopupMenuItem(value: 'unpair', child: Text(t('kiosk_unpair'))),
            ],
          ),
        ],
      ),
    );
  }

  static String? _screenLabel(String Function(String) t, String? screen) =>
      switch (screen) {
        'IDLE' => t('kiosk_screen_idle'),
        'ORDERING' => t('kiosk_screen_ordering'),
        'PAYING' => t('kiosk_screen_paying'),
        'OUT_OF_SERVICE' => t('kiosk_screen_out_of_service'),
        _ => null,
      };
}
