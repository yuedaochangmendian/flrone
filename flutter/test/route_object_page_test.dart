// The native route-object screen (t10): the Routing page reads one route
// object, edits its defaults with Prism forms and saves under the revision it
// loaded. The fake kernel is the action bus surface the screen really uses.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/data/rule_set_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

Map<String, dynamic> routeFixture() => <String, dynamic>{
  'rule_set': <Object?>[
    <String, dynamic>{
      'type': 'remote',
      'tag': 'geoip-cn',
      'format': 'binary',
      'url': 'https://example.test/geoip-cn.srs',
    },
  ],
  'rules': <Object?>[
    <String, dynamic>{
      'action': 'route',
      'outbound': 'proxy',
      'domain_suffix': <String>['example.test'],
    },
  ],
  'final': 'proxy',
  'default_domain_resolver': <String, dynamic>{'server': 'dns-direct'},
};

// Exercise the real srslist.h parser with a controllable read, without platform file IO.
class _RouteBox extends BoxController {
  _RouteBox({
    required super.channel,
    required super.events,
    required this.source,
  });

  final RuleSetCatalogSource source;

  @override
  RuleSetCatalogSource get ruleSets => source;
}

/// The same route object with [providers] declared rule sets.
Map<String, dynamic> largeRouteFixture(int providers) => <String, dynamic>{
  'rule_set': <Object?>[
    for (var index = 0; index < providers; index++)
      <String, dynamic>{
        'type': 'remote',
        'tag': 'rule-${index.toString().padLeft(3, '0')}',
        'format': 'binary',
        'url': 'https://example.test/rule-$index.srs',
      },
  ],
  'rules': <Object?>[
    <String, dynamic>{
      'action': 'route',
      'outbound': 'proxy',
      'domain_suffix': <String>['example.test'],
    },
  ],
  'final': 'proxy',
  'default_domain_resolver': <String, dynamic>{'server': 'dns-direct'},
};

void main() {
  late StreamController<dynamic> events;
  late Map<String, dynamic> stored;
  late Map<String, dynamic> saved;
  late int savedBaseVersion;

  Object? routeFixtures(ActionMethod method, Object? data) {
    switch (method) {
      case ActionMethod.getRouteObject:
        return <String, dynamic>{
          'route': stored,
          'version': 1,
          'etag': 'e' * 64,
        };
      case ActionMethod.saveRouteObject:
        final payload = data is Map ? data : const <String, dynamic>{};
        saved = Json.from((payload['route'] as Map).cast<String, dynamic>());
        savedBaseVersion = (payload['baseVersion'] as num?)?.toInt() ?? -1;
        return <String, dynamic>{
          'route': saved,
          'version': 2,
          'etag': 'f' * 64,
        };
      case ActionMethod.groupNodes:
        return <Object?>[
          <String, dynamic>{'id': 7, 'tag': 'Node Seven', 'isSelector': false},
          <String, dynamic>{'id': 3, 'tag': 'Selector', 'isSelector': true},
        ];
      default:
        return null;
    }
  }

  Future<void> mount(
    WidgetTester tester, {
    Map<String, dynamic>? route,
    RuleSetTextReader? readCatalog,
  }) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    stored = route ?? routeFixture();

    const channel = MethodChannel('test.route-object-page');
    events = StreamController<dynamic>.broadcast();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return <String, dynamic>{
          'version': 'test',
          'coreVersion': 'test',
          'preferences': <String, dynamic>{'locale': 'en'},
          'dashboard': <String, dynamic>{'status': 'Stopped'},
        };
      }
      return null;
    });
    final box = _RouteBox(
      channel: channel,
      events: events.stream,
      source: RuleSetCatalogSource(readText: readCatalog ?? () async => null),
    );
    box.debugAttach(FakeRouteKernel(routeFixtures), NoopKernelWorker());
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  Future<void> openRouting(WidgetTester tester) async {
    unawaited(
      // RoutingPage is now Throne's table list; the rule editor is its own page.
      openPage(tester.element(find.byType(HomePage)), const RouteObjectPage()),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RouteObjectPage), findsOneWidget);
  }

  // The routing table can still be mounted behind the form's sheet.
  Finder ruleScroller() => find
      .descendant(
        of: find.byType(RouteRulePage),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> openRuleSetPicker(
    WidgetTester tester, {
    String row = 'Add rule',
  }) async {
    await tester.ensureVisible(find.text(row));
    await tester.pumpAndSettle();
    await tester.tap(find.text(row));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Rule set'),
      240,
      scrollable: ruleScroller(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rule set'));
    await tester.pumpAndSettle();
  }

  testWidgets('the route object renders its defaults and rules', (
    tester,
  ) async {
    await mount(tester);
    await openRouting(tester);
    expect(find.text('Final outbound'), findsOneWidget);
    expect(find.text('example.test'), findsOneWidget);
    // Rule sets are picked per rule now; the page no longer carries their
    // editor section.
    expect(find.text('Rule sets'), findsNothing);
    expect(find.text('Add rule set'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changing the final outbound saves under the loaded revision', (
    tester,
  ) async {
    await mount(tester);
    await openRouting(tester);
    await tester.tap(find.text('Final outbound'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(savedBaseVersion, 1);
    expect(saved['final'], 'direct');
    expect(tester.takeException(), isNull);
  });

  testWidgets('adding a rule opens the native rule form', (tester) async {
    await mount(tester);
    await openRouting(tester);
    await tester.ensureVisible(find.text('Add rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add rule'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteRulePage), findsOneWidget);
    expect(find.text('Outbound'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the rule-set picker pins Save and commits a pick', (
    tester,
  ) async {
    await mount(tester);
    await openRouting(tester);
    await openRuleSetPicker(tester);
    // The catalog row from the route document is offered.
    expect(find.text('geoip-cn'), findsOneWidget);
    // Nothing picked yet: the pinned action is absent. Picking one shows it
    // without scrolling to the end of a 2000-row catalog.
    expect(find.text('Save'), findsNothing);
    await tester.tap(find.text('geoip-cn'));
    await tester.pumpAndSettle();
    expect(find.text('Save'), findsOneWidget);
    // Save shares the selection header's row: the count on the left, the
    // commit on the right, one line.
    final headerY = tester.getCenter(find.text('Selected · 1')).dy;
    final saveY = tester.getCenter(find.text('Save')).dy;
    expect(
      saveY - headerY,
      closeTo(0, 6),
      reason: 'Save and the selection indicator must sit on the same row',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    // Back on the form, the row summary carries the pick.
    expect(find.text('geoip-cn'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the rule form follows Throne\'s match group and names the rule',
    (tester) async {
      await mount(tester);
      await openRouting(tester);
      await tester.ensureVisible(find.text('Add rule'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add rule'));
      await tester.pumpAndSettle();
      // The name was read by the list and the builder but had no row, and the
      // save sanitizer stripped it, so every edited rule lost its label.
      expect(find.text('Name'), findsOneWidget);
      // Throne's match group is these, with the rest under Advanced. The group
      // sits below the action rows, so scroll to it first.
      await tester.scrollUntilVisible(
        find.text('Domain suffix'),
        240,
        scrollable: ruleScroller(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Domain suffix'), findsOneWidget);
      expect(find.text('IP CIDR'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Network type'),
        240,
        scrollable: ruleScroller(),
      );
      await tester.pumpAndSettle();
      expect(find.text('Network type'), findsOneWidget);
      expect(find.text('Apps'), findsOneWidget);
      // Advanced-only conditions are not in the first group.
      expect(find.text('Domain keyword'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the picker keeps Selected and Save on screen while the catalog scrolls',
    (tester) async {
      await mount(tester, route: largeRouteFixture(60));
      await openRouting(tester);
      await openRuleSetPicker(tester);

      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.text('Selected · 0'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      expect(find.text('rule-000'), findsOneWidget);

      // A long drag first expands the sheet to its tallest detent and then
      // scrolls the catalog; the first row leaves the viewport.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1200));
      await tester.pumpAndSettle();

      expect(find.text('rule-000'), findsNothing);
      // The selection row is pinned under the search, not the first sliver: it
      // is still on screen after the catalog moved.
      expect(find.text('Selected · 0'), findsOneWidget);
      expect(find.text('Save'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'revealing Save does not move the list, and the row stays pinned',
    (tester) async {
      await mount(tester, route: largeRouteFixture(60));
      await openRouting(tester);
      await openRuleSetPicker(tester);

      final headerY = tester.getCenter(find.text('Selected · 0')).dy;
      final firstRowY = tester.getTopLeft(find.text('rule-000')).dy;
      expect(find.text('Save'), findsNothing);

      await tester.tap(find.text('rule-000'));
      await tester.pumpAndSettle();

      expect(find.text('Selected · 1'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      // Save occupies a slot the header already reserved, so neither the
      // header nor the rows below it shift when it appears.
      expect(
        tester.getCenter(find.text('Selected · 1')).dy,
        closeTo(headerY, 0.5),
        reason: 'the selection row must keep its height when Save appears',
      );
      expect(
        tester.getTopLeft(find.text('rule-000')).dy,
        closeTo(firstRowY, 0.5),
        reason: 'Save appearing must not move the catalog rows',
      );

      // Both stay fixed while the catalog scrolls.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(find.text('Selected · 1'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the picker filters a long catalog and saves the pick', (
    tester,
  ) async {
    await mount(tester, route: largeRouteFixture(60));
    await openRouting(tester);
    await openRuleSetPicker(tester);

    await tester.enterText(find.byType(SearchField), 'rule-05');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();

    // The query narrows the rows; the pinned count and its row survive it.
    expect(find.text('rule-050'), findsOneWidget);
    expect(find.text('rule-000'), findsNothing);
    expect(find.text('Selected · 0'), findsOneWidget);

    await tester.tap(find.text('rule-050'));
    await tester.pumpAndSettle();
    expect(find.text('Selected · 1'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // Back on the rule form, its Rule set row carries the pick.
    expect(find.byType(RouteRulePage), findsOneWidget);
    expect(find.text('rule-050'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a retired tag is visible and can be removed', (tester) async {
    final route = routeFixture();
    (route['rules'] as List).first['rule_set'] = ['retired-tag'];
    await mount(tester, route: route);
    await openRouting(tester);
    await openRuleSetPicker(tester, row: 'example.test');
    expect(find.text('Not in the list'), findsOneWidget);
    expect(
      find.text('No provider with this tag is configured'),
      findsOneWidget,
    );
    await tester.tap(find.text('retired-tag').last);
    await tester.pumpAndSettle();
    expect(find.text('Selected · 0'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('retired-tag'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late catalog merges into the open picker immediately', (
    tester,
  ) async {
    final catalog = Completer<String?>();
    var reads = 0;
    await mount(
      tester,
      readCatalog: () {
        reads++;
        return catalog.future;
      },
    );
    await openRouting(tester);
    await openRuleSetPicker(tester);

    // The picker opens at once: no wait for the catalog reader.
    expect(find.byType(SearchField), findsOneWidget);
    expect(find.text('Selected · 0'), findsOneWidget);
    expect(find.text('late-cn'), findsNothing);

    await tester.tap(find.text('geoip-cn'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(SearchField), 'LATE');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    expect(find.text('Loading'), findsOneWidget);

    catalog.complete('''
      {"late-cn", "https://example.test/cn.srs"}
      {"late-ip", "https://example.test/ip.srs"}
      {"other", "https://example.test/other.srs"}
    ''');
    await tester.pumpAndSettle();
    expect(find.text('late-cn'), findsOneWidget);
    expect(find.text('late-ip'), findsOneWidget);
    expect(find.text('other'), findsNothing);
    expect(find.text('Selected · 1'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);

    await tester.tap(find.text('late-cn'));
    await tester.pumpAndSettle();
    expect(find.text('Selected · 2'), findsOneWidget);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    // Commit the form, then the table. Go, not the picker, derives the missing provider.
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteRulePage), findsNothing);
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(savedBaseVersion, 1);
    expect((saved['rules'] as List).last['rule_set'], ['geoip-cn', 'late-cn']);
    expect(saved['rule_set'], routeFixture()['rule_set']);
    expect(reads, 1);
    expect(tester.takeException(), isNull);
  });
}
