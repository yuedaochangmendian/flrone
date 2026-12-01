import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/box.dart';
import 'package:flrone/ui/focus.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<StreamController<dynamic>> _mount(
  WidgetTester tester,
  double width,
) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const channel = MethodChannel('test.remote-focus');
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
  return events;
}

void main() {
  testWidgets('phones keep the touch focus path', (tester) async {
    final events = await _mount(tester, 360);
    expect(
      tester
          .widget<RemoteFocusAdapter>(find.byType(RemoteFocusAdapter))
          .enabled,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('tablets and TVs enable the remote focus path', (tester) async {
    final events = await _mount(tester, 600);
    expect(
      tester
          .widget<RemoteFocusAdapter>(find.byType(RemoteFocusAdapter))
          .enabled,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });
}
