// The controller event bus slices. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = boxTestChannel;
  final harness = BoxHarness();
  late BoxController box;
  late StreamController<dynamic> events;
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    harness.start();
    box = harness.box;
    events = harness.events;
    messenger = harness.messenger;
  });
  tearDown(harness.stop);


  group('event bus', () {
    void wire({Object? intake}) {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'ready' => {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
          },
          'intent.take' => intake,
          _ => <String, dynamic>{},
        },
      );
    }

    test('the derived slices are cached rather than rebuilt on every read', () {
      expect(identical(box.messageEvents, box.messageEvents), true);
      expect(identical(box.subscriptionReports, box.subscriptionReports), true);
      expect(identical(box.intents, box.intents), true);
    });

    test('each event reaches only its own slice', () async {
      wire(
        intake:
            'sing-box://import-remote-profile?url=https%3A%2F%2Fexample.org',
      );
      await box.initialize();
      final messages = <String>[];
      final reports = <Json>[];
      final intents = <IntentAvailableEvent>[];
      box.messageEvents.map((e) => e.text).listen(messages.add);
      box.subscriptionReports.listen(reports.add);
      box.intents.listen(intents.add);

      events.add({
        'type': 'subscriptionReport',
        'value': {'kind': 'popup', 'groupName': 'Sub', 'text': 'Updated'},
      });
      events.add({'type': 'intentAvailable', 'value': true});
      events.add({'type': 'error', 'value': 'boom'});
      await pumpEventQueue();

      expect(reports, [
        {'kind': 'popup', 'groupName': 'Sub', 'text': 'Updated'},
      ]);
      expect(intents, hasLength(1));
      expect(messages, ['boom']);
    });

    test('a subscription report without a popup becomes a banner, prefixed by its group', () async {
      wire();
      await box.initialize();
      final messages = <String>[];
      final reports = <Json>[];
      box.messageEvents.map((e) => e.text).listen(messages.add);
      box.subscriptionReports.listen(reports.add);

      events.add({
        'type': 'subscriptionReport',
        'value': {
          'kind': 'status',
          'groupName': 'Sub',
          'text': 'Updated 3 nodes',
        },
      });
      events.add({
        'type': 'subscriptionReport',
        'value': {'kind': 'error', 'text': 'Update failed'},
      });
      await pumpEventQueue();

      expect(messages, ['Sub: Updated 3 nodes', 'Update failed']);
      expect(reports, isEmpty);
    });

    test(
      'a UI notice goes to the banner stream without touching the backend',
      () async {
        final banner = box.messageEvents.map((e) => e.text).first;
        box.showMessage('copied');
        expect(await banner, 'copied');
      },
    );

    test('an intent the backend cannot supply is not announced', () async {
      wire();
      await box.initialize();
      final intents = <IntentAvailableEvent>[];
      box.intents.listen(intents.add);

      events.add({'type': 'intentAvailable', 'value': true});
      await pumpEventQueue();

      expect(intents, isEmpty);
      expect(box.pendingIntents, isEmpty);
    });

    test('closing the controller ends every slice', () async {
      final local = BoxController(channel: channel, events: events.stream);
      final ended = Future.wait([
        local.messageEvents.map((e) => e.text).toList(),
        local.subscriptionReports.toList(),
        local.intents.toList(),
      ]);
      local.dispose();

      expect(await ended, [[], [], []]);
    });
  });
}
