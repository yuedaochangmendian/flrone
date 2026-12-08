// The Routing main screen mirrors Throne's RouteFragment: a list of routing
// tables with the active one marked, not one table's rules. The rule editor is a
// page of its own, reached from the list.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

void main() {
  late StreamController<dynamic> events;
  late List<Map<String, dynamic>> profiles;
  late int current;
  late List<Object?> savedSettings;

  Object? handler(ActionMethod method, Object? data) {
    switch (method) {
      case ActionMethod.getRouteProfiles:
        return <String, dynamic>{
          'profiles': profiles,
          'current': current,
          'version': 3,
        };
      case ActionMethod.saveRouteProfile:
        final payload = data is Map ? data : const <String, dynamic>{};
        final id = (payload['id'] as num?)?.toInt() ?? 0;
        if (id == 0) {
          profiles = [
            ...profiles,
            {
              'id': profiles.length + 1,
              'name': payload['name'],
              'rules': 0,
              'ruleSets': 0,
            },
          ];
        }
        return <String, dynamic>{'id': id, 'version': 4};
      case ActionMethod.deleteRouteProfile:
        final payload = data is Map ? data : const <String, dynamic>{};
        final id = (payload['id'] as num?)?.toInt() ?? 0;
        profiles = [
          for (final p in profiles)
            if (p['id'] != id) p,
        ];
        return <String, dynamic>{'version': 5};
      default:
        return null;
    }
  }

  Future<void> mount(WidgetTester tester, {bool single = false}) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    profiles = [
      {'id': 1, 'name': 'Home', 'rules': 12, 'ruleSets': 4},
      {'id': 2, 'name': 'Away', 'rules': 3, 'ruleSets': 1},
    ];
    if (single) profiles = [profiles.first];
    current = 1;
    savedSettings = [];
    events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.routing-list');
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
      if (call.method == 'settings.set') {
        savedSettings.add(call.arguments);
        return <String, dynamic>{};
      }
      return null;
    });
    final box = BoxController(channel: channel, events: events.stream);
    box.debugAttach(FakeRouteKernel(handler), NoopKernelWorker());
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const RoutingPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the main screen lists the tables with their summaries', (
    tester,
  ) async {
    await mount(tester);
    expect(find.byType(RoutingPage), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Away'), findsOneWidget);
    expect(find.text('12 rules · 4 rule sets'), findsOneWidget);
    // The rule editor is not the main screen any more.
    expect(find.text('Final outbound'), findsNothing);
    expect(find.text('Edit rules'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping another table makes it current', (tester) async {
    await mount(tester);
    await tester.tap(find.text('Away'));
    await tester.pumpAndSettle();
    expect(savedSettings, isNotEmpty);
    final last = savedSettings.last as Map;
    expect(last['key'], 'currentRouteId');
    expect(last['value'], 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the last table refuses deletion', (tester) async {
    await mount(tester, single: true);
    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(
      find.text('The last routing table cannot be deleted'),
      findsOneWidget,
    );
    expect(profiles.length, 1);
    expect(tester.takeException(), isNull);
  });
}
