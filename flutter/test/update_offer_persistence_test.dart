import 'dart:async';
import 'dart:convert';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

Json _offer(String version) => {
  'available': true,
  'version': version,
  'hasMetadata': true,
  'notes': 'notes',
  'url': 'https://example.org/release',
};

/// Mounts the app over a mocked host channel (the dashboard is the start
/// route) and returns the live preferences map the host mock mutates.
Future<void> _mount(
  WidgetTester tester, {
  required String version,
  required Json preferences,
  required Json settings,
  Object? updatesReply,
}) async {
  reportFlutterErrors();
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  final events = StreamController<dynamic>.broadcast();
  addTearDown(events.close);
  const channel = MethodChannel('test.update-offer');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'ready':
            return {
              'version': version,
              'coreVersion': version,
              'dashboard': {'status': 'Stopped'},
              'preferences': preferences,
              'settings': settings,
            };
          case 'updates.check':
            return updatesReply;
          case 'preferences.set':
            preferences.addAll(json((call.arguments as Map)['value']));
            return preferences;
        }
        return null;
      });
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );
  await tester.pumpWidget(
    BoxApp(
      controller: BoxController(channel: channel, events: events.stream),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('a failed update check keeps the cached offer and the retry open', (
    tester,
  ) async {
    // The host answers a failed check (offline, GitHub error) with a normal map
    // carrying hasMetadata=false -- the About dialog shows "No release metadata
    // available" for it. It is not "you are up to date".
    final preferences = <String, dynamic>{
      'locale': 'en',
      'updateOffer': jsonEncode(_offer('9.9.9')),
    };
    await _mount(
      tester,
      version: '1.0',
      preferences: preferences,
      settings: {'updateCheckAuto': true},
      updatesReply: {'available': false, 'hasMetadata': false},
    );
    expect(find.text('Update available 9.9.9'), findsOneWidget);
    expect(preferences['updateOffer'], contains('9.9.9'));
    expect(preferences['updateCheckedAt'], isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the badge is retired once the announced version is installed', (
    tester,
  ) async {
    // The 24 h cache window outlives the install it announces: after an in-app
    // update the stored offer names the version that is now running.
    final preferences = <String, dynamic>{
      'locale': 'en',
      'updateCheckedAt': DateTime.now().millisecondsSinceEpoch,
      'updateOffer': jsonEncode(_offer('9.9.9')),
    };
    await _mount(
      tester,
      version: '9.9.9',
      preferences: preferences,
      settings: {'updateCheckAuto': true},
    );
    expect(find.textContaining('Update available'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an offer newer than the running version still shows', (
    tester,
  ) async {
    final preferences = <String, dynamic>{
      'locale': 'en',
      'updateCheckedAt': DateTime.now().millisecondsSinceEpoch,
      'updateOffer': jsonEncode(_offer('9.9.9')),
    };
    await _mount(
      tester,
      version: '9.9.8',
      preferences: preferences,
      settings: {'updateCheckAuto': true},
    );
    expect(find.text('Update available 9.9.9'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
