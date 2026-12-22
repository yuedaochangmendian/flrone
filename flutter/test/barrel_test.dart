import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Prism owns the UI barrel. The app barrels must not import or re-export the
// Material compatibility library; Prism itself exports the Flutter framework.
// The page-library split is pinned here too: widgets.dart must never export a
// pages/ library, and app_exports.dart is the only barrel carrying them.

final _pagesExport = RegExp("^export '(pages/[^']+)';", multiLine: true);

/// The page libraries [source] exports, in declaration order.
Set<String> _pagesExports(String source) =>
    _pagesExport.allMatches(source).map((match) => match.group(1)!).toSet();

/// Every page library app_exports.dart owns. widgets.dart must export none of
/// them; this set grows only when a page library deliberately joins the
/// app-level barrel.
const _pageLibraries = {
  'pages/core_page.dart',
  'pages/dns_page.dart',
  'pages/inbound_page.dart',
  'pages/notification_page.dart',
  'pages/presets_page.dart',
  'pages/routing_page.dart',
  'pages/route_object_page.dart',
  'pages/speed_test_page.dart',
  'pages/subscription_page.dart',
  'pages/node_tuning_page.dart',
  'pages/tun_page.dart',
};

final _materialUi = RegExp(r"package:material_ui/material_ui\.dart");

/// Direct Material/Cupertino library imports are the other way the barrel can
/// regress: a page can bypass Prism without touching the barrel at all. The
/// only frozen exception is the FlClash parity oracle under test/support, which
/// deliberately renders with Material to keep the pixel A/B honest; it is not
/// under lib/ and is not scanned here.
final _directFrameworkUi = RegExp(
  r"""import\s+['"]package:flutter/(?:material|cupertino)\.dart['"]""",
);

late String widgets;
late String appExports;
late String boxScaffold;
late String prismUi;

void main() {
  // Read the barrels inside the test lifecycle, not at collection time: a wrong
  // working directory then fails a named test instead of crashing discovery.
  setUpAll(() {
    expect(
      Directory('lib').existsSync(),
      isTrue,
      reason: 'the suite must run from the flutter module root',
    );
    widgets = File('lib/widgets.dart').readAsStringSync();
    appExports = File('lib/app_exports.dart').readAsStringSync();
    boxScaffold = File('lib/box_scaffold.dart').readAsStringSync();
    // The Prism barrel every app library imports: the kit's own
    // prism_ui.dart names Prism's libraries only, and this one adds the
    // framework export, as FlClash's does.
    prismUi = File('lib/ui/ui.dart').readAsStringSync();
  });

  test('app barrels never import or export Material UI', () {
    for (final entry in {
      'widgets.dart': widgets,
      'app_exports.dart': appExports,
      'box_scaffold.dart': boxScaffold,
    }.entries) {
      expect(
        _materialUi.hasMatch(entry.value),
        isFalse,
        reason: '${entry.key} must not reference material_ui',
      );
    }
  });

  test('Prism owns the single Flutter widgets export', () {
    expect(prismUi, contains("export 'package:flutter/widgets.dart';"));
  });

  test('widgets.dart re-exports box_scaffold.dart', () {
    expect(widgets, contains("export 'box_scaffold.dart';"));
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

  test('lib never imports Material, Cupertino or material_ui directly', () {
    final offenders = <String>[];
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      if (_directFrameworkUi.hasMatch(source) || _materialUi.hasMatch(source)) {
        offenders.add(entity.path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'Prism is the only UI source; Material/Cupertino imports are only '
          'allowed in the frozen FlClash parity oracle under test/support.',
    );
  });
}
