import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

/// Holds the patch write so a row can be selected while it still lacks an id.
class _GatedRouteKernel extends FakeRouteKernel {
  _GatedRouteKernel(super.handler);

  final gate = Completer<void>();
  var gating = false;

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (gating && method == ActionMethod.saveGlobalRulesPatch) await gate.future;
    return super.invoke<T>(method, data: data, timeout: timeout);
  }
}

void main() {
  testWidgets('a circled new rule stays circled after its id is assigned', (tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(420, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final rules = <Map<String, Object?>>[
      {'id': 1, 'name': 'Default', 'type': 'custom', 'action': 'route', 'outbound_id': -2},
    ];
    Object? fixtures(ActionMethod method, Object? data) {
      switch (method) {
        case ActionMethod.getGlobalRules:
          return {'rules': rules, 'version': 1, 'etag': 'e' * 64};
        case ActionMethod.saveGlobalRulesPatch:
          return {'version': 2, 'etag': 'f' * 64, 'ids': [7, 8, 9], 'added': 1, 'updated': 0, 'deleted': 0};
        default:
          return null;
      }
    }

    const channel = MethodChannel('test.rule-selection');
    final events = StreamController<dynamic>.broadcast();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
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

    final kernel = _GatedRouteKernel(fixtures);
    final box = BoxController(channel: channel, events: events.stream);
    box.debugAttach(kernel, NoopKernelWorker());
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    unawaited(openPage(tester.element(find.byType(HomePage)), const RoutingPage()));
    await tester.pumpAndSettle();
    expect(find.byType(GlobalRulesPage), findsOneWidget);

    kernel.gating = true;
    await tester.tap(find.byTooltip('Preset rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private/CN split'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add').last);
    await tester.pump();

    // The added rows still have no id: the patch write is held by the gate.
    final checkboxes = find.byType(Checkbox);
    expect(checkboxes, findsWidgets);
    tester.widget<Checkbox>(checkboxes.first).onChanged!(true);
    await tester.pump();
    expect(
      tester.widget<Checkbox>(checkboxes.first).value,
      isTrue,
      reason: 'the new rule is circled before its id arrives',
    );

    kernel.gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<Checkbox>(checkboxes.first).value,
      isTrue,
      reason: 'the stored copy of the rule keeps the circle',
    );
    expect(tester.takeException(), isNull);
  });
}
