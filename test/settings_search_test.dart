import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:caisse212/presentation/settings/settings_search.dart';
import 'package:caisse212/presentation/settings/settings_search_index.dart';
import 'package:caisse212/utils/app_localizations.dart';

import '../tool/gen_settings_search_index.dart' as gen;

void main() {
  final fr = AppLocalizations(const Locale('fr'));
  final en = AppLocalizations(const Locale('en'));
  final all = kSettingsSectionKeys.length;

  test('checked-in index matches the settings source', () {
    final fresh = gen.renderIndex(
        gen.buildIndex((p) => File(p).readAsStringSync()));
    final onDisk = File(gen.indexPath).readAsStringSync();
    expect(onDisk.replaceAll('\r', ''), fresh,
        reason: 'run: dart run tool/gen_settings_search_index.dart');
  });

  test('finds a setting by its title, without accents', () {
    final hits = searchSettings('cloture auto', sectionCount: all, tr: fr.translate);
    final z = hits.where((h) => h.title == 'Clôturer le Z automatiquement');
    expect(z, hasLength(1));
    expect(z.single.section, kSettingsSectionKeys.indexOf('session_close_rules'));
    expect(z.single.subtitle, contains('panier'),
        reason: 'the explanation rides under its title');
  });

  test('finds a setting by words of its explanation', () {
    final hits = searchSettings('sonnerie', sectionCount: all, tr: fr.translate);
    expect(hits.map((h) => h.title), contains('Son au toucher'));
  });

  test('every word must match', () {
    final hits = searchSettings('keyboard width', sectionCount: all, tr: en.translate);
    expect(hits, isNotEmpty);
    for (final h in hits) {
      final hay = normalizeForSearch('${h.title} ${h.subtitle ?? ''}');
      expect(hay.contains('keyboard') || hay.contains('width'), isTrue);
    }
  });

  test('section names match too', () {
    final hits = searchSettings('apparence', sectionCount: all, tr: fr.translate);
    expect(hits.first.isSection, isTrue);
    expect(hits.first.section, 0);
  });

  test('admin-only sections stay hidden from a cashier', () {
    final cashierSections = kSettingsSectionKeys.indexOf('cashier_role_defaults');
    final hits = searchSettings('Z', sectionCount: cashierSections, tr: en.translate);
    expect(hits.every((h) => h.section < cashierSections), isTrue);
    expect(
        searchSettings('close the z automatically',
            sectionCount: cashierSections, tr: en.translate),
        isEmpty);
  });

  test('blank query and untranslated keys give nothing', () {
    expect(searchSettings('   ', sectionCount: all, tr: en.translate), isEmpty);
    expect(searchSettings('zzqqxx', sectionCount: all, tr: en.translate), isEmpty);
  });

  test('normalizes accents and Arabic marks', () {
    expect(normalizeForSearch('Clôture Échéance'), 'cloture echeance');
    expect(normalizeForSearch('إِغلاق'), 'اغلاق');
  });
}
