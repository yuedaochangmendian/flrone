// The managed-policy screen: it reads managed_config.json through the action
// bus, edits the switches and saves under the revision it loaded.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/pages/managed_config_page.dart';
import 'package:flrone/pages/managed_policy_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

void main() {
  late StreamController<dynamic> events;
  late Map<String, dynamic> stored;
  late Map<String, dynamic> saved;
  late int savedBaseVersion;
  late List<Map<String, dynamic>> rules;

  Object? handler(ActionMethod method, Object? data) {
    switch (method) {
      case ActionMethod.getManagedConfig:
        return <String, dynamic>{
          'managed': stored,
          'version': 4,
          'etag': 'a' * 64,
          'rules': rules,
        };
      case ActionMethod.saveManagedConfig:
        final payload = data is Map ? data : const <String, dynamic>{};
        saved = Json.from((payload['managed'] as Map).cast<String, dynamic>());
        savedBaseVersion = (payload['baseVersion'] as num?)?.toInt() ?? -1;
        return <String, dynamic>{
          'managed': saved,
          'version': 5,
          'etag': 'b' * 64,
          'rules': rules,
        };
      default:
        return null;
    }
  }

  Future<void> mount(WidgetTester tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // A fresh container has no policy document: the managed template is on.
    stored = <String, dynamic>{};
    saved = <String, dynamic>{};
    savedBaseVersion = -1;
    rules = [
      {
        'key': 'action:sniff',
        'outbound': '',
        'action': 'sniff',
        'editable': false,
      },
      {'key': 'ai', 'outbound': 'proxy', 'action': '', 'editable': true},
      {'key': 'cn', 'outbound': 'direct', 'action': '', 'editable': true},
    ];

    const channel = MethodChannel('test.managed-policy-page');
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
    box.debugAttach(FakeRouteKernel(handler), NoopKernelWorker());
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  Future<void> openPolicy(WidgetTester tester) async {
    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        const ManagedPolicyPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ManagedPolicyPage), findsOneWidget);
  }

  testWidgets('the page is the switch and the routing table', (tester) async {
    await mount(tester);
    await openPolicy(tester);
    expect(find.text('Generate DNS and routing'), findsOneWidget);
    expect(find.text('Routing rules'), findsOneWidget);
    expect(find.text('ai'), findsOneWidget);
    expect(find.text('cn'), findsOneWidget);
    // The retired switch and rule-set sections are gone.
    expect(find.text('Policy switches'), findsNothing);
    expect(find.text('Rule sets'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('turning the pipeline off saves under the loaded revision', (
    tester,
  ) async {
    await mount(tester);
    await openPolicy(tester);
    await tester.tap(find.text('Generate DNS and routing'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(savedBaseVersion, 4);
    expect(saved['enabled'], isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a rule chooses its outbound and saves the choice', (
    tester,
  ) async {
    await mount(tester);
    await openPolicy(tester);
    await tester.tap(find.text('ai'));
    await tester.pumpAndSettle();
    // The chooser lists the targets; picking Direct retargets that rule.
    await tester.tap(find.text('Direct'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    final choices = saved['routeOutbounds'];
    expect(choices, isA<Map<String, dynamic>>());
    expect((choices as Map)['ai'], 'direct');
    expect(tester.takeException(), isNull);
  });

  testWidgets('choosing the template outbound clears the override', (
    tester,
  ) async {
    await mount(tester);
    stored = <String, dynamic>{
      'routeOutbounds': {'ai': 'direct'},
    };
    await openPolicy(tester);
    await tester.tap(find.text('ai'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Proxy'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save'));
    await tester.pumpAndSettle();
    expect(saved.containsKey('routeOutbounds'), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pipeline step is listed but cannot be retargeted', (
    tester,
  ) async {
    await mount(tester);
    await openPolicy(tester);
    expect(find.text('sniff'), findsOneWidget);
    await tester.tap(find.text('sniff'));
    await tester.pumpAndSettle();
    // No chooser opened: the row has no outbound to pick.
    expect(find.text('Block'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the managed page shows the routing table without another tap', (
    tester,
  ) async {
    await mount(tester);
    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        const ManagedConfigPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ManagedConfigPage), findsOneWidget);
    expect(find.text('Routing rules'), findsOneWidget);
    expect(find.text('Profiles'), findsNothing);
    expect(find.text('Node library'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
