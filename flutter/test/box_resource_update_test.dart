// The manual resource update. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_fakes.dart';
import 'support/box_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = boxTestChannel;
  final harness = BoxHarness();
  late StreamController<dynamic> events;
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    harness.start();
    events = harness.events;
    messenger = harness.messenger;
  });
  tearDown(harness.stop);


  group('the manual resource update', () {
    /// One controller over a scripted kernel; the host channel stays silent.
    Future<(BoxController, BoxFakeKernel)> resources({
      bool running = true,
    }) async {
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final kernel = BoxFakeKernel();
      final controller = BoxController(
        channel: channel,
        events: events.stream,
        kernelControl: kernel,
      );
      addTearDown(controller.dispose);
      controller.handleEvent({
        'type': 'dashboard',
        'value': {'status': running ? 'Started' : 'Stopped'},
      });
      return (controller, kernel);
    }

    test('refreshes the rule sets while the core runs', () async {
      final (controller, kernel) = await resources();
      kernel.updateRuleSetsBehavior = () async => {'updated': 4, 'error': ''};

      final report = await controller.updateResources();

      expect(kernel.updateRuleSetsCalls, 1);
      expect(report.ruleSetsUpdated, 4);
      expect(report.ruleSetsSkipped, isFalse);
      expect(report.clean, isTrue);
    });

    test('skips the rule sets with the tunnel stopped', () async {
      final (controller, kernel) = await resources(running: false);

      final report = await controller.updateResources();

      expect(
        kernel.updateRuleSetsCalls,
        0,
        reason: 'no instance: the work is skipped, not refused',
      );
      expect(report.ruleSetsSkipped, isTrue);
      expect(report.ruleSetsUpdated, 0);
      expect(report.clean, isTrue, reason: 'a skip is not a failure');
    });

    test('keeps the per-item failures of the core answer', () async {
      final (controller, kernel) = await resources();
      kernel.updateRuleSetsBehavior = () async => {
        'updated': 1,
        'error': 'ruleset-a: timeout',
      };

      final report = await controller.updateResources();

      expect(report.ruleSetsUpdated, 1);
      expect(report.ruleSetsError, 'ruleset-a: timeout');
      expect(report.clean, isFalse);
    });

    test('a failed call is reported instead of thrown', () async {
      final (controller, kernel) = await resources();
      kernel.updateRuleSetsBehavior = () async =>
          throw const KernelProxyException(
            'The core is not running; start the tunnel before updating rule sets.',
          );

      final report = await controller.updateResources();

      expect(report.ruleSetsFailure, contains('start the tunnel'));
      expect(report.ruleSetsUpdated, 0);
      expect(report.clean, isFalse);
    });

    test('the fold ignores a malformed answer instead of throwing', () {
      final report = foldResourceUpdate(
        coreRunning: true,
        ruleSets: const {'updated': 2},
      );

      expect(report.ruleSetsUpdated, 2);
      expect(report.ruleSetsError, '');
      expect(report.clean, isTrue);
    });
  });
}
