import 'dart:async';
// The notification rows upstream groups under Appearance: the switches write
// through settings.set with no restart badge (the service applies them on its
// next update), and the button picker saves the host's fixed order no matter the
// order the checkboxes were touched in.

import 'package:flrone/app.dart';
import 'package:flrone/pages/notification_page.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens the Notification page against a fake host that records settings.set calls.
Future<(BoxController, List<Json>, StreamController<dynamic>)> _openGeneral(
  WidgetTester tester,
  String channelName,
  Map<String, dynamic> settings,
) async {
  tester.view.physicalSize = const Size(400, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  final channel = MethodChannel(channelName);
  final events = StreamController<dynamic>.broadcast();
  final edits = <Json>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'ready') {
      return {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
        'settings': settings,
      };
    }
    if (call.method == 'settings.set') {
      final args = json(call.arguments);
      edits.add(args);
      settings[args['key'] as String] = args['value'];
      return settings;
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  final box = BoxController(channel: channel, events: events.stream);
  await tester.pumpWidget(BoxApp(controller: box));
  await tester.pumpAndSettle();
  unawaited(
    openPage(tester.element(find.byType(HomePage)), const NotificationPage()),
  );
  await tester.pumpAndSettle();
  return (box, edits, events);
}

/// The page's list builds its children lazily, so a row below the fold does not
/// exist until the list scrolls to it.
Future<void> _scrollTo(WidgetTester tester, String text) async {
  await tester.scrollUntilVisible(
    find.text(text),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  // The list builds lazily, so the row must be scrolled into existence first;
  // ensureVisible then positions it fully inside the viewport (the scroll alone
  // can leave it at an edge, or past it, where a tap misses).
  await tester.ensureVisible(find.text(text));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'the notification switches write through without a restart badge',
    (tester) async {
      final (box, edits, events) = await _openGeneral(
        tester,
        'test.notification-toggles',
        {'showGroupInNotification': true, 'showDirectSpeed': true},
      );

      await _scrollTo(tester, 'Show group name in the notification');
      await tester.tap(
        find.widgetWithText(ListItem, 'Show group name in the notification'),
      );
      await tester.pumpAndSettle();
      expect(edits.last, {'key': 'showGroupInNotification', 'value': false});

      await _scrollTo(tester, 'Show direct speed');
      await tester.tap(find.widgetWithText(ListItem, 'Show direct speed'));
      await tester.pumpAndSettle();
      expect(edits.last, {'key': 'showDirectSpeed', 'value': false});
      expect(box.applyRequired, null);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );

  testWidgets('the rows upstream dropped are absent', (tester) async {
    final (box, edits, events) = await _openGeneral(
      tester,
      'test.notification-pruned',
      <String, dynamic>{},
    );
    // Upstream's appearance screen has no proxy-speed / traffic-total switches
    // and no notification text templates.
    for (final label in [
      'Show proxy speed',
      'Show traffic total',
      'Notification title template',
      'Notification content template',
    ]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    expect(edits, isEmpty);
    expect(box.applyRequired, null);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets(
    'the button picker shows the defaults and saves in the host order',
    (tester) async {
      // No notificationActions key: the row falls back to the built-in default set.
      final (box, edits, events) = await _openGeneral(
        tester,
        'test.notification-actions',
        <String, dynamic>{},
      );

      await _scrollTo(tester, 'Notification buttons');
      expect(find.text('Stop, Next, Switch…'), findsOneWidget);

      await tester.tap(find.text('Notification buttons'));
      await tester.pumpAndSettle();
      // Stop is checked (part of the defaults); untick it and add Reset.
      await tester.tap(find.widgetWithText(ListItem, 'Stop'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ListItem, 'Reset connections'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      // The save keeps the host's fixed order, not the touch order, and drops
      // the unticked Stop.
      expect(edits.last, {
        'key': 'notificationActions',
        'value': ['next', 'switch', 'reset'],
      });
      expect(find.text('Next, Switch…, Reset connections'), findsOneWidget);
      expect(box.applyRequired, null);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );

  testWidgets('the high-priority row confirms before raising the channel', (
    tester,
  ) async {
    final (box, edits, events) = await _openGeneral(
      tester,
      'test.notification-high-priority',
      {'notificationHighPriority': false},
    );

    await _scrollTo(tester, 'High-priority notification');
    await tester.tap(
      find.widgetWithText(ListItem, 'High-priority notification'),
    );
    await tester.pumpAndSettle();
    // Enabling is confirmed first; cancelling writes nothing.
    expect(find.text('Enable high-priority notification?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(edits, isEmpty);

    await tester.tap(
      find.widgetWithText(ListItem, 'High-priority notification'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Enable'));
    await tester.pumpAndSettle();
    expect(edits.last, {'key': 'notificationHighPriority', 'value': true});
    expect(box.applyRequired, null);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });
}
