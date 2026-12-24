// Generates lib/presentation/settings/settings_search_index.dart: for every
// Settings section, the translation keys its page shows, so the search box can
// find a setting by its title or explanation, not only by section name.
//
//   dart run tool/gen_settings_search_index.dart
//
// test/settings_search_index_test.dart fails when the checked-in index no
// longer matches the settings source, so a new setting cannot be forgotten.
import 'dart:io';

const settingsPath = 'lib/presentation/settings/settings_screen.dart';
const indexPath = 'lib/presentation/settings/settings_search_index.dart';

/// Buttons, errors and confirmations: shown on the pages but not settings
/// anyone searches for, and they would match almost any query.
const _stopKeys = {
  'cancel', 'save', 'ok', 'yes', 'no', 'close', 'delete', 'remove', 'add',
  'edit', 'confirm', 'apply', 'reset', 'retry', 'error', 'loading', 'none',
  'enabled', 'disabled', 'on', 'off', 'back', 'next', 'done', 'copy',
  'settings', 'search',
};
const _stopSuffixes = [
  '_error', '_failed', '_success', '_saved', '_copied', '_toast', '_confirm',
];

void main() {
  final out = renderIndex(buildIndex(_read));
  File(indexPath).writeAsStringSync(out);
  stdout.writeln('wrote $indexPath');
}

String _read(String path) => File(path).readAsStringSync();

/// Section labels in nav order, and the keys of each section's page.
({List<String> sections, Map<int, List<String>> keys}) buildIndex(
    String Function(String path) read) {
  final src = read(settingsPath);

  final navBody = _memberBody(src, '_getNavItems')!;
  final sections = RegExp(r"label:\s*l10n\.translate\('([A-Za-z0-9_]+)'\)")
      .allMatches(navBody)
      .map((m) => m.group(1)!)
      .toList();

  final switchBody = _memberBody(src, '_buildContentForIndex')!;
  final keys = <int, List<String>>{};
  for (final m in RegExp(r'case\s+(\d+):\s*return\s+(?:const\s+)?(\w+)\s*\(')
      .allMatches(switchBody)) {
    final index = int.parse(m.group(1)!);
    final root = m.group(2)!;
    var file = src;
    if (!root.startsWith('_')) {
      // A section built by a public widget in its own file.
      final dir = Directory('lib/presentation/settings');
      final hit = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .map((f) => read(f.path.replaceAll('\\', '/')))
          .where((s) => s.contains('class $root '))
          .firstOrNull;
      if (hit == null) continue;
      file = hit;
    }
    final found = <String>{};
    _collect(file, root, found, <String>{});
    keys[index] = (found.where(_keep).toList()..sort());
  }
  return (sections: sections, keys: keys);
}

bool _keep(String k) =>
    !_stopKeys.contains(k) && !_stopSuffixes.any((s) => k.endsWith(s));

final _translate = RegExp(r'''translate\(\s*['"]([A-Za-z0-9_]+)['"]\s*\)''');
final _keyArg =
    RegExp(r"\b(?:title|subtitle|label|hint)Key\s*[:=]\s*'([a-z0-9_]+)'");
final _helperCall = RegExp(r'\b(_build[A-Za-z0-9]+)\s*\(');
final _privateClass = RegExp(r'\b(_[A-Z][A-Za-z0-9]*)\s*\(');

void _collect(String src, String name, Set<String> keys, Set<String> seen) {
  if (!seen.add(name)) return;
  if (name == '_buildNavItem' || name == '_buildContentForIndex') return;
  final body = name.startsWith('_build')
      ? _memberBody(src, name)
      : _classBody(src, name);
  if (body == null) return;
  keys.addAll(_translate.allMatches(body).map((m) => m.group(1)!));
  // Helpers that take the label as a key (`titleKey: 'logging_language'`,
  // or a default `String titleKey = 'language'`).
  keys.addAll(_keyArg.allMatches(body).map((m) => m.group(1)!));
  for (final m in _helperCall.allMatches(body)) {
    _collect(src, m.group(1)!, keys, seen);
  }
  for (final m in _privateClass.allMatches(body)) {
    _collect(src, m.group(1)!, keys, seen);
  }
  // A public section widget's State lives in the same file.
  if (!name.startsWith('_')) _collect(src, '_${name}State', keys, seen);
}

/// Body text of the member `name(...)` (block or arrow body).
String? _memberBody(String s, String name) {
  final m = RegExp(r'\b' + RegExp.escape(name) + r'\s*\(').firstMatch(
      s.substring(0).replaceAll('\r', ''));
  if (m == null) return null;
  final src = s.replaceAll('\r', '');
  // Skip call sites: take the first occurrence that is a declaration.
  for (final d in RegExp(r'(?:Widget|List<NavItem>|void|Future<void>)\s+' +
          RegExp.escape(name) +
          r'\s*\(')
      .allMatches(src)) {
    final open = d.end - 1;
    final close = _match(src, open);
    var i = close + 1;
    while (i < src.length && src[i].trim().isEmpty) {
      i++;
    }
    if (src.startsWith('=>', i)) {
      // Arrow body: up to the `;` at depth 0.
      var j = i + 2;
      var depth = 0;
      while (j < src.length) {
        final c = src[j];
        if (c == "'" || c == '"') {
          j = _skipString(src, j);
          continue;
        }
        if ('({['.contains(c)) depth++;
        if (')}]'.contains(c)) depth--;
        if (c == ';' && depth == 0) break;
        j++;
      }
      return src.substring(open, j); // parameters too: defaults hold keys
    }
    if (i < src.length && src[i] == '{') {
      return src.substring(open, _match(src, i) + 1);
    }
  }
  return null;
}

String? _classBody(String s, String name) {
  final src = s.replaceAll('\r', '');
  final m = RegExp(r'\bclass\s+' + RegExp.escape(name) + r'\b').firstMatch(src);
  if (m == null) return null;
  final open = src.indexOf('{', m.end);
  if (open < 0) return null;
  return src.substring(open, _match(src, open) + 1);
}

bool _isIdent(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

/// Index of the bracket closing the one at [open], skipping strings
/// (with `${}` interpolation) and comments.
int _match(String s, int open) {
  var depth = 0;
  var i = open;
  while (i < s.length) {
    final c = s[i];
    if (s.startsWith('//', i)) {
      final nl = s.indexOf('\n', i);
      if (nl < 0) return s.length - 1;
      i = nl;
      continue;
    }
    if (s.startsWith('/*', i)) {
      final e = s.indexOf('*/', i);
      if (e < 0) return s.length - 1;
      i = e + 2;
      continue;
    }
    if (c == "'" || c == '"') {
      i = _skipString(s, i);
      continue;
    }
    if ('({['.contains(c)) {
      depth++;
    } else if (')}]'.contains(c)) {
      depth--;
      if (depth == 0) return i;
    }
    i++;
  }
  return s.length - 1;
}

int _skipString(String s, int i) {
  final raw = i > 0 && s[i - 1] == 'r' && (i < 2 || !_isIdent(s[i - 2]));
  final q = s[i];
  final end = s.startsWith(q * 3, i) ? q * 3 : q;
  i += end.length;
  while (i < s.length) {
    if (!raw && s[i] == r'\') {
      i += 2;
      continue;
    }
    if (s.startsWith(end, i)) return i + end.length;
    if (!raw && s.startsWith(r'${', i)) {
      i = _match(s, i + 1) + 1;
      continue;
    }
    if (end.length == 1 && s[i] == '\n') return i; // unterminated: bail
    i++;
  }
  return i;
}

String renderIndex(({List<String> sections, Map<int, List<String>> keys}) idx) {
  final b = StringBuffer()
    ..writeln('// GENERATED by `dart run tool/gen_settings_search_index.dart`'
        ' — do not edit.')
    ..writeln('// test/settings_search_index_test.dart fails when it is out of'
        ' date.')
    ..writeln()
    ..writeln('/// Settings section labels, in the order of the side menu.')
    ..writeln('const List<String> kSettingsSectionKeys = [');
  for (final s in idx.sections) {
    b.writeln("  '$s',");
  }
  b
    ..writeln('];')
    ..writeln()
    ..writeln('/// Translation keys shown on each section page, by menu index.')
    ..writeln('const Map<int, List<String>> kSettingsSearchIndex = {');
  final order = idx.keys.keys.toList()..sort();
  for (final i in order) {
    b.writeln('  $i: [');
    for (final k in idx.keys[i]!) {
      b.writeln("    '$k',");
    }
    b.writeln('  ],');
  }
  b.writeln('};');
  return b.toString();
}
