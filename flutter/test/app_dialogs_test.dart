import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('an app-level subscription report opens above the shell', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    const channel = MethodChannel('test.app-dialogs');
    final events = StreamController<dynamic>.broadcast();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'ready'
          ? {
              'version': 'test',
              'coreVersion': 'test',
              'dashboard': {'status': 'Stopped'},
              'preferences': {'locale': 'en'},
            }
          : null,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final box = BoxController(channel: channel, events: events.stream);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();

    // The banner host sits above the Navigator; the dialog context must come
    // from the navigator key, not from the banner's own context.
    box.handleEvent({
      'type': 'subscriptionReport',
      'value': {
        'kind': 'popup',
        'title': 'Change of configuration',
        'text': 'Updated 2 profiles',
      },
    });
    await tester.pumpAndSettle();

    expect(find.text('Change of configuration'), findsOneWidget);
    expect(find.text('Updated 2 profiles'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox());
    await events.close();
  });
}
