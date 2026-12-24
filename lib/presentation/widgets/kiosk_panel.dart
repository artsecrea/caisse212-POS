import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/database/app_database.dart';
import '../../providers/device_providers.dart' show kioskListProvider;
import '../../services/kiosk/kiosk_live_service.dart';
import '../../services/kiosk/kiosk_profile.dart';
import '../../services/kiosk/kiosk_registry.dart';
import '../../utils/app_localizations.dart';

/// Self-service kiosks on the Devices screen: the ordering switch, pairing
/// requests waiting for approval, and each paired kiosk's live state.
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

/// Edits the [KioskProfile] every kiosk receives from `GET /kiosk/v1/config`.
class KioskProfileDialog extends ConsumerStatefulWidget {
  const KioskProfileDialog({super.key});

  @override
  ConsumerState<KioskProfileDialog> createState() => _KioskProfileDialogState();
}

class _KioskProfileDialogState extends ConsumerState<KioskProfileDialog> {
  late KioskProfile _p;
  late final TextEditingController _maxAmount;
  late final TextEditingController _maxQty;
  late final TextEditingController _idle;
  late final TextEditingController _color;
  late final TextEditingController _media;
  final Map<String, TextEditingController> _texts = {};

  static const _videoExtensions = ['.mp4', '.webm', '.mov', '.m4v'];

  @override
  void initState() {
    super.initState();
    _p = ref.read(kioskProfileProvider);
    _maxAmount = TextEditingController(
        text: _p.maxOrderAmount == null ? '' : _p.maxOrderAmount!.toStringAsFixed(0));
    _maxQty = TextEditingController(text: '${_p.maxQuantityPerLine}');
    _idle = TextEditingController(text: '${_p.idleTimeoutSeconds}');
    _color = TextEditingController(text: _p.primaryColor);
    _media = TextEditingController(text: _p.media.map((m) => m.url).join('\n'));
    for (final lang in KioskProfile.allLanguages) {
      _texts['welcome.$lang'] = TextEditingController(text: _p.welcomeText[lang] ?? '');
      _texts['thanks.$lang'] = TextEditingController(text: _p.thanksText[lang] ?? '');
      _texts['footer.$lang'] = TextEditingController(text: _p.ticketFooter[lang] ?? '');
    }
  }

  @override
  void dispose() {
    for (final c in [_maxAmount, _maxQty, _idle, _color, _media, ..._texts.values]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, String> _textsFor(String prefix) => {
        for (final lang in KioskProfile.allLanguages)
          if (_texts['$prefix.$lang']!.text.trim().isNotEmpty)
            lang: _texts['$prefix.$lang']!.text.trim(),
      };

  Future<void> _save() async {
    final color = _color.text.trim();
    final profile = _p.copyWith(
      maxOrderAmount: () => double.tryParse(_maxAmount.text.replaceAll(',', '.')),
      maxQuantityPerLine: int.tryParse(_maxQty.text),
      idleTimeoutSeconds: int.tryParse(_idle.text),
      primaryColor: RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color) ? color : null,
      welcomeText: _textsFor('welcome'),
      thanksText: _textsFor('thanks'),
      ticketFooter: _textsFor('footer'),
      media: [
        for (final line in _media.text.split('\n'))
          if (line.trim().isNotEmpty)
            KioskMedia(
              type: _videoExtensions.any((e) =>
                      Uri.tryParse(line.trim())?.path.toLowerCase().endsWith(e) ?? false)
                  ? 'video'
                  : 'image',
              url: line.trim(),
            ),
      ],
    );
    // Through fromJson, so the saved profile is clamped exactly as a kiosk
    // will read it.
    await ref
        .read(kioskProfileProvider.notifier)
        .save(KioskProfile.fromJson(profile.toJson()));
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final t = l.translate;
    final digits = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];

    Widget section(String title) => Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 6),
          child: Text(title,
              style: Theme.of(context)
                  .textTheme
                  .titleSmall
                  ?.copyWith(fontWeight: FontWeight.w700)),
        );
    Widget toggle(String label, bool value, ValueChanged<bool> onChanged) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: value,
          onChanged: (v) => setState(() => onChanged(v)),
        );
    Widget field(String label, TextEditingController c,
            {List<TextInputFormatter>? formatters, String? hint, int maxLines = 1}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: TextField(
            controller: c,
            inputFormatters: formatters,
            maxLines: maxLines,
            decoration: InputDecoration(
                labelText: label, helperText: hint, helperMaxLines: 3,
                border: const OutlineInputBorder()),
          ),
        );
    Widget choice<T>(String label, T value, Map<T, String> options, ValueChanged<T> onChanged) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              SegmentedButton<T>(
                segments: [
                  for (final e in options.entries)
                    ButtonSegment(value: e.key, label: Text(e.value)),
                ],
                selected: {value},
                onSelectionChanged: (s) => setState(() => onChanged(s.first)),
              ),
            ],
          ),
        );

    final languageNames = {'fr': 'Français', 'ar': 'العربية', 'en': 'English'};

    return AlertDialog(
      title: Text(t('kiosk_settings')),
      content: SizedBox(
        width: 640,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              section(t('kiosk_section_ordering')),
              Text(t('kiosk_order_types')),
              Wrap(spacing: 8, children: [
                for (final type in KioskProfile.allOrderTypes)
                  FilterChip(
                    label: Text(t(type == 'DINE_IN' ? 'kiosk_dine_in' : 'kiosk_take_away')),
                    selected: _p.orderTypes.contains(type),
                    onSelected: (on) => setState(() {
                      final next = {..._p.orderTypes};
                      on ? next.add(type) : next.remove(type);
                      if (next.isNotEmpty) {
                        _p = _p.copyWith(
                            orderTypes: KioskProfile.allOrderTypes.where(next.contains).toList());
                      }
                    }),
                  ),
              ]),
              toggle(t('kiosk_ask_customer_name'), _p.askCustomerName,
                  (v) => _p = _p.copyWith(askCustomerName: v)),
              toggle(t('kiosk_ask_table_tag'), _p.askTableTag,
                  (v) => _p = _p.copyWith(askTableTag: v)),
              toggle(t('kiosk_allow_notes'), _p.allowLineNotes,
                  (v) => _p = _p.copyWith(allowLineNotes: v)),
              toggle(t('kiosk_print_ticket'), _p.printCustomerTicket,
                  (v) => _p = _p.copyWith(printCustomerTicket: v)),
              field(t('kiosk_max_amount'), _maxAmount, formatters: digits),
              field(t('kiosk_max_qty'), _maxQty,
                  formatters: [FilteringTextInputFormatter.digitsOnly]),
              field(t('kiosk_idle_timeout'), _idle,
                  formatters: [FilteringTextInputFormatter.digitsOnly]),

              section(t('kiosk_section_look')),
              Text(t('kiosk_languages')),
              Wrap(spacing: 8, children: [
                for (final lang in KioskProfile.allLanguages)
                  FilterChip(
                    label: Text(languageNames[lang]!),
                    selected: _p.languages.contains(lang),
                    onSelected: (on) => setState(() {
                      final next = {..._p.languages};
                      on ? next.add(lang) : next.remove(lang);
                      if (next.isEmpty) return;
                      final ordered = KioskProfile.allLanguages.where(next.contains).toList();
                      _p = _p.copyWith(
                        languages: ordered,
                        defaultLanguage:
                            ordered.contains(_p.defaultLanguage) ? null : ordered.first,
                      );
                    }),
                  ),
              ]),
              choice<String>(t('kiosk_default_language'), _p.defaultLanguage,
                  {for (final lang in _p.languages) lang: languageNames[lang]!},
                  (v) => _p = _p.copyWith(defaultLanguage: v)),
              choice<String>(t('kiosk_card_style'), _p.productCardStyle,
                  {'large': t('kiosk_card_large'), 'compact': t('kiosk_card_compact')},
                  (v) => _p = _p.copyWith(productCardStyle: v)),
              choice<String>(t('kiosk_category_layout'), _p.categoryLayout,
                  {'side': t('kiosk_layout_side'), 'top': t('kiosk_layout_top')},
                  (v) => _p = _p.copyWith(categoryLayout: v)),
              toggle(t('kiosk_theme_dark'), _p.themeMode == 'dark',
                  (v) => _p = _p.copyWith(themeMode: v ? 'dark' : 'light')),
              toggle(t('kiosk_show_descriptions'), _p.showDescriptions,
                  (v) => _p = _p.copyWith(showDescriptions: v)),
              toggle(t('kiosk_show_prep_time'), _p.showPrepTime,
                  (v) => _p = _p.copyWith(showPrepTime: v)),
              field(t('kiosk_primary_color'), _color, hint: '#E63946'),

              section(t('kiosk_section_texts')),
              Text(t('kiosk_texts_hint'),
                  style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
              for (final lang in _p.languages) ...[
                field('${t('kiosk_welcome_text')} (${lang.toUpperCase()})',
                    _texts['welcome.$lang']!),
                field('${t('kiosk_thanks_text')} (${lang.toUpperCase()})',
                    _texts['thanks.$lang']!),
                field('${t('kiosk_ticket_footer')} (${lang.toUpperCase()})',
                    _texts['footer.$lang']!),
              ],

              section(t('kiosk_section_screen')),
              field(t('kiosk_media'), _media, hint: t('kiosk_media_hint'), maxLines: 5),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: _save, child: Text(l.save)),
      ],
    );
  }
}
