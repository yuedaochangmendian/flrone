// The native route-object screen (t10): the Routing page reads one route
// object, edits its defaults with Prism forms and saves under the revision it
// loaded. The fake kernel is the action bus surface the screen really uses.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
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

  Future<void> mount(WidgetTester tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    stored = routeFixture();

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
    final box = BoxController(channel: channel, events: events.stream);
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

  testWidgets('the rule-set picker pins Save and commits a pick', (tester) async {
    await mount(tester);
    await openRouting(tester);
    await tester.ensureVisible(find.text('Add rule'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add rule'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Rule set'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rule set'));
    await tester.pumpAndSettle();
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
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Domain suffix'), findsOneWidget);
      expect(find.text('IP CIDR'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Network type'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('Network type'), findsOneWidget);
      expect(find.text('Apps'), findsOneWidget);
      // Advanced-only conditions are not in the first group.
      expect(find.text('Domain keyword'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
