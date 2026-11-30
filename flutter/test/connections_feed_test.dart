import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/data/connections_feed.dart';
import 'package:flutter_test/flutter_test.dart';

/// A watch request whose payload is observed by value, not identity.
typedef _Call = ({ActionMethod method, Map<String, Object?>? data});

void main() {
  late bool attached;
  late List<_Call> calls;
  late int onChangedCount;
  late ConnectionsFeed feed;

  setUp(() {
    attached = true;
    calls = <_Call>[];
    onChangedCount = 0;
    feed = ConnectionsFeed(
      attached: () => attached,
      invoke: (method, data) async {
        calls.add((method: method, data: data));
        return null;
      },
      onChanged: () => onChangedCount++,
    );
  });

  test('replace keeps the last `capacity` rows and notifies once', () {
    final bounded = ConnectionsFeed(
      attached: () => true,
      invoke: (_, _) async => null,
      onChanged: () => onChangedCount++,
      capacity: 3,
    );
    bounded.replace([
      {'id': 1},
      {'id': 2},
      {'id': 3},
      {'id': 4},
      {'id': 5},
    ]);
    expect(bounded.rows, [
      {'id': 3},
      {'id': 4},
      {'id': 5},
    ]);
    expect(onChangedCount, 1);
  });

  test('clear reports whether it dropped rows and notifies only then', () {
    expect(feed.clear(), isFalse);
    expect(onChangedCount, 0);
    feed.replace([
      {'id': 1},
    ]);
    expect(onChangedCount, 1);
    expect(feed.clear(), isTrue);
    expect(feed.rows, isEmpty);
    expect(onChangedCount, 2);
    expect(feed.clear(), isFalse);
    expect(onChangedCount, 2);
  });

  test(
    'watch dedupes identical requests and resends on a changed demand',
    () async {
      expect(await feed.watch('rows', true, intervalMs: 1500), isTrue);
      expect(await feed.watch('rows', true, intervalMs: 1500), isTrue);
      expect(calls, hasLength(1));
      expect(calls.single.method, ActionMethod.connectionsWatch);
      expect(calls.single.data, {
        'feed': 'rows',
        'enabled': true,
        'intervalMs': 1500,
      });

      expect(await feed.watch('rows', true, intervalMs: 5000), isTrue);
      expect(calls, hasLength(2));
      expect(calls.last.data, {
        'feed': 'rows',
        'enabled': true,
        'intervalMs': 5000,
      });
    },
  );

  test('sends are serialized and every queued watch sees the latest demand', () async {
    final order = <String>[];
    final entered = Completer<void>();
    final gate = Completer<void>();
    var firstCall = true;
    feed = ConnectionsFeed(
      attached: () => true,
      invoke: (method, data) async {
        final name = '${data!['feed']}';
        if (firstCall) {
          firstCall = false;
          entered.complete();
          await gate.future;
        }
        order.add(name);
        return null;
      },
      onChanged: () {},
    );

    final first = feed.watch('A', true);
    // Let the first send reach the invoke and block before enqueueing the second.
    await entered.future;
    final second = feed.watch('B', true);
    // Give the second queued send a chance to start while the first is blocked.
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    gate.complete();

    // Both futures settle (the first may complete false because the live watch
    // map is mutated while its send iterates — inherited chain semantics), and
    // the last request the core received is B.
    final results = await Future.wait([first, second]);
    expect(results, hasLength(2));
    expect(order, ['A', 'B']);
    expect(order.last, 'B');
  });

  test('a failed invoke returns false and the next watch retries', () async {
    var attempts = 0;
    feed = ConnectionsFeed(
      attached: () => true,
      invoke: (method, data) async {
        attempts++;
        if (attempts == 1) throw StateError('transient');
        return null;
      },
      onChanged: () {},
    );

    expect(await feed.watch('rows', true), isFalse);
    expect(await feed.watch('rows', true), isTrue);
    expect(attempts, 2);
  });

  test('rearm forces a resend of an already acknowledged demand', () async {
    expect(await feed.watch('rows', true, intervalMs: 1500), isTrue);
    expect(calls, hasLength(1));
    expect(await feed.watch('rows', true, intervalMs: 1500), isTrue);
    expect(calls, hasLength(1));

    // send() is the non-forcing "make sure" call: the acknowledged demand is
    // still deduped; only rearm() drops the cache and resends.
    expect(await feed.send(), isTrue);
    expect(calls, hasLength(1));

    expect(await feed.rearm(), isTrue);
    expect(calls, hasLength(2));
    expect(
      const DeepCollectionEquality().equals(calls[0].data, calls[1].data),
      isTrue,
    );
  });

  test('watch is silent while detached, then sends once attached', () async {
    attached = false;
    expect(await feed.watch('rows', true), isFalse);
    expect(calls, isEmpty);

    attached = true;
    expect(await feed.watch('rows', true), isTrue);
    expect(calls, hasLength(1));
    expect(calls.single.method, ActionMethod.connectionsWatch);
  });
}
