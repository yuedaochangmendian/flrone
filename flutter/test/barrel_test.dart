import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The barrel's contract lives in its source text, not its compiled symbols: a
// hide list that drifts still compiles, so the test reads widgets.dart and
// box_scaffold.dart directly and compares the lists themselves.

final _materialHide = RegExp(
  "(import|export) 'package:material_ui/material_ui.dart'\\s*hide([^;]*);",
);

/// The names in the single `hide` clause of the [keyword] statement
/// (`import` or `export`) of Material's library in [source].
List<String> _materialHideList(String source, String keyword) {
  final statements = _materialHide
      .allMatches(source)
      .where((match) => match.group(1) == keyword)
      .toList();
  expect(statements, hasLength(1), reason: 'one $keyword of Material expected');
  return statements.single
      .group(2)!
      .split(',')
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .toList();
}

void main() {
  final widgets = File('lib/widgets.dart').readAsStringSync();
  final boxScaffold = File('lib/box_scaffold.dart').readAsStringSync();

  test('widgets.dart hides the same Material names on import and export', () {
    final importHide = _materialHideList(widgets, 'import');
    final exportHide = _materialHideList(widgets, 'export');
    expect(importHide, isNotEmpty);
    // Same names in the same order, and none repeated within one list.
    expect(importHide, exportHide);
    expect(importHide.toSet(), hasLength(importHide.length));
  });

  test('widgets.dart re-exports box_scaffold.dart', () {
    expect(widgets, contains("export 'box_scaffold.dart';"));
  });

  test('box_scaffold.dart hides the same Material names as the barrel', () {
    // The moved chrome compiles against prism's names only because its own
    // import hides Material's; the third copy must not drift either.
    expect(
      _materialHideList(boxScaffold, 'import'),
      _materialHideList(widgets, 'import'),
    );
  });
}
