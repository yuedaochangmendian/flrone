import 'dart:async';
import 'dart:io';

import 'package:flrone/services/connectivity_checker.dart';
import 'package:flrone/services/connectivity_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Controllable checker: each check blocks until the test releases it.
class _GatedChecker extends ConnectivityChecker {
  final Map<String, Completer<MediaUnlockResult>> gates = {};
  final List<String> started = [];

  @override
  Future<MediaUnlockResult> check(String id) {
    started.add(id);
    final completer = Completer<MediaUnlockResult>();
    gates[id] = completer;
    return completer.future;
  }

  void complete(
    String id, {
    MediaUnlockStatus status = MediaUnlockStatus.unlocked,
  }) {
    gates
        .remove(id)!
        .complete(MediaUnlockResult(status, region: 'US', latencyMs: 10));
  }
}

void main() {
  test('region normalisation follows the reference mapping', () {
    expect(normalizeRegion('US'), 'US');
    expect(normalizeRegion('us'), 'US');
    expect(normalizeRegion('CHN'), 'CN');
    expect(normalizeRegion('HKG'), 'HK');
    expect(normalizeRegion('USA'), 'US');
    expect(normalizeRegion(''), isNull);
    expect(normalizeRegion(null), isNull);
  });

  test('service ids are unique and lookups resolve', () {
    final ids = connectivityServices.map((service) => service.id).toSet();
    expect(ids.length, connectivityServices.length);
    for (final service in connectivityServices) {
      expect(connectivityService(service.id), same(service));
      expect(service.asset, 'assets/images/platforms/${service.id}.svg');
    }
    expect(connectivityService('missing'), isNull);
  });

  test('status classification follows the reference semantics', () {
    expect(
      const ConnectivityResult(status: ConnectivityStatus.completed)
          .isCompleted,
      isTrue,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.limited).isCompleted,
      isTrue,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.blocked).isBlocked,
      isTrue,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.flagged).isBlocked,
      isTrue,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.failed).isBlocked,
      isTrue,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.failed).isCompleted,
      isFalse,
    );
    expect(
      const ConnectivityResult(status: ConnectivityStatus.completed).isBlocked,
      isFalse,
    );
  });

  test('unknown service ids fail without a network call', () async {
    final result = await ConnectivityChecker().check('not-a-service');
    expect(result.status, MediaUnlockStatus.failed);
    expect(result.error, 'unknown service');
  });

  test('more-streaming services are exactly the HK four', () {
    expect(connectivityMoreStreaming, {'mytvsuper', 'viutv', 'hoytv', 'rthk'});
    for (final id in connectivityMoreStreaming) {
      expect(connectivityService(id), isNotNull);
    }
  });

  test('runOne queues behind an in-flight sweep without clearing its testing set', () async {
    final checker = _GatedChecker();
    final store = ConnectivityStore(checker: checker);
    // Capture state right after the sweep settles, before the queued retry starts.
    bool sweepSettledCleanly = false;
    void listen() {
      if (!store.running &&
          store.testing.isEmpty &&
          store.results.keys.toSet().containsAll(['openai', 'claude'])) {
        sweepSettledCleanly = true;
      }
    }

    store.addListener(listen);
    // A two-service sweep; concurrency is 8, so both checks are in flight.
    final sweep = store.runAll(ids: ['openai', 'claude']);
    await Future<void>.delayed(Duration.zero);
    expect(checker.started, unorderedEquals(['openai', 'claude']));
    expect(store.running, isTrue);
    expect(store.testing, {'openai', 'claude'});

    // A retry arrives while the sweep is in flight. It must not start its probe
    // until the sweep finishes, nor clear running/testing out of band.
    final retry = store.runOne('openai');
    await Future<void>.delayed(Duration.zero);
    expect(
      checker.started,
      unorderedEquals(['openai', 'claude']),
      reason: 'runOne must wait for the sweep instead of interleaving',
    );

    checker.complete('openai');
    checker.complete('claude');
    await sweep;
    await Future<void>.delayed(
      const Duration(milliseconds: 120),
    ); // 100 ms coalescing timer
    store.removeListener(listen);
    // At the boundary the sweep had settled: no pending testing ids, results kept.
    expect(sweepSettledCleanly, isTrue);
    expect(store.results.keys.toSet(), unorderedEquals(['openai', 'claude']));

    // The retry probe has now started (after the sweep) and replaces its row.
    expect(checker.started, ['openai', 'claude', 'openai']);
    checker.complete('openai', status: MediaUnlockStatus.blocked);
    await retry;
    expect(store.results['openai']!.status, ConnectivityStatus.blocked);
    expect(store.results['claude']!.status, ConnectivityStatus.completed);
    expect(store.running, isFalse);
    expect(store.testing, isEmpty);
    expect(store.testedAt, isNotNull);
  });

  test(
    'a forced sweep and a retry keep state consistent in queue order',
    () async {
      final checker = _GatedChecker();
      final store = ConnectivityStore(checker: checker);
      final retry = store.runOne('openai');
      await Future<void>.delayed(Duration.zero);
      expect(checker.started, ['openai']);
      checker.complete('openai');
      await retry;
      final sweep = store.runAll(ids: ['claude']);
      await Future<void>.delayed(Duration.zero);
      checker.complete('claude');
      await sweep;
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(store.running, isFalse);
      expect(store.testing, isEmpty);
      expect(store.results.keys, containsAll(['openai', 'claude']));
    },
  );

  group('TTL and ensureFresh', () {
    test('a fresh result is not re-probed; an expired one is', () async {
      final checker = _CountingChecker();
      final store = ConnectivityStore(checker: checker, autoProbe: true);
      addTearDown(store.dispose);

      await store.ensureFresh(ids: ['openai']);
      expect(checker.calls['openai'], 1);
      expect(store.isFresh('openai'), isTrue);

      // Within the TTL the row is served from cache: no second probe.
      await store.ensureFresh(ids: ['openai']);
      expect(checker.calls['openai'], 1);

      // A zero maxAge marks it stale immediately, so the next call refreshes it.
      await store.ensureFresh(ids: ['openai'], maxAge: Duration.zero);
      expect(checker.calls['openai'], 2);
    });

    test('concurrent ensureFresh calls probe each id once (no storm)', () async {
      final checker = _CountingChecker();
      final store = ConnectivityStore(checker: checker, autoProbe: true);
      addTearDown(store.dispose);

      // Fire several overlapping warmups before any finishes; the serial queue
      // must let only the first probe, and the rest see fresh results.
      await Future.wait([
        store.ensureFresh(ids: ['openai', 'claude']),
        store.ensureFresh(ids: ['openai', 'claude']),
        store.ensureFresh(ids: ['openai', 'claude']),
      ]);
      expect(checker.calls['openai'], 1);
      expect(checker.calls['claude'], 1);
    });

    test('force re-probes even a fresh row', () async {
      final checker = _CountingChecker();
      final store = ConnectivityStore(checker: checker, autoProbe: true);
      addTearDown(store.dispose);

      await store.ensureFresh(ids: ['openai']);
      expect(checker.calls['openai'], 1);
      await store.ensureFresh(ids: ['openai'], force: true);
      expect(checker.calls['openai'], 2);
    });

    test(
      'autoProbe=false leaves ensureFresh inert, manual runAll still works',
      () async {
        final checker = _CountingChecker();
        final store = ConnectivityStore(checker: checker, autoProbe: false);
        addTearDown(store.dispose);

        await store.ensureFresh(ids: ['openai']);
        expect(checker.calls['openai'], isNull);

        await store.runAll(ids: ['openai']);
        expect(checker.calls['openai'], 1);
      },
    );

    test('a thrown probe is swallowed by ensureFresh', () async {
      final store = ConnectivityStore(
        checker: _ThrowingChecker(),
        autoProbe: true,
      );
      addTearDown(store.dispose);
      await expectLater(store.ensureFresh(ids: ['openai']), completes);
    });

    test(
      'per-service notifiers update only when their own result lands',
      () async {
        final checker = _CountingChecker();
        final store = ConnectivityStore(checker: checker, autoProbe: true);
        addTearDown(store.dispose);

        var openaiNotifies = 0;
        var claudeNotifies = 0;
        store.resultListenable('openai').addListener(() => openaiNotifies++);
        store.resultListenable('claude').addListener(() => claudeNotifies++);

        await store.runAll(ids: ['openai']);
        expect(openaiNotifies, 1);
        expect(claudeNotifies, 0);
      },
    );
  });

  test(
    'a throwing probe neither wedges the store nor blocks its retry',
    () async {
      final checker = _ThrowOnceChecker();
      final store = ConnectivityStore(checker: checker, autoProbe: true);
      addTearDown(store.dispose);

      // ensureFresh swallows the error by contract, but the sweep itself
      // still has to settle: a stuck `running` disables the refresh button
      // and a stuck testing id keeps ensureFresh from ever retrying.
      await store.ensureFresh(ids: ['openai']);
      expect(store.running, isFalse);
      expect(store.testing, isEmpty);

      await store.ensureFresh(ids: ['openai']);
      expect(checker.calls, 2, reason: 'the retry must not be suppressed');
      expect(store.results['openai']!.status, ConnectivityStatus.completed);
    },
  );

  group('shared HttpClient', () {
    test(
      'one checker exposes a single reused client and dispose renews it',
      () {
        final checker = ConnectivityChecker();
        final first = checker.client;
        expect(identical(first, checker.client), isTrue);
        checker.dispose();
        final second = checker.client;
        expect(identical(first, second), isFalse);
        checker.dispose();
      },
    );

    test(
      'an injected client is reused across sends, not closed per request',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) {
          request.response.statusCode = 200;
          request.response.write('ok');
          unawaited(request.response.close());
        });
        final injected = HttpClient();
        final checker = ConnectivityChecker(client: injected);
        addTearDown(checker.dispose);
        expect(identical(checker.client, injected), isTrue);

        final url = 'http://127.0.0.1:${server.port}/';
        expect(await checker.probeStatusForTest(url), 200);
        expect(await checker.probeStatusForTest(url), 200);
        // Both sends used the same client; `send` never closed it (a closed
        // client would make the second probe throw and the identity change).
        expect(identical(checker.client, injected), isTrue);
      },
    );
  });
}

/// Immediate checker that records how many times each id was probed.
class _CountingChecker extends ConnectivityChecker {
  final Map<String, int> calls = {};

  @override
  Future<MediaUnlockResult> check(String id) async {
    calls.update(id, (count) => count + 1, ifAbsent: () => 1);
    return const MediaUnlockResult(MediaUnlockStatus.unlocked, latencyMs: 8);
  }
}

class _ThrowingChecker extends ConnectivityChecker {
  @override
  Future<MediaUnlockResult> check(String id) async {
    throw Exception('boom');
  }
}

/// Throws on its first probe, then answers: one bad check must not leave the
/// store's busy flag set and its testing set permanently occupied.
class _ThrowOnceChecker extends ConnectivityChecker {
  int calls = 0;
  @override
  Future<MediaUnlockResult> check(String id) async {
    calls++;
    if (calls == 1) throw Exception('boom');
    return const MediaUnlockResult(MediaUnlockStatus.unlocked, latencyMs: 8);
  }
}
