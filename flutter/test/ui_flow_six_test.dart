import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';
import 'support/test_app.dart';

Object? routeFixtures(ActionMethod method, Object? data) {
  switch (method) {
    case ActionMethod.getGlobalRules:
      return {
        'rules': [
          {
            'id': 1,
            'name': 'Direct LAN',
            'type': 'custom',
            'disabled': false,
            'action': 'route',
            'outbound_id': -2,
          },
        ],
        'version': 1,
        'etag': 'e' * 64,
      };
    case ActionMethod.saveGlobalRulesPatch:
      return {'version': 2, 'etag': 'f' * 64, 'ids': const <int>[]};
    default:
      return null;
  }
}

Future<void> mountApp(WidgetTester tester) async {
  reportFlutterErrors();
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(420, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  const channel = MethodChannel('test.ui-flow-six');
  final events = StreamController<dynamic>.broadcast();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'ready') {
      return {
        'version': 'test',
        'coreVersion': 'test',
        'preferences': {'locale': 'en'},
        'dashboard': {'status': 'Stopped'},
      };
    }
    return null;
  });
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
  final box = BoxController(channel: channel, events: events.stream);
  box.debugAttach(FakeRouteKernel(routeFixtures), NoopKernelWorker());
  await tester.pumpWidget(BoxApp(controller: box));
  await tester.pumpAndSettle();
}

Future<void> openRuleEditor(WidgetTester tester) async {
  unawaited(
    openPage(tester.element(find.byType(HomePage)), const RoutingPage()),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Add rule'));
  await tester.pumpAndSettle();
  expect(find.byType(RouteRuleEditorPage), findsOneWidget);
}

void main() {
  testWidgets('the rule editor asks before discarding an unsaved change', (
    tester,
  ) async {
    await mountApp(tester);
    await openRuleEditor(tester);

    await tester.tap(find.text('Enabled'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(RouteRuleEditorPage),
        matching: find.byTooltip('Back'),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Discard changes?'),
      findsOneWidget,
      reason: 'leaving with an edit must ask before dropping it',
    );
    expect(find.byType(RouteRuleEditorPage), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteRuleEditorPage), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(RouteRuleEditorPage),
        matching: find.byTooltip('Back'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(RouteRuleEditorPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unchanged rule editor closes without a prompt', (
    tester,
  ) async {
    await mountApp(tester);
    await openRuleEditor(tester);

    await tester.tap(
      find.descendant(
        of: find.byType(RouteRuleEditorPage),
        matching: find.byTooltip('Back'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Discard changes?'), findsNothing);
    expect(find.byType(RouteRuleEditorPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a repeat buffered banner keeps the newest tap', (tester) async {
    late BannerHostState host;
    await tester.pumpWidget(
      TestApp(
        child: BannerHost(
          stacked: false,
          topInset: 0,
          child: Builder(
            builder: (context) {
              host = BannerHost.maybeOf(context)!;
              return const SizedBox.expand();
            },
          ),
        ),
      ),
    );

    var first = 0, second = 0;
    host.show('busy');
    await tester.pumpAndSettle();
    host.show('same', onTap: () => first++);
    host.show('same', onTap: () => second++);
    await tester.pumpAndSettle();

    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('same'), findsOneWidget);
    await tester.tap(find.text('same'));
    await tester.pumpAndSettle();
    expect(second, 1, reason: 'the newest action must survive the merge');
    expect(first, 0, reason: 'a superseded action must not run');
    expect(tester.takeException(), isNull);
  });
}
