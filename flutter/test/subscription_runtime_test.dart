// W1 follow-up: the subscription runtime (`subscription_runtime.dart`) hosts
// the queue in whatever engine owns `documents/profiles.json`. These tests pin
// the extracted wiring against the same fake surfaces the service-entry tests
// use:
//
//  * refresh/create/queue/report parity with the old inline service wiring —
//    the same wire events, the same host-call sequence (fetch, revision
//    tickets, foreground hold, data.refresh), the same store writes;
//  * the runtime writes through the store it was handed (the owner's), never
//    through a service-side second writer;
//  * the queue idles and the runtime disposes cleanly.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io show Platform;

import 'package:flrone/core/action.dart' show ActionMethod;
import 'package:flrone/data/configuration_store.dart'
    show ConfigurationStore, MemoryConfigurationStoreFs;
import 'package:flrone/services/subscription_refresh.dart'
    show SubscriptionRefreshService;
import 'package:flrone/services/subscription_runtime.dart';
import 'package:flrone/services/subscription_transport.dart'
    show SubscriptionTransportException;
import 'package:flutter_test/flutter_test.dart';

class _Harness {
  _Harness({
    this.hangFetch = false,
    Duration? deadline,
  }) : fetchDeadline =
           deadline ?? SubscriptionRefreshService.defaultFetchDeadline {
    fs.externalWrite(path, jsonEncode(_seededDocument()));
    store = ConfigurationStore(path: path, fs: fs);
    runtime = SubscriptionRuntime(
      host: (method, [args]) async {
        hostCalls.add(method);
        switch (method) {
          case 'subscription.fetch':
            fetchCalls.add(Map<String, dynamic>.from(args ?? {}));
            // A host that accepts the call but never replies.
            if (hangFetch) return Completer<dynamic>().future;
            return fetchAnswer;
          case 'revision.ticket':
            return 7;
          case 'revision.holds':
            return true;
          case 'subscription.foreground':
            foregroundCalls.add((args?['active'] ?? false) == true);
            return null;
          case 'data.refresh':
            return null;
        }
        throw StateError('unexpected host call: $method');
      },
      storeOf: () async {
        storeLookups++;
        return store;
      },
      emit: (type, value) =>
          events.add(<String, dynamic>{'type': type, 'value': value}),
      actionInvoke: (method, data) async {
        actionCalls.add(method.name);
        if (method == ActionMethod.profileImport) {
          return <String, dynamic>{
            'nodes': [
              <String, dynamic>{
                'type': 'socks',
                'name': 'A',
                'json': '{"server":"1.1.1.1","server_port":1080,"tag":"A","type":"socks"}',
                'identity': '{"server":"1.1.1.1","server_port":1080}',
              },
            ],
            'supported': true,
            'reason': '',
            'skipped': 0,
          };
        }
        return <String, dynamic>{'supported': true, 'identity': '{}'};
      },
      fetchDeadline: fetchDeadline,
    );
  }

  static final String path =
      '/app/files/documents${io.Platform.pathSeparator}profiles.json';

  /// When true the host seam accepts `subscription.fetch` but never replies.
  final bool hangFetch;

  /// The runtime's (and the refresh service's) fetch deadline.
  final Duration fetchDeadline;

  final fs = MemoryConfigurationStoreFs();
  late final ConfigurationStore store;
  late final SubscriptionRuntime runtime;
  final hostCalls = <String>[];
  final fetchCalls = <Map<String, dynamic>>[];
  final foregroundCalls = <bool>[];
  final actionCalls = <String>[];
  final events = <Map<String, dynamic>>[];
  int storeLookups = 0;

  Object? fetchAnswer = <String, dynamic>{
    'supported': true,
    'body': 'vless://x',
    'error': null,
    'headers': <String, String>{},
    'finalUrl': '',
    'statusCode': 200,
    'fileName': '',
    'contentDisposition': '',
    'metadata': <String, dynamic>{},
  };

  Map<String, dynamic> get document =>
      jsonDecode(fs.files[path]!) as Map<String, dynamic>;

  Map<String, dynamic> event(String type) => events
      .where((entry) => entry['type'] == type)
      .map((entry) => Map<String, dynamic>.from(entry['value'] as Map))
      .last;
}

Map<String, dynamic> _seededDocument() => <String, dynamic>{
  'version': 1,
  'name': 'profiles',
  'nextProfileId': 2,
  'nextGroupId': 2,
  'profiles': <dynamic>[],
  'groups': <dynamic>[
    <String, dynamic>{
      'id': 1,
      'name': 'Sub',
      'display_order': 0,
      'url': 'content://test/sub',
      'sub_options_json': '{}',
    },
  ],
};

void main() {
  late _Harness h;

  setUp(() {
    h = _Harness();
  });

  tearDown(() async {
    await h.runtime.dispose();
  });

  group('SubscriptionRuntime (W1 UI-hosted queue wiring)', () {
    test(
      'refresh runs the full data path and emits the service wire events',
      () async {
        final accepted = await h.runtime.refresh(1);
        expect(accepted, isTrue);
        await h.runtime.awaitIdle();

        // The old service wiring's host sequence, unchanged: the fetch, the
        // intent ticket, the newest-intent check, the foreground hold and the
        // catalog invalidation all crossed the host seam.
        expect(
          h.hostCalls,
          containsAll(<String>[
            'subscription.fetch',
            'revision.ticket',
            'revision.holds',
            'subscription.foreground',
            'data.refresh',
          ]),
        );
        // The parser went through the Go action bus.
        expect(h.actionCalls, contains(ActionMethod.profileImport.name));
        // The applied refresh pushed the same report the service engine's
        // events fed (a log-surface refresh reports status, not a popup).
        final reports = h.events
            .where((entry) => entry['type'] == 'subscriptionReport')
            .toList();
        expect(reports, isNotEmpty);
        // The document was written through the handed store (the owner's).
        expect(h.document['profiles'], hasLength(1));
        expect((h.document['profiles'] as List).first['name'], 'A');
        // And the queue drained back to idle.
        expect(h.event('subscriptionState')['gid'], 1);
        expect(h.event('subscriptionState')['state'], 0);
      },
    );

    test(
      'create fetches, validates and allocates the group in one store',
      () async {
        h.fetchAnswer = <String, dynamic>{
          'supported': true,
          'body': 'socks://example.test',
          'error': null,
          'headers': <String, String>{},
          'finalUrl': '',
          'statusCode': 200,
          'fileName': '',
          'contentDisposition': '',
          'metadata': <String, dynamic>{},
        };
        final result = await h.runtime.create(<String, dynamic>{
          'name': 'Created',
          'url': 'content://test/new',
          'subOptionsJson': '{}',
          'autoUpdate': true,
          'foreground': true,
        });

        expect(result['ok'], true);
        final gid = result['gid'] as int;
        expect(gid, greaterThan(0));
        // One document, both writers converge: the seeded group and the created
        // group sit in the same store the owner resolves.
        final names = (h.document['groups'] as List)
            .map((group) => (group as Map)['name'])
            .toList();
        expect(names, containsAll(<String>['Sub', 'Created']));
        // The create's fetch rode the same host seam (with gid 0 for a create).
        expect(h.fetchCalls.single['gid'], 0);
        // The create does NOT take the foreground hold: it never goes through
        // the queue (a create already fetched and applied its body — re-queuing
        // would download it a second time), so no foreground job is started.
        expect(h.foregroundCalls, isEmpty);
      },
    );

    test(
      'refreshMany answers after the queue idles (the poller contract)',
      () async {
        await h.runtime.refreshMany(<int>[1], foreground: false);
        // No foreground hold for a background poll.
        expect(h.foregroundCalls.where((active) => active), isEmpty);
        // The group was refreshed through the store.
        expect(h.document['profiles'], hasLength(1));
      },
    );

    test(
      'a host fetch failure surfaces as an error report, not a crash',
      () async {
        h.fetchAnswer = <String, dynamic>{
          'supported': true,
          'body': '',
          'error': 'host fetch refused',
          'headers': <String, String>{},
          'finalUrl': '',
          'statusCode': 0,
          'fileName': '',
          'contentDisposition': '',
          'metadata': <String, dynamic>{},
        };
        expect(await h.runtime.refresh(1), isTrue);
        await h.runtime.awaitIdle();
        final report = h.event('subscriptionReport');
        expect(report['kind'], 'error');
        expect('${report['text']}', contains('host fetch refused'));
        // The document was not touched by the failed refresh.
        expect(h.document['profiles'], isEmpty);
      },
    );

    test('an ineligible group never reaches the queue', () async {
      expect(await h.runtime.refresh(999), isFalse);
      expect(h.hostCalls, isNot(contains('subscription.fetch')));
    });

    test('dispose cancels the queue', () async {
      await h.runtime.refresh(1, showDiff: false, foreground: false);
      await h.runtime.dispose();
      // A disposed queue refuses new work instead of racing a torn-down host.
      expect(await h.runtime.refresh(1), isFalse);
    });

    test(
      'a hung host fetch is bounded by the fetch deadline',
      () async {
        h = _Harness(hangFetch: true, deadline: const Duration(milliseconds: 50));
        final watch = Stopwatch()..start();
        await expectLater(
          h.runtime.hostSubscriptionFetch(
            'content://test/sub',
            subOptionsJson: '{}',
          ),
          throwsA(
            isA<SubscriptionTransportException>().having(
              (error) => error.message,
              'message',
              contains('timed out'),
            ),
          ),
        );
        watch.stop();
        expect(watch.elapsedMilliseconds, lessThan(1000));
      },
    );

    test(
      'a hung host fetch settles the queue, and dispose stays fast',
      () async {
        h = _Harness(hangFetch: true, deadline: const Duration(milliseconds: 50));
        final watch = Stopwatch()..start();
        expect(await h.runtime.refresh(1, foreground: false), isTrue);
        // Completes only because the fetch deadline settled the hung job; on
        // unfixed code this hangs past any reasonable timeout.
        await h.runtime.awaitIdle();
        final report = h.event('subscriptionReport');
        expect(report['kind'], 'error');
        expect('${report['text']}', contains('timed out'));
        // The failed refresh touched no document.
        expect(h.document['profiles'], isEmpty);
        // dispose() no longer depends on its 2 s awaitIdle fallback alone.
        await h.runtime.dispose();
        watch.stop();
        expect(watch.elapsedMilliseconds, lessThan(2000));
        // After dispose every host/store touch fails.
        await expectLater(
          h.runtime.hostSubscriptionFetch(
            'content://test/sub',
            subOptionsJson: '{}',
          ),
          throwsStateError,
        );
      },
    );

    test(
      'FD-13: concurrent subscriptionService calls share one instance',
      () async {
        final first = h.runtime.subscriptionService();
        final second = h.runtime.subscriptionService();
        final a = await first;
        final b = await second;
        expect(identical(a, b), isTrue);
        expect(h.storeLookups, 1, reason: 'one store acquisition, one service');
      },
    );

    test(
      'FD-05: a disposed runtime refuses service creation (fail fast)',
      () async {
        await h.runtime.dispose();
        await expectLater(
          h.runtime.subscriptionService(),
          throwsStateError,
        );
      },
    );

    test(
      'FD-07: a queued refresh is "already queued", not "no such subscription"',
      () async {
        h = _Harness(hangFetch: true);
        expect(await h.runtime.refresh(1, foreground: false), isTrue);
        // The first job holds the queue (its host fetch never replies); the
        // second request for the same gid hits the per-gid dedupe.
        expect(await h.runtime.refresh(1, foreground: false), isFalse);
        expect(h.runtime.isSubscriptionQueued(1), isTrue);
        expect(h.runtime.isSubscriptionQueued(999), isFalse);
      },
    );
  });
}
