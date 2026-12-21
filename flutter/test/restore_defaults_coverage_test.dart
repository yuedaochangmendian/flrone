// A page's "Restore defaults" must name every setting its rows render. A row the
// key list omits keeps its value through a restore, which reads as the button
// being broken: the TUN page shipped that way (the two TUN address rows came
// back without their keys), and so did Core's log level and the three TLS spoof
// rows that replaced the removed TLS tricks switch.
//
// The inverse is just as wrong: a key whose row is gone restores nothing and
// silently widens the reset's blast radius. The TLS tricks key outlived its row
// after the pinned kernel dropped the field.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/dart_source.dart';

/// The setting rows' constructors; the key is the second string literal.
final _row = RegExp(
  r"\bSetting(?:Number|Toggle|Text|Lines|Select|DnsServer|Choice|Color|Int|String|Bool)"
  r"(?:<[^>]*>)?"
  r"\(\s*(?:\n\s*)?(?:context\.tr\()?[^,)]*?,\s*'([^']+)'",
);

final _reset = RegExp(
  r'restoreDefaultsAction\(\s*context\s*,\s*const\s*\[(.*?)\]\s*\)',
  dotAll: true,
);

final _key = RegExp(r"'([^']+)'");

final _classStart = RegExp(r'^class (\w+) extends', multiLine: true);

void main() {
  test('every restore-defaults list covers exactly its page\'s rows', () {
    final problems = <String>[];
    var checked = 0;

    for (final file in Directory('lib/pages').listSync().whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final code = withoutComments(file.readAsStringSync());
      final resets = _reset.allMatches(code).toList();
      if (resets.isEmpty) continue;

      // A class owns the reset declared inside it; its rows are the ones
      // declared between that class's start and the next class's.
      final starts =
          _classStart
              .allMatches(code)
              .map((m) => (m.start, m.group(1) ?? '?'))
              .toList()
            ..add((code.length, '<end>'));

      for (final reset in resets) {
        checked++;
        final owner = starts.lastWhere(
          (entry) => entry.$1 <= reset.start,
          orElse: () => (0, '<top>'),
        );
        final nextStart = starts
            .firstWhere(
              (entry) => entry.$1 > reset.start,
              orElse: () => (code.length, '<end>'),
            )
            .$1;
        final body = code.substring(owner.$1, nextStart);

        final resetKeys = _key
            .allMatches(reset.group(1)!)
            .map((m) => m.group(1)!)
            .toSet();
        final rowKeys = _row.allMatches(body).map((m) => m.group(1)!).toSet();

        final missing = rowKeys.difference(resetKeys).toList()..sort();
        final stale = resetKeys.difference(rowKeys).toList()..sort();
        final path = file.path.replaceAll('\\', '/');
        if (missing.isNotEmpty) {
          problems.add(
            '$path ${owner.$2}: rows a restore leaves untouched: $missing',
          );
        }
        if (stale.isNotEmpty) {
          problems.add('$path ${owner.$2}: reset keys with no row: $stale');
        }
      }
    }

    expect(
      checked,
      greaterThan(0),
      reason: 'no restore-defaults list was read',
    );
    expect(problems, isEmpty, reason: problems.join('\n'));
  });
}
