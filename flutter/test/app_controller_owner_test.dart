// The controller belongs to the process, not to the widget tree. Replacing the
// app shell must neither close a controller the next shell still uses nor leave
// a widget-owned one undisposed; disposal itself is ordered (shell teardown
// first), which this pins together with AppControllerOwner.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BoxController> newBox(WidgetTester tester, String channelName) async {
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  final channel = MethodChannel(channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'ready') {
      return {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
        'preferences': {'locale': 'en'},
      };
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  final events = StreamController<dynamic>.broadcast();
  addTearDown(events.close);
  return BoxController(channel: channel, events: events.stream);
}

Future<void> pumpShell(
  WidgetTester tester,
  BoxController box, {
  AppControllerOwner? owner,
}) async {
  await tester.pumpWidget(BoxApp(controller: box, owner: owner));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a process-owned controller survives a replaced shell', (
    tester,
  ) async {
    final box = await newBox(tester, 'test.controller-owner.process');
    final owner = AppControllerOwner(box);
    await pumpShell(tester, box, owner: owner);

    // The report's unsafe case: pump the shell, replace it, pump it again.
    // A widget-owned controller would be closed by the first dispose.
    await tester.pumpWidget(const SizedBox());
    await pumpShell(tester, box, owner: owner);
    void listener() {}
    box.addListener(listener);
    box.removeListener(listener);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    // Unmounting the last shell does not close a process-owned controller.
    box.addListener(listener);
    box.removeListener(listener);

    // The owner is the only closer, and it is idempotent.
    await owner.dispose();
    expect(() => box.addListener(listener), throwsFlutterError);
    await expectLater(owner.dispose(), completes);
  });

  testWidgets('a widget-local owner still closes its controller on unmount', (
    tester,
  ) async {
    final box = await newBox(tester, 'test.controller-owner.widget');
    await pumpShell(tester, box);

    await tester.pumpWidget(const SizedBox());
    // The owner's teardown is async (VPN-auth cancel first); one frame's
    // microtask flush is enough.
    await tester.pump();

    expect(() => box.addListener(() {}), throwsFlutterError);
  });

  test('AppControllerOwner awaits the shell teardown before closing', () async {
    final box = BoxController(events: const Stream<dynamic>.empty());
    final owner = AppControllerOwner(box);
    final order = <String>[];
    final gate = Completer<void>();
    owner.attachUi(() async {
      order.add('ui-start');
      await gate.future;
      order.add('ui-done');
    });

    final disposal = owner.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(order, ['ui-start'], reason: 'the controller is not closed yet');
    // Still usable while the shell teardown is in flight.
    void listener() {}
    box.addListener(listener);
    box.removeListener(listener);

    gate.complete();
    await disposal;
    expect(order, ['ui-start', 'ui-done']);
    expect(() => box.addListener(listener), throwsFlutterError);
  });
}
