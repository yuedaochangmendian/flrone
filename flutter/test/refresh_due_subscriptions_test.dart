// The controller half of the missed-update catch-up: query the host, hand the
// due gids to the local queue as background work, and stay silent on an engine
// that does not own the document.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/services/subscription_control.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeRuntime implements SubscriptionControl {
  List<int>? gids;
  bool? foreground;

  @override
  Future<void> refreshMany(
    Iterable<int> gids, {
    bool foreground = false,
  }) async {
    this.gids = gids.toList();
    this.foreground = foreground;
  }

  @override
  Future<bool> refresh(
    int gid, {
    bool showDiff = true,
    bool foreground = true,
  }) async => false;

  @override
  Future<bool> refreshAll({
    bool onlyAllowed = false,
    bool foreground = true,
  }) async => false;

  @override
  Future<void> awaitIdle() async {}

  @override
  Future<Map<String, dynamic>> create(Map<String, dynamic> args) async =>
      const <String, dynamic>{};

  @override
  bool isSubscriptionQueued(int gid) => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.refresh-due');
  late StreamController<dynamic> events;
  late BoxController box;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
  });

  tearDown(() async {
    box.dispose();
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('an engine without the document owner asks nobody', () async {
    var hostCalls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      hostCalls++;
      return {
        'gids': [1],
      };
    });

    expect(await box.refreshDueSubscriptions(), 0);
    expect(hostCalls, 0, reason: 'there is no queue to refresh through');
  });

  test('asks the host and enqueues the due gids as background work', () async {
    final runtime = _FakeRuntime();
    box.subscriptionRuntime = runtime;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'profiles.platform');
      final arguments = Map<String, dynamic>.from(call.arguments as Map);
      expect(arguments['op'], 'subscription.due');
      return {
        'gids': [4, 7],
      };
    });

    expect(await box.refreshDueSubscriptions(), 2);
    expect(runtime.gids, orderedEquals(<int>[4, 7]));
    expect(runtime.foreground, false);
  });

  test('nothing due leaves the queue untouched', () async {
    final runtime = _FakeRuntime();
    box.subscriptionRuntime = runtime;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'gids': <int>[]},
    );

    expect(await box.refreshDueSubscriptions(), 0);
    expect(runtime.gids, isNull);
  });
}
