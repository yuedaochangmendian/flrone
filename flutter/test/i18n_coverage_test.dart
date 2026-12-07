// The i18n coverage gate: every UI string the Dart code passes through tr() must have a zh entry
// (the en key IS the source text). Dynamic keys (form labels, section titles) are checked through
// their literal declarations. Runs in CI through the flutter-tests job.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/dart_source.dart';

/// Every string literal that is a whole `tr()` argument or a whole branch of
/// one: `tr('x')`, `tr(cond ? 'A' : 'B')`, `tr(table[key] ?? 'C')`.
///
/// F-UI-06: the gate used to match only `tr('literal')`, so every key chosen by
/// a ternary or a lookup table — the route rule editor's action/strategy rows —
/// was invisible to it. A branch that is not a bare literal (`tr(labels[key])`,
/// `tr(prefix + 'x')`) is skipped: its text is not a key. Adjacent literals are
/// joined, because that is how Dart spells one long key (`'Empty ' 'state'`).
Set<String> trLiterals(String source) {
  final literal = RegExp(
    r'''\btr\(\s*((?:[^()'"]|'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*")*)\)''',
  );
  final keys = <String>{};
  for (final match in literal.allMatches(source)) {
    final argument = match.group(1)!;
    final branches = <(StringBuffer, bool)>[(StringBuffer(), false)];
    var depth = 0;
    var i = 0;
    while (i < argument.length) {
      final ch = argument[i];
      final (text, other) = branches.last;
      if (ch == '[') {
        depth++;
      } else if (ch == ']') {
        depth = depth > 0 ? depth - 1 : 0;
      }
      final splits =
          depth == 0 && (ch == '?' || ch == ':' || ch == '|' || ch == '&');
      if (splits) {
        branches.add((StringBuffer(), false));
      } else if (depth > 0) {
        branches.last = (text..write('_'), true);
      } else if (ch == "'" || ch == '"') {
        var j = i + 1;
        while (j < argument.length) {
          if (argument[j] == r'\') {
            j += 2;
            continue;
          }
          if (argument[j] == ch) break;
          j++;
        }
        branches.last = (text..write(argument.substring(i + 1, j)), other);
        i = j;
      } else if (ch.trim().isNotEmpty) {
        branches.last = (text..write(ch), true);
      }
      i++;
    }
    for (final (text, other) in branches) {
      final key = text.toString().trim();
      if (!other && key.isNotEmpty) keys.add(key);
    }
  }
  return keys;
}

/// The literal a widget translates for its caller.
///
/// [trLiterals] only sees text written inside tr(...). A SettingText row
/// translates its own first argument and a BoxPage translates its title, so
/// those keys live at the call site, where this gate never looked: 'Inbound
/// JSON', 'Use the DNS object' and 'DNS object' sat in settings_pages.dart
/// without a zh entry and rendered as English on a Chinese settings page.
Set<String> indirectTrLiterals(String source) {
  final code = withoutComments(source);
  final keys = <String>{};
  final literal = r"'((?:[^'\\]|\\.)*)'";

  // SettingToggle/SettingText/SettingJson/...: (label, setting, hint: ...).
  for (final match in RegExp(r'\bSetting[A-Z]\w*\(').allMatches(code)) {
    final call = callBody(code, match.end);
    final label = RegExp('^\\s*$literal').firstMatch(call);
    if (label != null) keys.add(label.group(1)!);
    for (final hint in RegExp('hint:\\s*$literal').allMatches(call)) {
      keys.add(hint.group(1)!);
    }
  }

  // BoxPage(title: 'Details'): box_scaffold.dart translates the title too.
  for (final match in RegExp(r'\bBoxPage\(').allMatches(code)) {
    final call = callBody(code, match.end);
    for (final title in RegExp('title:\\s*$literal').allMatches(call)) {
      keys.add(title.group(1)!);
    }
  }
  return keys;
}

String zhRegion() {
  final zh = File('lib/l10n.dart').readAsStringSync();
  final mapStart = zh.indexOf('const _zh = <String, String>{');
  final mapEnd = zh.indexOf('};', mapStart);
  return zh.substring(mapStart, mapEnd);
}

Set<String> zhKeys() => {
  ...RegExp(r"'((?:[^'\\]|\\.)*)':")
      .allMatches(zhRegion())
      .map((m) => m.group(1)!),
  ...RegExp(r'"((?:[^"\\]|\\.)*)":')
      .allMatches(zhRegion())
      .map((m) => m.group(1)!),
};

void main() {
  test('every tr key has a zh translation', () {
    final keys = zhKeys();

    final missing = <String, List<String>>{};
    final lib = Directory('lib');
    for (final file in lib.listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') ||
          file.path.replaceAll('\\', '/').contains('/generated/')) {
        continue;
      }
      final source = file.readAsStringSync();
      final used = trLiterals(source)
        ..addAll(indirectTrLiterals(source));

      // The form labels and section titles the schema pages pass dynamically.
      if (file.path.endsWith('protocol_form_page.dart')) {
        used.addAll(
          RegExp(r"_Field\('[^']+', '([^']+)'")
              .allMatches(source)
              .map((m) => m.group(1)!),
        );
        used.addAll(
          RegExp(r"_Section\('([^']+)'")
              .allMatches(source)
              .map((m) => m.group(1)!),
        );
        // The field hints are rendered through tr(field.hint!) at the widget,
        // so their declarations are the only place the literal appears.
        used.addAll(
          RegExp(r"hint:\s*'([^']+)'")
              .allMatches(source)
              .map((m) => m.group(1)!),
        );
      }

      // The route rule enum labels: wire values the editor passes to tr().
      if (file.path.endsWith('route_texts.dart')) {
        used.addAll(
          RegExp(r"\(value:\s*'(?:[^'\\]|\\.)*',\s*label:\s*'([^']*)'\)")
              .allMatches(source)
              .map((m) => m.group(1)!)
              .where((label) => label.isNotEmpty),
        );
      }

      for (final key in used) {
        if (!keys.contains(key)) {
          missing.putIfAbsent(key, () => []).add(file.path);
        }
      }
    }

    expect(
      missing,
      isEmpty,
      reason:
          'keys without zh entries:\n${[for (final entry in missing.entries) '${entry.key}  (${entry.value.join(', ')})'].join('\n')}',
    );
  });

  test('no unused zh keys remain in the dictionary', () {
    final keys = zhKeys();

    // Everything outside the dictionary counts as a use: direct tr() literals,
    // the _t() getters at the tail of l10n.dart, dynamic-key tables such as
    // _descriptions, and even comments that pin a key for a host-supplied label.
    // A key whose literal appears nowhere else can never be passed to tr().
    final zh = File('lib/l10n.dart').readAsStringSync();
    final mapStart = zh.indexOf('const _zh = <String, String>{');
    final mapEnd = zh.indexOf('};', mapStart);
    final corpus = StringBuffer()..write(zh.substring(0, mapStart));
    corpus.write(zh.substring(mapEnd));
    final lib = Directory('lib');
    for (final file in lib.listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') ||
          file.path.replaceAll('\\', '/').endsWith('lib/l10n.dart') ||
          file.path.replaceAll('\\', '/').contains('/generated/')) {
        continue;
      }
      corpus.write(file.readAsStringSync());
    }
    final text = corpus.toString();
    final unused = keys.where((key) => !text.contains(key)).toList()..sort();

    expect(
      unused,
      isEmpty,
      reason:
          'zh keys with no literal outside the dictionary:\n${unused.join('\n')}',
    );
  });
}
