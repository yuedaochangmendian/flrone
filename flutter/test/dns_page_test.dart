// The DNS screens follow Throne: a preference list of the kernel settings, with
// the cache and timing knobs on a third-level Advanced screen. The former
// DNS-document editor and its parallel server list are gone.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

void main() {
  late StreamController<dynamic> events;

  Future<void> mount(WidgetTester tester) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(460, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.dns-screens');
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
    await tester.pumpWidget(
      BoxApp(
        controller: BoxController(channel: channel, events: events.stream),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    unawaited(openPage(tester.element(find.byType(HomePage)), const DnsPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('the DNS screen lists the server and behaviour settings', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('Remote DNS'), findsOneWidget);
    expect(find.text('Direct DNS'), findsOneWidget);
    expect(find.text('Underlying DNS'), findsOneWidget);
    expect(find.text('Enable DNS routing'), findsOneWidget);
    expect(find.text('Enable FakeDNS'), findsOneWidget);
    // The document editor's own surfaces are gone.
    expect(find.text('Kernel DNS object'), findsNothing);
    expect(find.text('DNS document'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the advanced screen carries the cache and timing knobs', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('DNS advanced'));
    await tester.pumpAndSettle();
    expect(find.byType(DnsAdvancedPage), findsOneWidget);
    expect(find.text('Cache capacity'), findsOneWidget);
    expect(find.text('Optimistic cache'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Query timeout'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('Query timeout'), findsOneWidget);
    expect(find.text('Reverse mapping'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
