// The background memory trim: the UI side's one idle-only pass over the
// lifecycle memory actions (`forceGc` with `idleOnly: true`, then
// `memoryMetrics`). Pins the Dart wire names, the reply decoding and the
// lifecycle call pattern — one trim per backgrounding, none while foregrounded,
// none repeated by a burst of hidden→paused callbacks.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/core/kernel_memory.dart';
import 'package:flrone/app.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';

class _Bus implements ActionInvoker {
  final calls = <({ActionMethod method, Object? data})>[];
  Object? reply = true;

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add((method: method, data: data));
    return reply as T;
  }
}

class _Control implements KernelControl {
  _Control(this.bus);
  final ActionInvoker bus;
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  @override
  ActionInvoker? get attached => bus;
  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Future<void> connect({Duration timeout = Duration.zero}) async {}
  @override
  Future<void> setKernelLogsVisible(bool visible) async {}
  @override
  Future<Map<String, dynamic>> updateRuleSets() async => const {
    'updated': 0,
    'error': '',
  };
  @override
  KernelPhase get kernelPhase => KernelPhase.idle;
  @override
  Duration? get uptime => null;
  @override
  bool get remote => false;
  @override
  Future<void> initialize() async {}
  @override
  Future<void> startService() async {}
  @override
  Future<void> stopService() async {}
  @override
  Future<void> reloadService({
    String reason = 'reload',
    bool Function()? skipIf,
    bool force = false,
  }) async {}
  @override
  Future<void> stopCoreFromHost({int? revision}) async {}
  @override
  Future<void> updateWifiState() async {}
  @override
  Future<void> setMode(String mode) async {}
  @override
  Future<void> onSelectionChanged() async {}
  @override
  bool get active => false;
  @override
  Map<String, dynamic> get dashboardSlice => const <String, dynamic>{};
  @override
  bool get ffiMode => true;
  @override
  bool get driverReady => true;
  @override
  void dispose() => _events.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('reply decoding', () {
    test('IdleGcResult reads the forceGc reply flags', () {
      const reply = {'collected': true, 'idle': true};
      final result = IdleGcResult.fromJson(reply);
      expect(result.collected, isTrue);
      expect(result.idle, isTrue);

      // The refusal shape: the Go side declines an idleOnly trim while an
      // instance runs. Non-bool junk must read as false, never throw.
      final refused = IdleGcResult.fromJson({
        'collected': false,
        'idle': 'nope',
      });
      expect(refused.collected, isFalse);
      expect(refused.idle, isFalse);
      final empty = IdleGcResult.fromJson(null);
      expect(empty.collected, isFalse);
      expect(empty.idle, isFalse);
    });

    test('KernelRuntimeMetrics reads the memoryMetrics fields', () {
      final metrics = KernelRuntimeMetrics.fromJson({
        'heapAlloc': 1024,
        'heapInuse': 2048,
        'heapIdle': 4096,
        'heapReleased': 512,
        'sys': 8192,
        'numGC': 7,
        'goroutines': 42,
        'instanceStarted': true,
      });
      expect(metrics.heapAlloc, 1024);
      expect(metrics.heapInuse, 2048);
      expect(metrics.heapIdle, 4096);
      expect(metrics.heapReleased, 512);
      expect(metrics.sys, 8192);
      expect(metrics.numGC, 7);
      expect(metrics.goroutines, 42);
      expect(metrics.instanceStarted, isTrue);

      final empty = KernelRuntimeMetrics.fromJson('junk');
      expect(empty.heapAlloc, 0);
      expect(empty.goroutines, 0);
      expect(empty.instanceStarted, isFalse);
    });
  });

  group('controller API', () {
    test('forceGcIdle sends idleOnly and decodes the reply', () async {
      final bus = _Bus();
      final box = BoxController(
        channel: const MethodChannel('test.background-trim'),
        kernelControl: _Control(bus),
      );
      bus.reply = {'collected': false, 'idle': true};
      final result = await box.forceGcIdle();
      expect(result.collected, isFalse);
      expect(result.idle, isTrue);
      expect(bus.calls.single.method, ActionMethod.forceGc);
      expect(bus.calls.single.data, {'idleOnly': true});
    });

    test('memoryMetrics decodes the raw metrics reply', () async {
      final bus = _Bus();
      final box = BoxController(
        channel: const MethodChannel('test.background-trim'),
        kernelControl: _Control(bus),
      );
      bus.reply = {
        'heapAlloc': 1,
        'heapInuse': 2,
        'heapIdle': 3,
        'heapReleased': 4,
        'sys': 5,
        'numGC': 6,
        'goroutines': 7,
        'instanceStarted': false,
      };
      final metrics = await box.memoryMetrics();
      expect(metrics.heapReleased, 4);
      expect(metrics.sys, 5);
      expect(metrics.goroutines, 7);
      expect(metrics.instanceStarted, isFalse);
      expect(bus.calls.single.method, ActionMethod.memoryMetrics);
      expect(bus.calls.single.data, isNull);
    });
  });

  group('lifecycle hook', () {
    testWidgets('trims once per backgrounding, never while foregrounded', (
      tester,
    ) async {
      final bus = _Bus();
      bus.reply = const {
        'heapAlloc': 1,
        'heapInuse': 2,
        'heapIdle': 3,
        'heapReleased': 4,
        'sys': 5,
        'numGC': 6,
        'goroutines': 7,
        'instanceStarted': false,
      };
      const channel = MethodChannel('test.background-trim');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': '1.0',
            'coreVersion': '1.15',
            'coreRef': '48273be2870fd2c81059628ff2cc439ac711808e',
            'dashboard': {'status': 'Stopped'},
            'preferences': {'locale': 'en'},
          };
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.pumpWidget(
        BoxApp(
          controller: BoxController(
            channel: channel,
            kernelControl: _Control(bus),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // BoxApp itself talks to the bus (the connections feed, ...); the trim
      // assertions below look only at the two lifecycle actions.
      List<ActionMethod> trimCalls() => [
        for (final call in bus.calls)
          if (call.method == ActionMethod.forceGc ||
              call.method == ActionMethod.memoryMetrics)
            call.method,
      ];

      // The trim fires on the first hidden state, and the hidden→paused
      // burst that follows must not repeat it.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.idle();
      expect(trimCalls(), [ActionMethod.forceGc, ActionMethod.memoryMetrics]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.idle();
      expect(trimCalls(), [ActionMethod.forceGc, ActionMethod.memoryMetrics]);

      // Back to foreground: nothing fires, but the next backgrounding runs a
      // fresh trim instead of being swallowed by the transition guard.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.idle();
      expect(trimCalls(), [ActionMethod.forceGc, ActionMethod.memoryMetrics]);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.idle();
      expect(trimCalls(), [
        ActionMethod.forceGc,
        ActionMethod.memoryMetrics,
        ActionMethod.forceGc,
        ActionMethod.memoryMetrics,
      ]);
    });
  });
}
