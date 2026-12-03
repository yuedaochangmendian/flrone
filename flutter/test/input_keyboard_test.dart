import 'dart:async';

import 'package:flrone/core/action.dart';
import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/pages/configurations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/fake_route_kernel.dart';

/// A rule as FlroneRoutes.ruleToMap emits it: metadata, the string fields, every list field and the booleans.
Map<String, Object?> rule({
  String name = '',
  String type = 'custom',
  String action = 'route',
}) => {
  'name': name,
  'type': type,
  'disabled': false,
  'action': action,
  'outbound_id': -1,
  'ip_version': '',
  'network': '',
  'protocol': '',
  'reject_method': '',
  'override_address': '',
  'override_port': '',
  'tls_fragment_fallback_delay': '',
  'tls_spoof': '',
  'tls_spoof_method': '',
  'strategy': '',
  'inbound': <String>[],
  'domain': <String>[],
  'domain_suffix': <String>[],
  'domain_keyword': <String>[],
  'domain_regex': <String>[],
  'source_ip_cidr': <String>[],
  'ip_cidr': <String>[],
  'source_port': <String>[],
  'source_port_range': <String>[],
  'port': <String>[],
  'port_range': <String>[],
  'process_name': <String>[],
  'process_path': <String>[],
  'process_path_regex': <String>[],
  'package_name': <String>[],
  'package_name_regex': <String>[],
  'network_type': <String>[],
  'wifi_ssid': <String>[],
  'wifi_bssid': <String>[],
  'rule_set': <String>[],
  'sniffers': <String>[],
  'source_ip_is_private': false,
  'ip_is_private': false,
  'invert': false,
  'no_drop': false,
  'sniff_override_dest': false,
  'network_is_expensive': false,
  'tls_fragment': false,
  'tls_record_fragment': false,
};

/// Android turns `enableSuggestions: false` into TYPE_TEXT_VARIATION_VISIBLE_PASSWORD, because several IMEs
/// ignore TYPE_TEXT_FLAG_NO_SUGGESTIONS, and `TextInputType.url` into TYPE_TEXT_VARIATION_URI. Both variations
/// hand the field to a specialised IME layout that drops the clipboard strip on some ROMs, so the app's ordinary
/// fields ask for neither.
void expectOrdinaryKeyboard(WidgetTester tester, String where) {
  final fields = tester
      .widgetList<EditableText>(find.byType(EditableText))
      .toList();
  expect(
    fields,
    isNotEmpty,
    reason: '$where: expected at least one text field',
  );
  for (final field in fields) {
    if (field.obscureText) {
      continue; // A real secret may take the password keyboard.
    }
    expect(
      field.enableSuggestions,
      isTrue,
      reason:
          '$where: enableSuggestions false reads as a password field on Android and blocks paste',
    );
    expect(
      field.keyboardType,
      isNot(TextInputType.visiblePassword),
      reason: '$where: a visible-password keyboard is the password IME',
    );
    expect(
      field.keyboardType,
      isNot(TextInputType.url),
      reason:
          '$where: the URI variation is handed to a URL-only IME layout, which cannot paste on some ROMs',
    );
  }
}

void main() {
  late StreamController<dynamic> events;

  Future<void> mount(WidgetTester tester) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('test.input-keyboard');
    events = StreamController<dynamic>.broadcast();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'ready':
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
    // ADR 0002 phase 3c: the route surface is answered by the action bus.
    box.debugAttach(
      FakeRouteKernel(
        (method, data) => switch (method) {
          ActionMethod.getGlobalRules => {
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
          },
          _ => null,
        },
      ),
      NoopKernelWorker(),
    );
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  testWidgets('the remote link field keeps a keyboard that can paste', (
    tester,
  ) async {
    await mount(tester);
    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        const ConfigurationForm(
          initial: {'remote': true, 'url': 'https://example.com/sub'},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('URL'), findsOneWidget);
    final link = tester
        .widgetList<EditableText>(find.byType(EditableText))
        .firstWhere((field) => field.controller.text.startsWith('http'));
    expect(
      link.keyboardType,
      TextInputType.text,
      reason: 'A pasted subscription link needs the ordinary text keyboard, not the URL-only one',
    );
    expectOrdinaryKeyboard(tester, 'profile remote URL');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the add-rule fields keep a keyboard that can paste', (
    tester,
  ) async {
    await mount(tester);
    // The rule editor is the Routing screen's own page now: the profile card's
    // pencil opens the profile, and a list field opens the one-value-per-line
    // editor this asserts on.
    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        const RouteRuleEditorPage(
          initial: {'action': 'route', 'outbound_id': -2},
          isNew: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Domain suffix'), findsOneWidget);

    await tester.tap(find.text('Domain suffix'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('route-rule-lines-field')), findsOneWidget);
    expectOrdinaryKeyboard(tester, 'add rule');
    expect(tester.takeException(), isNull);
  });

  testWidgets('the routing rule action opens the preset sheet', (tester) async {
    await mount(tester);
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const RoutingPage()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Preset rules'));
    await tester.pumpAndSettle();
    expect(find.text('Private/CN split'), findsOneWidget);
    expect(find.textContaining('geosite-private'), findsWidgets);
    expect(find.byKey(const Key('route-batch-add-field')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the routing actions return after closing the preset sheet', (
    tester,
  ) async {
    await mount(tester);
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const RoutingPage()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Preset rules'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Private/CN split'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Preset rules'), findsOneWidget);
    expect(find.byTooltip('Add rule'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing the preset sheet without adding restores the actions', (
    tester,
  ) async {
    await mount(tester);
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const RoutingPage()),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Preset rules'));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Private/CN split'))).pop();
    await tester.pumpAndSettle();

    expect(find.byTooltip('Preset rules'), findsOneWidget);
    expect(find.byTooltip('Add rule'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
