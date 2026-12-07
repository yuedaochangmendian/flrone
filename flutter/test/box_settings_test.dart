// Service settings and command errors. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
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

  test(
    'command errors are visible and never become successful actions',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async =>
            throw PlatformException(code: 'core', message: 'automatic group'),
      );
      final error = box.messageEvents.map((e) => e.text).first;
      expect(await box.act('groups.test', {'tag': 'node'}), false);
      expect(await error, 'automatic group');
    },
  );

  test('service setting changes wait for the native restart and ignore repeated edits', () async {
    box.dashboard = {'status': 'Started'};
    box.settings = {'allowBypass': false};
    box.applyRequired = 'Restart';
    final reply = Completer<Json>();
    final edits = <Json>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'settings.set');
      edits.add(json(call.arguments));
      return reply.future;
    });
    box.clearApplyRequired();
    final saving = box.setSetting('allowBypass', true, autoRestart: true);
    await Future<void>.delayed(Duration.zero);
    expect(box.serviceSettingsChanging, true);
    expect(box.settings['allowBypass'], false);
    expect(box.applyRequired, null);
    await box.setSetting('autoRedirect', true, autoRestart: true);
    expect(edits, [
      {'key': 'allowBypass', 'value': true},
    ]);
    reply.complete({'allowBypass': true});
    await saving;
    expect(box.serviceSettingsChanging, false);
    expect(box.settings['allowBypass'], true);
    expect(box.applyRequired, null);
  });

  for (final dashboard in <Json>[
    {'status': 'Stopped'},
    {'status': 'Started', 'remote': 'Server', 'remoteConnected': true},
    {'status': 'Stopped', 'remote': 'Server', 'remoteConnected': false},
  ]) {
    test(
      'service settings only persist while stopped or remote: $dashboard',
      () async {
        box.dashboard = dashboard;
        final edits = <Json>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'settings.set');
          edits.add(json(call.arguments));
          return {'allowBypass': true};
        });
        await box.setSetting('allowBypass', true, autoRestart: true);
        expect(edits, [
          {'key': 'allowBypass', 'value': true},
        ]);
        expect(box.settings['allowBypass'], true);
        expect(box.applyRequired, null);
      },
    );
  }

  test('service settings cannot change during a local start or stop', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return {};
    });
    for (final status in ['Starting', 'Stopping']) {
      box.dashboard = {'status': status};
      await box.setSetting('allowBypass', true, autoRestart: true);
    }
    expect(calls, isEmpty);
    expect(box.serviceSettingsChanging, false);
  });

  test('failed automatic restart reports the error and keeps the recovered native settings', () async {
    final reply = Completer<void>();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Started'},
          'settings': {'allowBypass': false},
        };
      }
      expect(call.method, 'settings.set');
      events.add({
        'type': 'settings',
        'value': {'allowBypass': true},
      });
      await reply.future;
      events.add({
        'type': 'settings',
        'value': {'allowBypass': false},
      });
      throw PlatformException(code: 'box_error', message: 'Startup failed');
    });
    await box.initialize();
    box.applyRequired = 'Restart';
    final error = box.messageEvents.map((e) => e.text).first;
    final saving = box.setSetting('allowBypass', true, autoRestart: true);
    await Future<void>.delayed(Duration.zero);
    expect(box.settings['allowBypass'], true);
    expect(box.serviceSettingsChanging, true);
    reply.complete();
    await saving;
    await Future<void>.delayed(Duration.zero);
    expect(await error, 'Startup failed');
    expect(box.settings['allowBypass'], false);
    expect(box.serviceSettingsChanging, false);
    expect(box.applyRequired, 'Restart');
  });

  test('core and access settings apply without an apply badge', () async {
    box.dashboard = {'status': 'Started'};
    final patches = <Json>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      if (call.method == 'settings.patch') {
        patches.add(args);
        return args['value'];
      }
      expect(args.containsKey('restart'), false);
      return {'oomKillerEnabled': true};
    });
    await box.setSetting('oomKillerEnabled', true);
    // A host-applied write leaves no manual Apply step, whatever its level.
    expect(box.applyRequired, null);
    box.clearApplyRequired();
    await box.setSetting('disableDeprecatedWarnings', true, restart: false);
    expect(box.applyRequired, null);
    await box.setSettings({'perAppEnabled': true});
    // A per-app patch rebuilds the tunnel in place; it must not ask for a
    // full-app restart badge.
    expect(patches.single['restart'], true);
    expect(box.applyRequired, null);
  });
}
