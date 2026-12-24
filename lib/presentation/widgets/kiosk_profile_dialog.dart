import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/kiosk/kiosk_media_store.dart';
import '../../services/kiosk/kiosk_profile.dart';
import '../../utils/app_localizations.dart';

/// Edits the [KioskProfile] every kiosk receives from `GET /kiosk/v1/config`:
/// ordering rules, the look (template, colours, corners), the logo and the
/// welcome screen media, the order-type photos and the texts.
class KioskProfileDialog extends ConsumerStatefulWidget {
  const KioskProfileDialog({super.key});

  @override
  ConsumerState<KioskProfileDialog> createState() => _KioskProfileDialogState();
}

enum _Page { ordering, appearance, brand, orderTypes, texts }

class _KioskProfileDialogState extends ConsumerState<KioskProfileDialog> {
  late KioskProfile _p;
  _Page _page = _Page.appearance;
  bool _busy = false;
  late final TextEditingController _maxAmount;
  late final TextEditingController _maxQty;
  late final TextEditingController _idle;
  final Map<String, TextEditingController> _texts = {};

  @override
  void initState() {
    super.initState();
    _p = ref.read(kioskProfileProvider);
    _maxAmount = TextEditingController(
        text: _p.maxOrderAmount == null ? '' : _p.maxOrderAmount!.toStringAsFixed(0));
    _maxQty = TextEditingController(text: '${_p.maxQuantityPerLine}');
    _idle = TextEditingController(text: '${_p.idleTimeoutSeconds}');
    for (final lang in KioskProfile.allLanguages) {
      _texts['welcome.$lang'] = TextEditingController(text: _p.welcomeText[lang] ?? '');
      _texts['thanks.$lang'] = TextEditingController(text: _p.thanksText[lang] ?? '');
      _texts['footer.$lang'] = TextEditingController(text: _p.ticketFooter[lang] ?? '');
    }
  }

  @override
  void dispose() {
    for (final c in [_maxAmount, _maxQty, _idle, ..._texts.values]) {
      c.dispose();
    }
    super.dispose();
  }

  String t(String key) => AppLocalizations.of(context)!.translate(key);

  Map<String, String> _textsFor(String prefix) => {
        for (final lang in KioskProfile.allLanguages)
          if (_texts['$prefix.$lang']!.text.trim().isNotEmpty)
            lang: _texts['$prefix.$lang']!.text.trim(),
      };

  Future<void> _save() async {
    final profile = _p.copyWith(
      maxOrderAmount: () => double.tryParse(_maxAmount.text.replaceAll(',', '.')),
      maxQuantityPerLine: int.tryParse(_maxQty.text),
      idleTimeoutSeconds: int.tryParse(_idle.text),
      welcomeText: _textsFor('welcome'),
      thanksText: _textsFor('thanks'),
      ticketFooter: _textsFor('footer'),
    );
    // Through fromJson, so the saved profile is clamped exactly as a kiosk
    // will read it.
    final saved = KioskProfile.fromJson(profile.toJson());
    await ref.read(kioskProfileProvider.notifier).save(saved);
    // Uploads nobody points at any more (replaced, removed, or added and then
    // cancelled earlier) leave the disk here.
    try {
      await ref.read(kioskMediaStoreProvider).prune(saved.mediaFileNames);
    } catch (_) {}
    if (mounted) Navigator.pop(context);
  }

  /// Copies a picked file into the kiosk media and returns its served path.
  Future<String?> _upload(List<String> extensions) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: extensions,
    );
    final path = picked?.files.single.path;
    if (path == null) return null;
    setState(() => _busy = true);
    try {
      return await ref.read(kioskMediaStoreProvider).add(File(path));
    } on KioskMediaException catch (e) {
      _snack(t(e.code == 'TOO_LARGE' ? 'kiosk_media_too_large' : 'kiosk_media_unsupported'));
      return null;
    } catch (e) {
      _snack('$e');
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _addMediaFile() async {
    final url = await _upload([...KioskMediaStore.imageExtensions, ...KioskMediaStore.videoExtensions]);
    if (url == null) return;
    setState(() => _p = _p.copyWith(media: [
          ..._p.media,
          KioskMedia(type: KioskMediaStore.isVideo(url) ? 'video' : 'image', url: url),
        ]));
  }

  Future<void> _addMediaLink() async {
    final controller = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('kiosk_media_add_link')),
        content: SizedBox(
          width: 480,
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              hintText: 'https://',
              helperText: t('kiosk_media_link_hint'),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(AppLocalizations.of(context)!.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: Text(AppLocalizations.of(context)!.save)),
        ],
      ),
    );
    controller.dispose();
    final uri = Uri.tryParse(url ?? '');
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) return;
    setState(() => _p = _p.copyWith(media: [
          ..._p.media,
          KioskMedia(type: KioskMediaStore.isVideo(url!) ? 'video' : 'image', url: url),
        ]));
  }

  void _moveMedia(int index, int by) {
    final list = [..._p.media];
    final target = index + by;
    if (target < 0 || target >= list.length) return;
    final item = list.removeAt(index);
    list.insert(target, item);
    setState(() => _p = _p.copyWith(media: list));
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final pages = {
      _Page.ordering: (Icons.receipt_long_outlined, t('kiosk_section_ordering')),
      _Page.appearance: (Icons.palette_outlined, t('kiosk_section_appearance')),
      _Page.brand: (Icons.slideshow_outlined, t('kiosk_section_brand')),
      _Page.orderTypes: (Icons.restaurant_outlined, t('kiosk_section_order_type_photos')),
      _Page.texts: (Icons.translate, t('kiosk_section_languages')),
    };
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1040, maxHeight: 760),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 12, 12),
              child: Row(
                children: [
                  Icon(Icons.storefront_outlined, color: scheme.primary),
                  const SizedBox(width: 12),
                  Expanded(
                      child: Text(t('kiosk_settings'),
                          style: Theme.of(context).textTheme.titleLarge)),
                  IconButton(onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: 240,
                    child: ListView(
                      padding: const EdgeInsets.all(12),
                      children: [
                        for (final e in pages.entries)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: ListTile(
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                              selected: _page == e.key,
                              selectedTileColor: scheme.primaryContainer,
                              selectedColor: scheme.onPrimaryContainer,
                              leading: Icon(e.value.$1),
                              title: Text(e.value.$2),
                              onTap: () => setState(() => _page = e.key),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: Stack(
                      children: [
                        ListView(
                          key: ValueKey(_page),
                          padding: const EdgeInsets.fromLTRB(28, 20, 28, 28),
                          children: switch (_page) {
                            _Page.ordering => _ordering(),
                            _Page.appearance => _appearance(),
                            _Page.brand => _brand(),
                            _Page.orderTypes => _orderTypePhotos(),
                            _Page.texts => _languagesAndTexts(),
                          },
                        ),
                        if (_busy)
                          Positioned.fill(
                            child: ColoredBox(
                              color: scheme.surface.withValues(alpha: 0.7),
                              child: Center(
                                child: Column(mainAxisSize: MainAxisSize.min, children: [
                                  const CircularProgressIndicator(),
                                  const SizedBox(height: 12),
                                  Text(t('kiosk_media_copying')),
                                ]),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
                  const SizedBox(width: 12),
                  FilledButton(onPressed: _busy ? null : _save, child: Text(l.save)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ pages

  List<Widget> _ordering() {
    final digits = [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))];
    return [
      _Heading(t('kiosk_section_ordering')),
      _Setting(
        title: t('kiosk_order_types'),
        help: t('kiosk_order_types_hint'),
        below: Wrap(spacing: 8, children: [
          for (final type in KioskProfile.allOrderTypes)
            FilterChip(
              label: Text(t(type == 'DINE_IN' ? 'kiosk_dine_in' : 'kiosk_take_away')),
              selected: _p.orderTypes.contains(type),
              onSelected: (on) => setState(() {
                final next = {..._p.orderTypes};
                on ? next.add(type) : next.remove(type);
                if (next.isNotEmpty) {
                  _p = _p.copyWith(orderTypes: KioskProfile.allOrderTypes.where(next.contains).toList());
                }
              }),
            ),
        ]),
      ),
      _toggle('kiosk_ask_customer_name', _p.askCustomerName, (v) => _p = _p.copyWith(askCustomerName: v)),
      _toggle('kiosk_ask_table_tag', _p.askTableTag, (v) => _p = _p.copyWith(askTableTag: v)),
      _toggle('kiosk_allow_notes', _p.allowLineNotes, (v) => _p = _p.copyWith(allowLineNotes: v)),
      _toggle('kiosk_print_ticket', _p.printCustomerTicket, (v) => _p = _p.copyWith(printCustomerTicket: v)),
      _field('kiosk_max_amount', _maxAmount, digits),
      _field('kiosk_max_qty', _maxQty, [FilteringTextInputFormatter.digitsOnly]),
      _field('kiosk_idle_timeout', _idle, [FilteringTextInputFormatter.digitsOnly]),
    ];
  }

  List<Widget> _appearance() {
    final template = KioskTemplate.of(_p.template);
    return [
      _Heading(t('kiosk_template'), help: t('kiosk_template_hint')),
      LayoutBuilder(builder: (context, box) {
        final columns = box.maxWidth > 640 ? 4 : 2;
        final width = (box.maxWidth - 12 * (columns - 1)) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final tpl in KioskTemplate.all)
              SizedBox(
                width: width,
                child: _TemplateCard(
                  template: tpl,
                  name: t('kiosk_tpl_${tpl.id}'),
                  description: t('kiosk_tpl_${tpl.id}_desc'),
                  selected: _p.template == tpl.id,
                  onTap: () => setState(() => _p = _p.withTemplate(tpl)),
                ),
              ),
          ],
        );
      }),
      const SizedBox(height: 12),
      _choice<String>('kiosk_mode', _p.themeMode,
          {'light': t('kiosk_mode_light'), 'dark': t('kiosk_mode_dark')},
          (v) => _p = _p.copyWith(themeMode: v)),
      _choice<String>('kiosk_corners', _p.corners ?? '',
          {
            '': t('kiosk_corners_template'),
            'sharp': t('kiosk_corners_sharp'),
            'soft': t('kiosk_corners_soft'),
            'round': t('kiosk_corners_round'),
          },
          (v) => _p = _p.copyWith(corners: () => v.isEmpty ? null : v)),
      _Heading(t('kiosk_colors'), help: t('kiosk_colors_hint')),
      _ColorSetting(
        title: t('kiosk_primary_color'),
        help: t('kiosk_primary_color_hint'),
        value: _p.primaryColor,
        palette: _ColorSetting.brandPalette,
        invalidText: t('kiosk_color_invalid'),
        onChanged: (v) => setState(() => _p = _p.copyWith(primaryColor: v ?? template.primaryColor)),
      ),
      _ColorSetting(
        title: t('kiosk_accent_color'),
        help: t('kiosk_accent_color_hint'),
        value: _p.accentColor,
        fallback: template.accentColor,
        palette: _ColorSetting.brandPalette,
        resetLabel: t('kiosk_color_template_default'),
        invalidText: t('kiosk_color_invalid'),
        onChanged: (v) => setState(() => _p = _p.copyWith(accentColor: () => v)),
      ),
      _ColorSetting(
        title: t('kiosk_background_color'),
        help: t('kiosk_background_color_hint'),
        value: _p.backgroundColor,
        palette: _ColorSetting.neutralPalette,
        resetLabel: t('kiosk_color_template_default'),
        invalidText: t('kiosk_color_invalid'),
        onChanged: (v) => setState(() => _p = _p.copyWith(backgroundColor: () => v)),
      ),
      _ColorSetting(
        title: t('kiosk_surface_color'),
        help: t('kiosk_surface_color_hint'),
        value: _p.surfaceColor,
        palette: _ColorSetting.neutralPalette,
        resetLabel: t('kiosk_color_template_default'),
        invalidText: t('kiosk_color_invalid'),
        onChanged: (v) => setState(() => _p = _p.copyWith(surfaceColor: () => v)),
      ),
      _ColorSetting(
        title: t('kiosk_text_color'),
        help: t('kiosk_text_color_hint'),
        value: _p.textColor,
        palette: _ColorSetting.neutralPalette,
        resetLabel: t('kiosk_color_template_default'),
        invalidText: t('kiosk_color_invalid'),
        onChanged: (v) => setState(() => _p = _p.copyWith(textColor: () => v)),
      ),
      _Heading(t('kiosk_section_menu_look')),
      _choice<String>('kiosk_card_style', _p.productCardStyle,
          {'large': t('kiosk_card_large'), 'compact': t('kiosk_card_compact')},
          (v) => _p = _p.copyWith(productCardStyle: v)),
      _choice<String>('kiosk_category_layout', _p.categoryLayout,
          {'side': t('kiosk_layout_side'), 'top': t('kiosk_layout_top')},
          (v) => _p = _p.copyWith(categoryLayout: v)),
      _toggle('kiosk_show_descriptions', _p.showDescriptions, (v) => _p = _p.copyWith(showDescriptions: v)),
      _toggle('kiosk_show_prep_time', _p.showPrepTime, (v) => _p = _p.copyWith(showPrepTime: v)),
    ];
  }

  List<Widget> _brand() {
    final scheme = Theme.of(context).colorScheme;
    return [
      _Heading(t('kiosk_section_logo'), help: t('kiosk_logo_hint')),
      _choice<String>('kiosk_logo_idle', _p.logoIdle,
          {'center': t('kiosk_logo_center'), 'top': t('kiosk_logo_top'), 'hidden': t('kiosk_logo_hidden')},
          (v) => _p = _p.copyWith(logoIdle: v)),
      _choice<String>('kiosk_logo_header', _p.logoHeader,
          {'start': t('kiosk_logo_start'), 'center': t('kiosk_logo_center'), 'hidden': t('kiosk_logo_hidden')},
          (v) => _p = _p.copyWith(logoHeader: v)),
      _choice<String>('kiosk_logo_size', _p.logoSize,
          {'small': t('kiosk_size_small'), 'medium': t('kiosk_size_medium'), 'large': t('kiosk_size_large')},
          (v) => _p = _p.copyWith(logoSize: v)),
      _toggle('kiosk_logo_show_name', _p.logoShowName, (v) => _p = _p.copyWith(logoShowName: v)),
      _Heading(t('kiosk_section_idle')),
      _choice<String>('kiosk_idle_layout', _p.idleLayout,
          {'fullscreen': t('kiosk_idle_fullscreen'), 'split': t('kiosk_idle_split')},
          (v) => _p = _p.copyWith(idleLayout: v)),
      _toggle('kiosk_idle_show_welcome', _p.idleShowWelcome, (v) => _p = _p.copyWith(idleShowWelcome: v)),
      _toggle('kiosk_idle_video_sound', _p.idleVideoSound, (v) => _p = _p.copyWith(idleVideoSound: v)),
      _Heading(t('kiosk_media'), help: t('kiosk_media_hint')),
      if (_p.media.isEmpty)
        Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(t('kiosk_media_empty'), style: TextStyle(color: scheme.onSurfaceVariant)),
        ),
      for (var i = 0; i < _p.media.length; i++)
        _MediaRow(
          key: ValueKey('${_p.media[i].url}#$i'),
          item: _p.media[i],
          typeLabel: t(_p.media[i].type == 'video' ? 'kiosk_media_video' : 'kiosk_media_image'),
          durationLabel: t('kiosk_media_duration'),
          upLabel: t('kiosk_move_up'),
          downLabel: t('kiosk_move_down'),
          removeLabel: t('kiosk_remove'),
          onUp: i == 0 ? null : () => _moveMedia(i, -1),
          onDown: i == _p.media.length - 1 ? null : () => _moveMedia(i, 1),
          onRemove: () => setState(() => _p = _p.copyWith(media: [..._p.media]..removeAt(i))),
          onDuration: (s) => setState(() {
            final list = [..._p.media];
            list[i] = KioskMedia(type: list[i].type, url: list[i].url, durationSeconds: s);
            _p = _p.copyWith(media: list);
          }),
        ),
      const SizedBox(height: 12),
      Wrap(spacing: 12, runSpacing: 8, children: [
        FilledButton.tonalIcon(
          onPressed: _busy ? null : _addMediaFile,
          icon: const Icon(Icons.upload_file),
          label: Text(t('kiosk_media_add_file')),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _addMediaLink,
          icon: const Icon(Icons.link),
          label: Text(t('kiosk_media_add_link')),
        ),
      ]),
    ];
  }

  List<Widget> _orderTypePhotos() {
    return [
      _Heading(t('kiosk_section_order_type_photos'), help: t('kiosk_order_type_photos_hint')),
      Wrap(spacing: 16, runSpacing: 16, children: [
        for (final type in _p.orderTypes)
          SizedBox(
            width: 320,
            child: Card(
              clipBehavior: Clip.antiAlias,
              margin: EdgeInsets.zero,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 4 / 3,
                    child: _p.orderTypeImages[type] == null
                        ? ColoredBox(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            child: Icon(
                              type == 'DINE_IN' ? Icons.restaurant : Icons.shopping_bag_outlined,
                              size: 56,
                              color: Theme.of(context).colorScheme.onSurfaceVariant,
                            ),
                          )
                        : _MediaPreview(url: _p.orderTypeImages[type]!),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(
                        child: Text(t(type == 'DINE_IN' ? 'kiosk_dine_in' : 'kiosk_take_away'),
                            style: Theme.of(context).textTheme.titleMedium),
                      ),
                      if (_p.orderTypeImages[type] != null)
                        IconButton(
                          tooltip: t('kiosk_remove'),
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => setState(() =>
                              _p = _p.copyWith(orderTypeImages: {..._p.orderTypeImages}..remove(type))),
                        ),
                      FilledButton.tonal(
                        onPressed: _busy
                            ? null
                            : () async {
                                final url = await _upload(KioskMediaStore.imageExtensions);
                                if (url == null) return;
                                setState(() => _p = _p.copyWith(
                                    orderTypeImages: {..._p.orderTypeImages, type: url}));
                              },
                        child: Text(t(_p.orderTypeImages[type] == null
                            ? 'kiosk_photo_choose'
                            : 'kiosk_photo_change')),
                      ),
                    ]),
                  ),
                ],
              ),
            ),
          ),
      ]),
    ];
  }

  List<Widget> _languagesAndTexts() {
    final languageNames = {'fr': 'Français', 'ar': 'العربية', 'en': 'English'};
    return [
      _Heading(t('kiosk_section_languages')),
      _Setting(
        title: t('kiosk_languages'),
        help: t('kiosk_languages_hint'),
        below: Wrap(spacing: 8, children: [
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
                  defaultLanguage: ordered.contains(_p.defaultLanguage) ? null : ordered.first,
                );
              }),
            ),
        ]),
      ),
      _choice<String>('kiosk_default_language', _p.defaultLanguage,
          {for (final lang in _p.languages) lang: languageNames[lang]!},
          (v) => _p = _p.copyWith(defaultLanguage: v)),
      _Heading(t('kiosk_section_texts'), help: t('kiosk_texts_hint')),
      for (final lang in _p.languages) ...[
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(languageNames[lang]!, style: Theme.of(context).textTheme.titleSmall),
        ),
        _textField('${t('kiosk_welcome_text')} (${lang.toUpperCase()})', _texts['welcome.$lang']!),
        _textField('${t('kiosk_thanks_text')} (${lang.toUpperCase()})', _texts['thanks.$lang']!),
        _textField('${t('kiosk_ticket_footer')} (${lang.toUpperCase()})', _texts['footer.$lang']!),
      ],
    ];
  }

  // ------------------------------------------------------------------ rows

  Widget _toggle(String key, bool value, ValueChanged<bool> onChanged) => _Setting(
        title: t(key),
        help: t('${key}_hint'),
        trailing: Switch(value: value, onChanged: (v) => setState(() => onChanged(v))),
      );

  Widget _choice<T>(String key, T value, Map<T, String> options, ValueChanged<T> onChanged) => _Setting(
        title: t(key),
        help: t('${key}_hint'),
        trailing: SegmentedButton<T>(
          showSelectedIcon: false,
          segments: [for (final e in options.entries) ButtonSegment(value: e.key, label: Text(e.value))],
          selected: {value},
          onSelectionChanged: (s) => setState(() => onChanged(s.first)),
        ),
      );

  Widget _field(String key, TextEditingController c, List<TextInputFormatter> formatters) => _Setting(
        title: t(key),
        help: t('${key}_hint'),
        trailing: SizedBox(
          width: 140,
          child: TextField(
            controller: c,
            inputFormatters: formatters,
            textAlign: TextAlign.end,
            decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
          ),
        ),
      );

  Widget _textField(String label, TextEditingController c) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: c,
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        ),
      );
}

class _Heading extends StatelessWidget {
  final String title;
  final String? help;

  const _Heading(this.title, {this.help});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 18, bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            if (help != null) ...[
              const SizedBox(height: 4),
              Text(help!, style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant)),
            ],
          ],
        ),
      );
}

/// A setting: its name and a one-line explanation, the control at the end or
/// underneath.
class _Setting extends StatelessWidget {
  final String title;
  final String help;
  final Widget? trailing;
  final Widget? below;

  const _Setting({required this.title, required this.help, this.trailing, this.below});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.bodyLarge),
        if (help.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(help, style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
          ),
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (trailing == null)
            text
          else
            Row(children: [
              Expanded(child: text),
              const SizedBox(width: 16),
              trailing!,
            ]),
          if (below != null) ...[const SizedBox(height: 8), below!],
        ],
      ),
    );
  }
}

Color? _parseHex(String? hex) {
  if (hex == null || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex)) return null;
  return Color(0xFF000000 | int.parse(hex.substring(1), radix: 16));
}

/// A drawn miniature of a template: background, header, cards with its
/// corners, a button in its accent.
class _TemplateCard extends StatelessWidget {
  final KioskTemplate template;
  final String name;
  final String description;
  final bool selected;
  final VoidCallback onTap;

  const _TemplateCard({
    required this.template,
    required this.name,
    required this.description,
    required this.selected,
    required this.onTap,
  });

  static const _backgrounds = {
    'essential': (Color(0xFFF4F5F7), Color(0xFFFFFFFF), Color(0xFF1B1F24)),
    'signature': (Color(0xFF111317), Color(0xFF1C1F24), Color(0xFFF2EEE6)),
    'bistro': (Color(0xFFF6F1E9), Color(0xFFFFFDF8), Color(0xFF2B2420)),
    'express': (Color(0xFFFFFFFF), Color(0xFFF3F3F3), Color(0xFF141414)),
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (bg, surface, ink) = _backgrounds[template.id]!;
    final primary = _parseHex(template.primaryColor)!;
    final accent = _parseHex(template.accentColor)!;
    final radius = switch (template.corners) { 'sharp' => 1.5, 'round' => 9.0, _ => 5.0 };
    Widget tile() => Expanded(
          child: Container(
            margin: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: ink.withValues(alpha: 0.08)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: primary.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.vertical(top: Radius.circular(radius)),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(3),
                  child: Container(height: 3, width: 18, color: ink.withValues(alpha: 0.6)),
                ),
              ],
            ),
          ),
        );
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? scheme.primary : scheme.outlineVariant, width: selected ? 2 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Container(
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(6)),
                padding: const EdgeInsets.all(6),
                child: Column(children: [
                  Row(children: [
                    Container(
                      width: 22,
                      height: 7,
                      decoration: BoxDecoration(color: primary, borderRadius: BorderRadius.circular(radius / 2)),
                    ),
                    const Spacer(),
                    Container(width: 14, height: 5, color: ink.withValues(alpha: 0.3)),
                  ]),
                  const SizedBox(height: 4),
                  Expanded(child: Row(children: [tile(), tile(), tile()])),
                  const SizedBox(height: 4),
                  Container(
                    height: 9,
                    decoration: BoxDecoration(color: primary, borderRadius: BorderRadius.circular(radius)),
                    alignment: Alignment.centerRight,
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Container(
                      width: 12,
                      height: 4,
                      decoration: BoxDecoration(color: accent, borderRadius: BorderRadius.circular(2)),
                    ),
                  ),
                ]),
              ),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                  child: Text(name,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700))),
              if (selected) Icon(Icons.check_circle, size: 18, color: scheme.primary),
            ]),
            const SizedBox(height: 2),
            Text(description,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}

/// A colour: swatches, a hex field, and for optional colours a way back to
/// the template's.
class _ColorSetting extends StatefulWidget {
  final String title;
  final String help;

  /// Null = the template's (only when [resetLabel] is given).
  final String? value;

  /// Shown when [value] is null, for the colours whose template value the
  /// dialog knows.
  final String? fallback;
  final List<String> palette;
  final String? resetLabel;
  final String invalidText;
  final ValueChanged<String?> onChanged;

  const _ColorSetting({
    required this.title,
    required this.help,
    required this.value,
    this.fallback,
    required this.palette,
    this.resetLabel,
    required this.invalidText,
    required this.onChanged,
  });

  static const brandPalette = [
    '#1F3A5F', '#0B5394', '#1F6FEB', '#00897B', '#2F5D50', '#2E7D32', '#6A1B9A', '#AD1457',
    '#E63946', '#D62828', '#B5452B', '#F77F00', '#FFB703', '#E0A526', '#C8A96A', '#212121',
  ];

  static const neutralPalette = [
    '#FFFFFF', '#FAFAF8', '#F7F7F5', '#F4F5F7', '#F6F1E9', '#EDEFF2', '#E5E7EB', '#D1D5DB',
    '#6B7280', '#374151', '#2B2D33', '#1F2937', '#1C1F24', '#141414', '#111317', '#000000',
  ];

  @override
  State<_ColorSetting> createState() => _ColorSettingState();
}

class _ColorSettingState extends State<_ColorSetting> {
  late final TextEditingController _hex = TextEditingController(text: widget.value ?? '');
  String? _error;

  @override
  void didUpdateWidget(_ColorSetting old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value && _hex.text.toUpperCase() != (widget.value ?? '').toUpperCase()) {
      _hex.text = widget.value ?? '';
      _error = null;
    }
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _typed(String raw) {
    var v = raw.trim();
    if (v.isEmpty) {
      setState(() => _error = null);
      if (widget.resetLabel != null) widget.onChanged(null);
      return;
    }
    if (!v.startsWith('#')) v = '#$v';
    if (RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v)) {
      setState(() => _error = null);
      widget.onChanged(v.toUpperCase());
    } else {
      setState(() => _error = widget.invalidText);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final shown = _parseHex(widget.value ?? widget.fallback);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: shown,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: shown == null ? Icon(Icons.auto_awesome, size: 16, color: scheme.onSurfaceVariant) : null,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(widget.title, style: Theme.of(context).textTheme.bodyLarge),
                Text(
                  widget.value == null && widget.resetLabel != null
                      ? '${widget.help} · ${widget.resetLabel}'
                      : widget.help,
                  style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant),
                ),
              ]),
            ),
            SizedBox(
              width: 130,
              child: TextField(
                controller: _hex,
                onChanged: _typed,
                inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[#0-9a-fA-F]')), LengthLimitingTextInputFormatter(7)],
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.fallback ?? '#RRGGBB',
                  errorText: _error,
                  errorMaxLines: 2,
                  border: const OutlineInputBorder(),
                ),
              ),
            ),
            if (widget.resetLabel != null)
              IconButton(
                tooltip: widget.resetLabel,
                onPressed: widget.value == null ? null : () => widget.onChanged(null),
                icon: const Icon(Icons.restart_alt),
              ),
          ]),
          const SizedBox(height: 8),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final hex in widget.palette)
              Tooltip(
                message: hex,
                child: InkWell(
                  onTap: () => widget.onChanged(hex),
                  customBorder: const CircleBorder(),
                  child: Container(
                    width: 26,
                    height: 26,
                    decoration: BoxDecoration(
                      color: _parseHex(hex),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: (widget.value ?? '').toUpperCase() == hex ? scheme.primary : scheme.outlineVariant,
                        width: (widget.value ?? '').toUpperCase() == hex ? 3 : 1,
                      ),
                    ),
                  ),
                ),
              ),
          ]),
        ],
      ),
    );
  }
}

/// An uploaded file or a link, as a picture (or a film icon for videos).
class _MediaPreview extends ConsumerStatefulWidget {
  final String url;

  const _MediaPreview({required this.url});

  @override
  ConsumerState<_MediaPreview> createState() => _MediaPreviewState();
}

class _MediaPreviewState extends ConsumerState<_MediaPreview> {
  // Looked up once per file, not at every rebuild (a new future each build
  // makes the thumbnail blink).
  Future<File?>? _file;
  String? _for;

  @override
  Widget build(BuildContext context) {
    final url = widget.url;
    final scheme = Theme.of(context).colorScheme;
    final placeholder = ColoredBox(
      color: scheme.surfaceContainerHighest,
      child: Icon(KioskMediaStore.isVideo(url) ? Icons.movie_outlined : Icons.image_outlined,
          color: scheme.onSurfaceVariant),
    );
    if (KioskMediaStore.isVideo(url)) return placeholder;
    final name = KioskMediaStore.nameOf(url);
    if (name == null) {
      return Image.network(url, fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder);
    }
    if (_for != name) {
      _for = name;
      _file = ref.read(kioskMediaStoreProvider).file(name);
    }
    return FutureBuilder<File?>(
      future: _file,
      builder: (context, snap) => snap.data == null
          ? placeholder
          : Image.file(snap.data!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => placeholder),
    );
  }
}

class _MediaRow extends StatelessWidget {
  final KioskMedia item;
  final String typeLabel;
  final String durationLabel;
  final String upLabel;
  final String downLabel;
  final String removeLabel;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onRemove;
  final ValueChanged<int> onDuration;

  const _MediaRow({
    super.key,
    required this.item,
    required this.typeLabel,
    required this.durationLabel,
    required this.upLabel,
    required this.downLabel,
    required this.removeLabel,
    required this.onUp,
    required this.onDown,
    required this.onRemove,
    required this.onDuration,
  });

  static const _durations = [5, 8, 10, 15, 20, 30, 60];

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final name = KioskMediaStore.nameOf(item.url) ?? item.url;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border.all(color: scheme.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(width: 96, height: 60, child: _MediaPreview(url: item.url)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(typeLabel, style: Theme.of(context).textTheme.titleSmall),
            Text(name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ]),
        ),
        if (item.type == 'image') ...[
          Text(durationLabel, style: TextStyle(color: scheme.onSurfaceVariant)),
          const SizedBox(width: 8),
          DropdownButton<int>(
            value: _durations.contains(item.durationSeconds) ? item.durationSeconds : null,
            hint: Text('${item.durationSeconds} s'),
            items: [for (final s in _durations) DropdownMenuItem(value: s, child: Text('$s s'))],
            onChanged: (s) => s == null ? null : onDuration(s),
          ),
        ],
        IconButton(tooltip: upLabel, onPressed: onUp, icon: const Icon(Icons.arrow_upward)),
        IconButton(tooltip: downLabel, onPressed: onDown, icon: const Icon(Icons.arrow_downward)),
        IconButton(tooltip: removeLabel, onPressed: onRemove, icon: const Icon(Icons.delete_outline)),
      ]),
    );
  }
}
