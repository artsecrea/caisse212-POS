import 'settings_search_index.dart';

/// One search result: a setting (title + its explanation) or a whole section.
class SettingsSearchHit {
  final int section;
  final String title;
  final String? subtitle;
  final bool isSection;

  const SettingsSearchHit({
    required this.section,
    required this.title,
    this.subtitle,
    this.isSection = false,
  });
}

/// Keys that explain another key (`dark_mode_subtitle` explains `dark_mode`):
/// shown under it rather than as results of their own.
const _companionSuffixes = [
  '_subtitle', '_hint', '_desc', '_description', '_note', '_help',
];

const _folds = {
  'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a', 'ã': 'a',
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e',
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i',
  'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o',
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u',
  'ç': 'c', 'ñ': 'n', 'œ': 'oe', 'æ': 'ae',
  'أ': 'ا', 'إ': 'ا', 'آ': 'ا', 'ة': 'ه', 'ى': 'ي',
};
final _arabicMarks = RegExp('[\u064B-\u0652\u0640]');

/// Lower case, accents and Arabic vowel marks dropped, so "cloture" finds
/// "Clôture" and a till typed without accents still finds its setting.
String normalizeForSearch(String s) {
  final lower = s.toLowerCase().replaceAll(_arabicMarks, '');
  final b = StringBuffer();
  for (final ch in lower.split('')) {
    b.write(_folds[ch] ?? ch);
  }
  return b.toString();
}

final _placeholder = RegExp(r'\{\d+\}');

/// Settings matching [query] in the first [sectionCount] sections (the ones
/// this user may open). Every word of the query must appear in the setting's
/// title, its explanation or its key. [tr] translates a key and returns the
/// key itself when it has no translation.
List<SettingsSearchHit> searchSettings(
  String query, {
  required int sectionCount,
  required String Function(String key) tr,
  int limit = 80,
}) {
  final words = normalizeForSearch(query)
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return const [];
  bool matches(String hay) {
    final h = normalizeForSearch(hay);
    return words.every(h.contains);
  }

  String? text(String key) {
    final t = tr(key);
    if (t == key || t.trim().isEmpty) return null;
    return t.replaceAll(_placeholder, '…');
  }

  final hits = <SettingsSearchHit>[];
  for (var s = 0; s < sectionCount && s < kSettingsSectionKeys.length; s++) {
    final sectionLabel = text(kSettingsSectionKeys[s]) ?? kSettingsSectionKeys[s];
    if (matches(sectionLabel)) {
      hits.add(SettingsSearchHit(
          section: s, title: sectionLabel, isSection: true));
    }
    final keys = kSettingsSearchIndex[s] ?? const <String>[];
    final keySet = keys.toSet();
    final used = <String>{kSettingsSectionKeys[s]};
    final titled = <SettingsSearchHit>[];
    final explained = <SettingsSearchHit>[];
    for (final k in keys) {
      if (used.contains(k)) continue;
      if (_companionSuffixes.any(k.endsWith) &&
          _companionSuffixes.any((x) =>
              k.endsWith(x) && keySet.contains(k.substring(0, k.length - x.length)))) {
        continue; // shown under its title
      }
      final title = text(k);
      if (title == null) continue;
      final companionKey = _companionSuffixes
          .map((x) => '$k$x')
          .where(keySet.contains)
          .firstOrNull;
      final sub = companionKey == null ? null : text(companionKey);
      used
        ..add(k)
        ..addAll([?companionKey]);
      final hay = '$title ${sub ?? ''} ${k.replaceAll('_', ' ')}';
      if (!matches(hay)) continue;
      final hit = SettingsSearchHit(section: s, title: title, subtitle: sub);
      (matches(title) ? titled : explained).add(hit);
    }
    hits
      ..addAll(titled)
      ..addAll(explained);
    if (hits.length >= limit) break;
  }
  return hits.length > limit ? hits.sublist(0, limit) : hits;
}
