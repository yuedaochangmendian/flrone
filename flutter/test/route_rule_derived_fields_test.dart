import 'dart:async';

// The derived route fields are edited through the same Prism rows as the rest
// of a rule. These tests drive the real editor page and assert the JSON it
// hands back, so a control that looks right but writes the wrong key fails.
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
    case ActionMethod.saveGlobalRules:
    case ActionMethod.saveGlobalRulesPatch:
      return {'version': 1, 'etag': 'e' * 64, 'ids': const []};
    default:
      return null;
  }
}

void main() {
  late StreamController<dynamic> events;

  Future<void> mount(WidgetTester tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const channel = MethodChannel('test.route-derived-fields');
    events = StreamController<dynamic>.broadcast();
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

  Future<RouteRuleEditorResult?> openEditor(WidgetTester tester, Json initial) {
    final opened = openPage<RouteRuleEditorResult>(
      tester.element(find.byType(HomePage)),
      RouteRuleEditorPage(initial: initial),
    );
    return opened;
  }

  testWidgets('the sniff rule picker saves the kernel sniffer wire keys', (
    tester,
  ) async {
    await mount(tester);
    final opened = openEditor(
      tester,
      ruleFromWire(const <String, dynamic>{
        'id': 7,
        'action': 'sniff',
        'sniffers_json': ['http'],
        'future_field': 'keep',
      }),
    );
    await tester.pumpAndSettle();

    final sniffers = find.byKey(const Key('route-rule-sniffers'));
    expect(sniffers, findsOneWidget);
    await tester.tap(sniffers);
    await tester.pumpAndSettle();
    for (final value in ['http', 'tls', 'quic']) {
      expect(
        find.byKey(Key('route-rule-sniffer-$value')),
        findsOneWidget,
        reason: value,
      );
    }
    for (final value in ['tls', 'quic']) {
      final checkbox = tester.widget<Checkbox>(
        find.descendant(
          of: find.byKey(Key('route-rule-sniffer-$value')),
          matching: find.byType(Checkbox),
        ),
      );
      checkbox.onChanged!(true);
      await tester.pumpAndSettle();
    }
    await tester.tap(
      find.descendant(
        of: find.byType(Scaffold).last,
        matching: find.byTooltip('Save'),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(RouteRuleEditorPage),
        matching: find.byTooltip('Save'),
      ),
    );
    await tester.pumpAndSettle();
    final result = await opened;
    expect(result, isNotNull);
    expect(result!.deleted, isFalse);
    final wire = ruleToWire(result.rule!);
    expect(wire['sniffers_json'], ['http', 'tls', 'quic']);
    expect(wire['sniffer'], ['http', 'tls', 'quic']);
    expect(wire['future_field'], 'keep');
    expect(tester.takeException(), isNull);
  });

  testWidgets('route-options exposes TLS spoof and saves its method', (
    tester,
  ) async {
    await mount(tester);
    final opened = openEditor(
      tester,
      ruleFromWire(const <String, dynamic>{
        'id': 8,
        'action': 'route-options',
        'tls_spoof': '',
        'tls_spoof_method': '',
        'future_field': 42,
      }),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RouteRuleEditorPage), findsOneWidget);
    expect(find.text('Rule'), findsOneWidget);

    final list = find
        .descendant(
          of: find.byType(RouteRuleEditorPage),
          matching: find.byType(ListView),
        )
        .first;
    for (var i = 0; i < 6 && find.text('Advanced').evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(find.text('Advanced'), findsOneWidget);
    await tester.tap(find.text('Advanced'));
    await tester.pumpAndSettle();
    final toggleFinder = find.descendant(
      of: find.byKey(const Key('route-rule-tls-spoof')),
      matching: find.byType(Switch),
    );
    expect(tester.widget<Switch>(toggleFinder).value, isFalse);
    tester.widget<Switch>(toggleFinder).onChanged!(true);
    await tester.pumpAndSettle();

    final method = find.byKey(const Key('route-rule-tls-spoof-method'));
    for (var i = 0; i < 6 && method.evaluate().isEmpty; i++) {
      await tester.drag(list, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(method, findsOneWidget);
    for (var i = 0; i < 10 && tester.getCenter(method).dy > 700; i++) {
      await tester.drag(list, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(method);
    await tester.tap(method);
    await tester.pumpAndSettle();
    expect(find.text('wrong-sequence'), findsOneWidget);
    await tester.tap(find.text('wrong-sequence'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.descendant(
        of: find.byType(RouteRuleEditorPage),
        matching: find.byTooltip('Save'),
      ),
    );
    await tester.pumpAndSettle();
    final result = await opened;
    expect(result, isNotNull);
    expect(result!.deleted, isFalse);
    final wire = ruleToWire(result.rule!);
    expect(wire['tls_spoof'], 'tls');
    expect(wire['tls_spoof_method'], 'wrong-sequence');
    expect(wire['future_field'], 42);
    expect(tester.takeException(), isNull);
  });
}
