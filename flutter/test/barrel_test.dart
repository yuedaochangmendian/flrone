import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The barrels' contract lives in their source text, not their compiled
// symbols: a hide list that drifts still compiles, so the test reads
// widgets.dart, app_exports.dart and box_scaffold.dart directly and compares
// the lists themselves.
//
// The page-library split is pinned here too: widgets.dart must never export a
// pages/ library (page-to-page access is a direct page import), and
// app_exports.dart is the only barrel carrying them.

final _materialHide = RegExp(
  "(import|export) 'package:material_ui/material_ui.dart'\\s*hide([^;]*);",
);

final _pagesExport = RegExp("^export '(pages/[^']+)';", multiLine: true);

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

/// The page libraries [source] exports, in declaration order.
Set<String> _pagesExports(String source) =>
    _pagesExport.allMatches(source).map((match) => match.group(1)!).toSet();

/// The page libraries app_exports.dart owns. widgets.dart must export none of
/// them; this set grows only when a page library deliberately joins the
/// app-level barrel.
const _pageLibraries = {
  'pages/settings_pages.dart',
  'pages/routing_page.dart',
  'pages/route_profile_editor_page.dart',
  'pages/route_rule_editor_page.dart',
  'pages/route_texts.dart',
  'pages/auto_selector.dart',
  'pages/speed_test.dart',
  'pages/node_tuning.dart',
};

void main() {
  final widgets = File('lib/widgets.dart').readAsStringSync();
  final appExports = File('lib/app_exports.dart').readAsStringSync();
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

  test('widgets.dart exports no page library', () {
    expect(
      _pagesExports(widgets),
      isEmpty,
      reason: 'page-to-page access is a direct page import, never a barrel',
    );
  });

  test('app_exports.dart carries the page libraries', () {
    expect(_pagesExports(appExports), _pageLibraries);
  });

  test('app_exports.dart re-exports the shared surface', () {
    // The floor of the app-level barrel: the chrome and components pages
    // reach for alongside their direct page imports.
    for (final library in [
      'box_scaffold.dart',
      'box.dart',
      'l10n.dart',
      'components/option_sheet.dart',
      'components/settings_controls.dart',
      'ui/ui.dart',
      'ui/icons/icons.dart',
    ]) {
      expect(appExports, contains("export '$library';"));
    }
  });

  test('app_exports.dart hides the same Material names as widgets.dart', () {
    expect(
      _materialHideList(appExports, 'import'),
      _materialHideList(widgets, 'import'),
    );
    expect(
      _materialHideList(appExports, 'export'),
      _materialHideList(widgets, 'export'),
    );
  });
}
