import 'dart:async';

import 'package:flrone/data/configuration_stats_cache.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('one in-flight read per id, shared by every caller', () async {
    var reads = 0;
    final gate = Completer<Map<String, dynamic>>();
    final cache = ConfigurationStatsCache(
      read: (id) {
        reads++;
        return gate.future;
      },
    );

    final first = cache.stats(7);
    final second = cache.stats(7);
    expect(identical(first, second), isTrue);
    expect(reads, 1);

    gate.complete({'id': 7});
    expect(await first, {'id': 7});
    // A completed read stays cached until clear().
    expect(await cache.stats(7), {'id': 7});
    expect(reads, 1);
  });

  test('different ids read independently', () async {
    final reads = <int>[];
    final cache = ConfigurationStatsCache(
      read: (id) async {
        reads.add(id);
        return {'id': id};
      },
    );
    expect(await cache.stats(1), {'id': 1});
    expect(await cache.stats(2), {'id': 2});
    expect(reads, [1, 2]);
  });

  test('a failed read is evicted and the next caller retries', () async {
    var reads = 0;
    final cache = ConfigurationStatsCache(
      read: (id) async {
        reads++;
        if (reads == 1) throw StateError('transient');
        return {'id': id};
      },
    );

    await expectLater(cache.stats(7), throwsStateError);
    final retried = await cache.stats(7);
    expect(retried, {'id': 7});
    expect(reads, 2);
  });

  test('clear drops a completed read so the next one reparses', () async {
    var reads = 0;
    final cache = ConfigurationStatsCache(
      read: (id) async {
        reads++;
        return {'id': id, 'read': reads};
      },
    );
    expect(await cache.stats(7), {'id': 7, 'read': 1});
    cache.clear();
    expect(await cache.stats(7), {'id': 7, 'read': 2});
    expect(reads, 2);
  });
}
