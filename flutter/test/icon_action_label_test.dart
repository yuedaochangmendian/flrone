// Every icon-only action needs a name. An IconButton whose child is a bare
// glyph is announced by a screen reader as just "button"; the configuration
// editor's find bar shipped exactly that ("next match"). Material turns a
// tooltip into the button's semantics label, so one of the two must be there.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/dart_source.dart';

void main() {
  test('every icon action carries a tooltip or a semantics label', () {
    final nameless = <String>[];
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      final path = file.path.replaceAll('\\', '/');
      if (!path.endsWith('.dart') || path.contains('/generated/')) continue;
      final code = withoutComments(file.readAsStringSync());
      for (final match in RegExp(r'\bIconButton(\.\w+)?\(').allMatches(code)) {
        final call = callBody(code, match.end);
        // The constructor declarations in ui/common_button.dart take the
        // tooltip as a field; a call site passes it (or does not).
        if (!call.contains('onPressed:')) continue;
        if (call.contains('tooltip:') || call.contains('Semantics(')) {
          continue;
        }
        nameless.add('$path:${lineOf(code, match.start)}');
      }
    }

    expect(
      nameless,
      isEmpty,
      reason: 'icon-only actions with no name:\n${nameless.join('\n')}',
    );
  });
}
