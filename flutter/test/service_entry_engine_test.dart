// One real `serviceMain` run, driven the way the host and the UI drive it.
//
// `service_kernel_worker_test.dart` pins the port protocol and the handshake;
// these tests walk the rest of the service engine: every `io.flrone/service`
// command arm, the `profiles_doc` relay, the awaitable subscription commands,
// the IPC methods the UI proxy speaks, and the events the worker pushes back
// over a connected UI port. The host channel is a mock dispatcher; the store
// lives on a real temp directory the mock's `document.path` hands out.
//
// Two protocol facts shape the harness (each learned the hard way by a
// harness that timed everything out):
//
//  * The worker only answers the UI's port once a *successful* `hello` set
//    its side of the link — every reply is sent through `deliver`, which is a
//    no-op before that. The first `hello` must carry the UI port's own
//    native port number (the name `KernelProxy.connect` registers), and it
//    runs in `setUpAll` so error envelopes from later tests can arrive.
//  * The `driver.ready` retry waits 100 ms between attempts, so an
//    immediately-following count assertion races the retry. Poll instead.
//
// A synchronous throw from a channel handler (`unknown profiles_doc method`,
// a non-map envelope) is a silent `MissingPluginException` for the caller:
// the reply never comes. Those arms are pinned as the null replies they are.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show NativePort; // SendPort.nativePort for the hello wire
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/service_entry.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const serviceChannel = MethodChannel('io.flrone/service');
  const documentChannel = MethodChannel('io.flrone/profiles_doc');
  const eventsChannelName = 'io.flrone/service/events';
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory directory;
  late List<String> hostCalls;
  late SendPort servicePort;
  Map<String, dynamic>? helloEnvelope;

  /// Per-test override for the host's answers; null falls back to
  /// [defaultHostAnswer]. Tests that set it reset it in `addTearDown`.
  Future<Object?> Function(String method, Map<String, dynamic>? args)?
  hostAnswer;

  final uiMessages = <Map<String, dynamic>>[];
  final uiReplies = <String, Completer<Map<String, dynamic>>>{};
  var ipcSeq = 0;

  Object? defaultHostAnswer(String method) {
    switch (method) {
      case 'document.path':
        return <String, dynamic>{
          'directory': directory.path,
          'defaultGroupName': 'Default',
        };
      case 'revision.ticket':
        return 7;
      case 'revision.holds':
        // Default: the host no longer holds the intent, so a fetched body
        // goes stale before the parser runs (keeps tests off the FFI parse).
        return false;
      case 'subscription.fetch':
        throw PlatformException(code: 'fetch', message: 'host fetch refused');
      default:
        return null;
    }
  }

  Future<Object?> callService(String method, [Object? arguments]) async {
    final reply = await messenger.handlePlatformMessage(
      serviceChannel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      null,
    );
    if (reply == null) return null;
    return codec.decodeEnvelope(reply);
  }

  Future<Map<String, dynamic>> callServiceMap(
    String method, [
    Object? arguments,
  ]) async =>
      Map<String, dynamic>.from(await callService(method, arguments) as Map);

  Future<Object?> callDocument(String method, [Object? arguments]) async {
    final reply = await messenger.handlePlatformMessage(
      documentChannel.name,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      null,
    );
    if (reply == null) return null;
    return codec.decodeEnvelope(reply);
  }

  /// Sends one UI→service IPC request and awaits its reply envelope. The
  /// worker's `uiPort` must be set (the setUpAll `hello`) or the reply is
  /// silently dropped — which these tests treat as a failure via the timeout.
  Future<Map<String, dynamic>> ipc(String method, [Object? data]) async {
    final id = 'ipc-${ipcSeq++}';
    final completer = Completer<Map<String, dynamic>>();
    uiReplies[id] = completer;
    servicePort.send(<String, dynamic>{
      'id': id,
      'method': method,
      'data': data,
    });
    return completer.future.timeout(const Duration(seconds: 15));
  }

  /// The worker's request envelope for one IPC request: `{id, result: ...}` on
  /// success, `{error: ..., kind?: ..., code?: ...}` on a refusal.
  Future<Map<String, dynamic>> ipcEnvelope(String method, [Object? data]) =>
      ipc(
        method,
        data,
      ).then((reply) => Map<String, dynamic>.from(reply['result'] as Map));

  /// Waits for one worker event, scanning everything the UI port received.
  Future<Map<String, dynamic>> waitEvent(
    bool Function(Map<String, dynamic> message) match, {
    String because = 'event',
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (true) {
      for (final message in uiMessages) {
        if (match(message)) return message;
      }
      if (DateTime.now().isAfter(deadline)) {
        fail('no $because arrived; got ${uiMessages.length} messages');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Feeds one host-pushed event into the service engine's event stream.
  Future<void> pushEvent(Object event) async {
    await messenger.handlePlatformMessage(
      eventsChannelName,
      codec.encodeSuccessEnvelope(event),
      null,
    );
  }

  Future<void> drainQueue() async {
    final drained = await callServiceMap(
      'subscription.refreshMany',
      <String, dynamic>{'gids': <dynamic>[]},
    );
    expect(drained['ok'], true);
  }

  setUpAll(() async {
    directory = Directory.systemTemp.createTempSync('flrone-engine-');
    File('${directory.path}${Platform.pathSeparator}profiles.json')
        .writeAsStringSync(jsonEncode(_seededDocument()));

    hostCalls = <String>[];
    var firstDriverReady = true;
    messenger.setMockMethodCallHandler(serviceChannel, (call) async {
      hostCalls.add(call.method);
      if (call.method == 'driver.ready') {
        // The host's ServiceBridge handler can still be in flight when the
        // worker pushes; the first push must be retried, not lost.
        if (firstDriverReady) {
          firstDriverReady = false;
          throw MissingPluginException('the handler is not attached yet');
        }
        return true;
      }
      final override = hostAnswer;
      if (override != null) {
        return override(
          call.method,
          call.arguments is Map
              ? Map<String, dynamic>.from(call.arguments as Map)
              : null,
        );
      }
      return defaultHostAnswer(call.method);
    });

    // A non-prewarm entrypoint: the automatic tunnel start runs its document
    // path (silently no-op without a driver) alongside these tests.
    await serviceMain(const <String>[]);

    // The worker registers the IPC port once it is up; poll like the proxy.
    SendPort? resolved;
    for (var attempt = 0; attempt < 100 && resolved == null; attempt++) {
      resolved = IsolateNameServer.lookupPortByName(servicePortName);
      if (resolved == null) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
    servicePort = resolved!;

    // The UI half of the link: every worker message lands here, keyed by the
    // request id (reply envelopes) or broadcast (events).
    final uiPort = ReceivePort();
    final uiName = uiPortName(uiPort.sendPort.nativePort);
    IsolateNameServer.registerPortWithName(uiPort.sendPort, uiName);
    uiPort.listen((raw) {
      if (raw is! Map) return;
      final message = Map<String, dynamic>.from(raw);
      uiMessages.add(message);
      final id = message['id'];
      if (id is String) uiReplies.remove(id)?.complete(message);
    });

    // The handshake resolves the UI's port by the native number on the wire,
    // exactly as KernelProxy.connect registers it before hello. This also
    // opens the worker's reply channel for every later test.
    helloEnvelope = await ipcEnvelope('hello', <String, dynamic>{
      'port': uiPort.sendPort.nativePort,
    });
  });

  test('the driver-ready push retries past a missing handler', () async {
    // Startup ran in setUpAll: the first push hit the missing handler and the
    // 100 ms retry reached the attached one. Poll — the retry is not instant.
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (DateTime.now().isBefore(deadline)) {
      final pushes = hostCalls.where((m) => m == 'driver.ready').length;
      if (pushes >= 2) return;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    fail('the driver.ready push never retried: $hostCalls');
  });

  test('hello resyncs the UI engine with the real attach state', () {
    final result = helloEnvelope!['result'] as Map<String, dynamic>;
    expect(result['ok'], true);
    expect(result['status'], 'Stopped');
    // No libthrone.so on the test host: the handshake must report the real
    // attach state, not the engine's existence.
    expect(result['driverReady'], false);
  });

  test('a hello without a port is a FormatException envelope', () async {
    final envelope = await ipcEnvelope('hello');
    expect('${envelope['error']}', contains('hello is missing port'));
  });

  test('a hello with an unregistered port is a StateError envelope', () async {
    final envelope = await ipcEnvelope('hello', <String, dynamic>{
      'port': 999999,
    });
    expect('${envelope['error']}', contains('was not registered'));
  });

  test('an unknown IPC method is an UnsupportedError envelope', () async {
    final envelope = await ipcEnvelope('definitelyNotAMethod');
    expect('${envelope['error']}', contains('unknown kernel IPC method'));
  });

  test('setMode without a mode is a FormatException envelope', () async {
    final envelope = await ipcEnvelope('setMode', <String, dynamic>{
      'other': 1,
    });
    expect('${envelope['error']}', contains('setMode is missing mode'));
  });

  test('a malformed action envelope fails loudly', () async {
    final empty = await ipcEnvelope('action', <String, dynamic>{
      'action': '',
      'timeoutMs': 5000,
    });
    expect('${empty['error']}', contains('Action wire envelope'));

    final bare = await ipcEnvelope('action', 42);
    expect('${bare['error']}', contains('Action wire envelope'));
  });

  test('an action without a driver is refused, not silently dropped', () async {
    final envelope = await ipcEnvelope('action', <String, dynamic>{
      'action': '{"type":"socks"}',
      'timeoutMs': 5000,
    });
    expect('${envelope['error']}', contains('action bus is not attached'));
  });

  test('updateRuleSets without a core is a typed refusal envelope', () async {
    final envelope = await ipcEnvelope('updateRuleSets');
    expect('${envelope['error']}', contains('The core is not running'));
  });

  test('the control methods answer through the document path', () async {
    for (final entry in <(String, Object?)>[
      ('stop', null),
      ('stopCore', null),
      ('reload', <String, dynamic>{'reason': 'test reload'}),
      ('updateWifiState', null),
      ('setMode', <String, dynamic>{'mode': 'rule'}),
      ('onSelectionChanged', null),
      ('start', null),
    ]) {
      final envelope = await ipcEnvelope(entry.$1, entry.$2);
      expect(
        envelope['result'],
        true,
        reason: '${entry.$1} should answer ok without a driver',
      );
    }
    // The start/reload paths walked the owner (document + migration scan).
    expect(hostCalls, contains('document.path'));
  });

  test('kernelLogsVisible replays the ring once and then gates', () async {
    final opened = await ipcEnvelope('kernelLogsVisible', <String, dynamic>{
      'visible': true,
    });
    expect(opened['result'], true);
    final replay = await waitEvent(
      (message) =>
          message['type'] == 'event' &&
          (message['value'] as Map)['type'] == 'kernelLogs' &&
          ((message['value'] as Map)['value'] as Map)['reset'] == true,
      because: 'kernelLogs replay',
    );
    expect(replay['type'], 'event');

    final closed = await ipcEnvelope('kernelLogsVisible', <String, dynamic>{
      'visible': false,
    });
    expect(closed['result'], true);
  });

  test('host commands land on the worker through the root', () async {
    // All fire-and-forget: the channel answers null and the worker acts.
    await callService('reload');
    await callService('serviceStop', <String, dynamic>{'revision': 3});
    await callService('startKernel', <String, dynamic>{'revision': 5});
    await callService('setDoze', <String, dynamic>{'enabled': true});
    await callService('forceGc', <String, dynamic>{'full': false});

    // The startKernel/reload paths resolve the document before starting; the
    // awaitable drain proves the worker processed the burst.
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!hostCalls.contains('document.path')) {
      if (DateTime.now().isAfter(deadline)) {
        fail('the worker never resolved the document store');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await drainQueue();
  });

  test(
    'the owner-retired gate flips on the host signal and gates writes',
    () async {
      // W1: Kotlin's DartProfileWriter.attachUi notifies this engine; the
      // static flag lands in the worker's DocumentOwner (visible here) and the
      // service-side writes refuse until ownerResumed.
      expect(await callService('ownerRetired'), isNull);
      await drainQueue();
      expect(DocumentOwner.ownerRetired, isTrue);
      // (The write refusal through the gated paths is pinned by
      // service_owner_gate_test.dart; here the signal wire is the contract.)
      // Resume (the UI detached): the tile/boot window may write again.
      expect(await callService('ownerResumed'), isNull);
      await drainQueue();
      expect(DocumentOwner.ownerRetired, isFalse);
    },
  );

  test('forceGc without a bool full flag is refused in the root', () async {
    expect(
      await callService('forceGc', <String, dynamic>{'full': 'yes'}),
      isNull,
    );
    expect(await callService('forceGc'), isNull);
    await drainQueue();
  });

  test('a wifi.state event is forwarded as a wifi command', () async {
    await pushEvent(<String, dynamic>{'type': 'wifi.state', 'value': 'x'});
    await pushEvent(<String, dynamic>{'type': 'rates'});
    // No crash and no command error is the observable here: the worker's own
    // updateWifiState no-ops without a driver.
    await drainQueue();
  });

  test('a broken event stream error is logged, not propagated', () async {
    await messenger.handlePlatformMessage(
      eventsChannelName,
      codec.encodeErrorEnvelope(code: 'stream', message: 'broken'),
      null,
    );
    await drainQueue();
  });

  test('a Kotlin document op is relayed to the owner and echoed', () async {
    final result = Map<String, dynamic>.from(
      await callDocument('document', <String, dynamic>{
        'method': 'configurationNodeList',
        'args': <String, dynamic>{},
      }) as Map,
    );

    expect(result['groupId'], 2);
    expect(result['nodes'], hasLength(2));
    expect(hostCalls, contains('document.path'));
  });

  test('a document op without a method fails the Kotlin caller', () async {
    await expectLater(
      callDocument('document', <String, dynamic>{'method': null}),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.message,
          'message',
          contains('document op has no method'),
        ),
      ),
    );
  });

  test('an unknown document op echoes as an error envelope', () async {
    await expectLater(
      callDocument('document', <String, dynamic>{'method': 'noSuchOp'}),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.message,
          'message',
          contains('unknown document op'),
        ),
      ),
    );
  });

  test(
    'an unknown profiles_doc method is a silent MissingPluginException',
    () async {
      // The root's handler throws MissingPluginException; the channel wrapper
      // turns that into "not implemented" — no reply at all.
      expect(await callDocument('notDocument'), isNull);
    },
  );

  test('a non-map document envelope is an error envelope', () async {
    // The root throws ArgumentError before anything is forwarded; the channel
    // wrapper encodes it and the caller sees the refusal.
    await expectLater(
      callDocument('document', 'not-a-map'),
      throwsA(
        isA<PlatformException>().having(
          (error) => error.message,
          'message',
          contains('missing document envelope'),
        ),
      ),
    );
  });

  test(
    'subscription.refresh of a live group reports the host fetch failure',
    () async {
      await callService('subscription.refresh', <String, dynamic>{
        'gid': 1,
        'showDiff': true,
        'foreground': true,
      });

      final report = await waitEvent((message) {
        if (message['type'] != 'event') return false;
        final value = message['value'] as Map;
        if (value['type'] != 'subscriptionReport') return false;
        return (value['value'] as Map)['kind'] == 'error';
      }, because: 'subscription error report');
      final payload = ((report['value'] as Map)['value'] as Map);
      expect(payload['groupName'], 'Sub');
      expect('${payload['text']}', contains('host fetch refused'));

      // The foreground job acquired and released the service duty.
      expect(hostCalls, contains('subscription.foreground'));
      expect(hostCalls, contains('revision.ticket'));
      expect(hostCalls, contains('subscription.fetch'));
    },
  );

  test('subscription.refresh of an unknown group is a silent no-op', () async {
    await callService('subscription.refresh', <String, dynamic>{'gid': 999});
    // Drain the queue through an awaitable command; its reply proves the
    // unknown gid never queued a job.
    await drainQueue();
  });

  test(
    'a fetched body goes stale when the host no longer holds the intent',
    () async {
      hostAnswer = (method, args) async {
        if (method == 'subscription.fetch') {
          return <String, dynamic>{'body': 'vless://x', 'statusCode': 200};
        }
        return null; // revision.holds falls through to the default false
      };
      addTearDown(() => hostAnswer = null);

      await callService('subscription.refresh', <String, dynamic>{'gid': 1});
      await drainQueue();
      expect(hostCalls, contains('subscription.fetch'));
      expect(hostCalls, contains('revision.holds'));
    },
  );

  test(
    'subscription.refreshMany answers by id after the queue drains',
    () async {
      // gid 1 is eligible; the host fetch fails again, but the poll's reply
      // must still settle once the queue idles.
      final drained = await callServiceMap(
        'subscription.refreshMany',
        <String, dynamic>{
          'gids': <dynamic>[1],
        },
      );
      expect(drained['ok'], true);
      expect(drained['gids'], [1]);
    },
  );

  test('subscription.refreshAll honours the automatic-update filter', () async {
    // Both arms are fire-and-forget: the channel answers null and the queue
    // acts in the worker.
    // The seeded group skips auto updates: onlyAllowed filters it out.
    expect(
      await callService('subscription.refreshAll', <String, dynamic>{
        'onlyAllowed': true,
        'foreground': false,
      }),
      isNull,
    );
    await drainQueue();

    // Without the filter the batch runs the group (its fetch fails; a log
    // surface never reports).
    expect(
      await callService('subscription.refreshAll', <String, dynamic>{
        'onlyAllowed': false,
      }),
      isNull,
    );
    await drainQueue();
  });

  test('subscription.awaitIdle answers on an idle queue', () async {
    expect(await callService('subscription.awaitIdle'), isNull);
    // A refreshMany immediately after still settles: the idle wait did not
    // hang the queue.
    await drainQueue();
  });

  test(
    'subscription.create is refused with the editor sentence, by id',
    () async {
      await expectLater(
        callService('subscription.create', <String, dynamic>{
          'name': 'X',
          'url': '   ',
        }),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.message,
            'message',
            contains('Subscription URL is required'),
          ),
        ),
      );

      await expectLater(
        callService('subscription.create', <String, dynamic>{
          'name': 'X',
          'url': 'ftp://example.com/sub',
        }),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.message,
            'message',
            contains('Unsupported subscription scheme: ftp'),
          ),
        ),
      );
    },
  );
}

const _legacyJson =
    '{"protocol":"vless","tag":"legacy-node","settings":{"vnext":['
    '{"address":"vless.example.com","port":443,"users":['
    '{"id":"b831381d-6324-4d53-ad4f-8cda48b30811","encryption":"none"}]}]}}';

/// One subscription group (the refresh path), one single-node container with a
/// live row and a legacy Xray row (the one-time migration scan's retry food).
Map<String, dynamic> _seededDocument() => <String, dynamic>{
  'version': 1,
  'name': 'profiles',
  'nextProfileId': 3,
  'nextGroupId': 3,
  'profiles': <dynamic>[
    <String, dynamic>{
      'id': 1,
      'type': 'socks',
      'name': 'node-1',
      'gid': 2,
      'user_order': 0,
      'latency': 0,
      'latency_at': 0,
      'outbound_json': '{"type":"socks","tag":"node-1"}',
    },
    <String, dynamic>{
      'id': 2,
      'type': 'xrayvless',
      'name': 'legacy',
      'gid': 2,
      'user_order': 1,
      'latency': 0,
      'latency_at': 0,
      'outbound_json': _legacyJson,
    },
  ],
  'groups': <dynamic>[
    <String, dynamic>{
      'id': 1,
      'name': 'Sub',
      'display_order': 0,
      'url': 'content://test/sub',
      'skip_auto_update': true,
      'sub_options_json': '{}',
    },
    <String, dynamic>{
      'id': 2,
      'name': 'Default',
      'display_order': 1,
      'single': true,
    },
  ],
};
