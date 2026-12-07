import 'dart:async';
import 'dart:io';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

Object? routeFixtures(ActionMethod method, Object? data) {
  switch (method) {
    case ActionMethod.getGlobalRules:
      return {'rules': const <Object?>[], 'version': 0, 'etag': 'e' * 64};
    case ActionMethod.saveGlobalRulesPatch:
      return {'version': 1, 'etag': 'f' * 64, 'ids': const <int>[]};
    default:
      return null;
  }
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 60)),
    );
  }
  await tester.pump(const Duration(milliseconds: 250));
}

void main() {
  testWidgets('the rule-set picker asks before discarding a changed selection', (
    tester,
  ) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final root = Directory.systemTemp.createTempSync('ui_flow_six_picker');
    addTearDown(() => root.deleteSync(recursive: true));
    final database = Directory('${root.path}/databases')
      ..createSync(recursive: true);
    File('${root.path}/files/routeprofiles/srslist.h')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        [
          for (var index = 0; index < 60; index++)
            '{"set-${index.toString().padLeft(3, '0')}", "https://example.test/s$index.srs"}',
        ].join('\n'),
      );

    String? exposedPath;
    const channel = MethodChannel('test.ui-flow-six-picker');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready':
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
            'preferences': {'locale': 'en'},
          };
        case 'data.path':
          return exposedPath == null
              ? null
              : {'path': exposedPath, 'version': 18};
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final events = StreamController<dynamic>.broadcast();
    addTearDown(events.close);
    final box = BoxController(channel: channel, events: events.stream);
    box.debugAttach(FakeRouteKernel(routeFixtures), NoopKernelWorker());
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    exposedPath = '${database.path}/sager_net.db';

    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        RouteRuleEditorPage(
          initial: ruleFromWire(const {'action': 'route', 'outbound_id': -2}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rule set'));
    await settle(tester);

    await tester.tap(find.text('set-001'));
    await settle(tester);
    // The form sheet's barrier dismissal is the same path system back uses.
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();

    expect(
      find.text('Discard changes?'),
      findsOneWidget,
      reason: 'a changed multi-select must not be dropped silently',
    );
    expect(tester.takeException(), isNull);
  });
}
