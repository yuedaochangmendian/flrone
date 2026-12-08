// The compound run performs exactly the steps the preset enables. These pin the
// selection and the empty case, which is what the four compound_test_* settings
// now control.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/app_exports.dart';
import 'package:flrone/pages/compound_test_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

void main() {
  late StreamController<dynamic> events;

  Future<void> mount(WidgetTester tester, Map<String, Object?> prefs) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(460, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    events = StreamController<dynamic>.broadcast();
    const channel = MethodChannel('test.compound');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return <String, dynamic>{
          'version': 'test',
          'coreVersion': 'test',
          'preferences': <String, dynamic>{'locale': 'en'},
          'settings': <String, dynamic>{...prefs},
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
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const CompoundTestPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the default preset runs the URL and speed steps', (
    tester,
  ) async {
    await mount(tester, {});
    expect(find.text('URL test'), findsOneWidget);
    expect(find.text('Speed test'), findsOneWidget);
    // Service check and removal are off by default upstream.
    expect(find.text('Service check'), findsNothing);
    expect(find.text('Remove unavailable nodes'), findsNothing);
    expect(find.text('Run compound test'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('enabling every step lists all four', (tester) async {
    await mount(tester, {
      'compoundTestServices': true,
      'compoundTestRemoveUnavailable': true,
    });
    expect(find.text('Service check'), findsOneWidget);
    expect(find.text('Remove unavailable nodes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no enabled step says so instead of offering an empty run', (
    tester,
  ) async {
    await mount(tester, {'compoundTestUrl': false, 'compoundTestSpeed': false});
    expect(find.text('No steps enabled'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
