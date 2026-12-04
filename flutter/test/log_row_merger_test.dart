import 'package:flrone/box.dart' show Json;
import 'package:flrone/pages/logs_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// Characterisation tests for [LogRowMerger]'s tail adoption: what the merger
/// keeps, rebuilds and appends for every way a tail can move between batches
/// (append, identical re-emit, ring trim, clear, whole-list replace). They pin
/// the current behaviour — retained rows keep their [LogRow] identity, a
/// re-fetched snapshot never duplicates — so an adoption fast path can be
/// judged against exactly what the slow path did.
Json _entry(int seq, int millis, {String level = 'info', String? message}) => {
  'seq': seq,
  'receivedAt': millis,
  'level': level,
  'message': message ?? 'row $seq',
};

List<Json> _tail(
  int count, {
  required int startSeq,
  required int startMillis,
}) => [for (var i = 0; i < count; i++) _entry(startSeq + i, startMillis + i)];

void main() {
  test('first fill materialises both tails in (millis, seq) order', () {
    final merger = LogRowMerger();
    final rows = merger.merge(
      _tail(3, startSeq: 1, startMillis: 1000),
      _tail(3, startSeq: 10, startMillis: 1000),
    );
    expect(rows.map((row) => row.seq), hasLength(6));
    // Interleaved by millis; ties fall to seq.
    expect(rows.map((row) => row.seq), [1, 10, 2, 11, 3, 12]);
  });

  test('a pure append retains row identity and materialises only new rows', () {
    final merger = LogRowMerger();
    final logs = [_entry(1, 1000), _entry(4, 4000)];
    final logcat = [_entry(2, 2000)];
    final first = merger.merge(logs, logcat);
    final retained = List<LogRow>.of(first);

    final second = merger.merge([
      ...logs,
      _entry(5, 5000),
      _entry(6, 6000),
    ], logcat);
    expect(second.map((row) => row.seq), [1, 2, 4, 5, 6]);
    for (var i = 0; i < retained.length; i++) {
      expect(
        identical(second[i], retained[i]),
        isTrue,
        reason: 'row ${retained[i].seq} must not be rematerialised',
      );
    }
    // New rows carry the new entries' payloads.
    expect(second.last.seq, 6);
    expect(second[3].seq, 5);
  });

  test('an identical snapshot produces no duplicates', () {
    final merger = LogRowMerger();
    final logs = _tail(4, startSeq: 1, startMillis: 1000);
    final logcat = _tail(4, startSeq: 10, startMillis: 1000);
    final first = merger.merge(logs, logcat);
    // The very same list objects re-emitted (FixedList's stable snapshot).
    final second = merger.merge(logs, logcat);
    expect(second, hasLength(first.length));
    expect(
      identical(second.first, first.first),
      isTrue,
      reason: 'an unchanged tail must keep its rows',
    );
    // A re-fetched snapshot in a fresh list with the same row identities
    // (the replaceAll paths rebuild the list around retained entries).
    final refetched = [...logs];
    final third = merger.merge(refetched, logcat);
    expect(third, hasLength(first.length));
    expect(identical(third.first, first.first), isTrue);
  });

  test('a ring trim that drops the old first rebuilds the tail', () {
    final merger = LogRowMerger();
    final logs = [
      _entry(1, 1000, message: 'oldest'),
      _entry(2, 2000, message: 'kept'),
      _entry(3, 3000, message: 'newest'),
    ];
    final logcat = <Json>[];
    final first = merger.merge(logs, logcat);
    // The ring overflowed: the old first row fell off the front.
    final second = merger.merge(logs.sublist(1), logcat);
    expect(second.map((row) => row.message), ['kept', 'newest']);
    expect(
      identical(second.first, first[1]),
      isFalse,
      reason: 'a rebuild materialises fresh rows for the retained entries',
    );
  });

  test('a clear empties the merged rows and the next fill starts fresh', () {
    final merger = LogRowMerger();
    merger.merge(_tail(5, startSeq: 1, startMillis: 1000), <Json>[]);
    expect(merger.merge(const [], const []), isEmpty);
    final refilled = merger.merge(
      _tail(2, startSeq: 100, startMillis: 9000),
      <Json>[],
    );
    expect(refilled.map((row) => row.seq), [100, 101]);
  });

  test(
    'a replaceAll keeping the old rows as a prefix appends only the suffix',
    () {
      final merger = LogRowMerger();
      final logs = [_entry(1, 1000), _entry(2, 2000)];
      final logcat = <Json>[];
      final first = merger.merge(logs, logcat);

      // A whole-list replace (the channel-tail path) around retained entries.
      final replaced = [...logs, _entry(3, 3000), _entry(4, 4000)];
      final second = merger.merge(replaced, logcat);
      expect(second.map((row) => row.seq), [1, 2, 3, 4]);
      expect(identical(second[0], first[0]), isTrue);
      expect(identical(second[1], first[1]), isTrue);
    },
  );

  test('a replaceAll with a changed prefix rebuilds the tail', () {
    final merger = LogRowMerger();
    final logs = [_entry(1, 1000, message: 'dropped'), _entry(2, 2000)];
    final logcat = <Json>[];
    final first = merger.merge(logs, logcat);
    // The old first entry no longer appears anywhere in the new list.
    final replaced = [
      _entry(9, 500, message: 'inserted head'),
      _entry(2, 2000),
    ];
    final second = merger.merge(replaced, logcat);
    expect(second.map((row) => row.message), ['inserted head', 'row 2']);
    expect(
      identical(second.last, first.last),
      isFalse,
      reason: 'a rebuild rematerialises every row, including entry 2',
    );
  });

  test('an entry inserted before the old first drops that first row (pinned trim quirk)', () {
    // The identity search reads the old first's offset as a trim count, so
    // its row is evicted even though the entry is still in the list, and the
    // new entry is materialised after the retained rows (the tail's row list
    // is no longer in compare order). Pinned as-is: the fast path must fall
    // back to the same behaviour.
    final merger = LogRowMerger();
    final logs = [_entry(1, 1000), _entry(3, 3000)];
    merger.merge(logs, <Json>[]);
    final result = merger.merge([_entry(2, 2000), ...logs], <Json>[]);
    expect(result.map((row) => row.seq), [3, 2]);
  });

  test('alternating logs and logcat updates keep both tails incremental', () {
    final merger = LogRowMerger();
    final logs = [_entry(1, 1000), _entry(3, 3000)];
    final logcat = [_entry(2, 2000), _entry(4, 4000)];
    var rows = merger.merge(logs, logcat);
    expect(rows.map((row) => row.seq), [1, 2, 3, 4]);

    // Logs only.
    final logsBatch2 = [...logs, _entry(5, 5000)];
    rows = merger.merge(logsBatch2, logcat);
    expect(rows.map((row) => row.seq), [1, 2, 3, 4, 5]);

    // Logcat only.
    final catBatch2 = [...logcat, _entry(6, 6000)];
    rows = merger.merge(logsBatch2, catBatch2);
    expect(rows.map((row) => row.seq), [1, 2, 3, 4, 5, 6]);

    // Both at once.
    rows = merger.merge(
      [...logsBatch2, _entry(8, 8000)],
      [...catBatch2, _entry(7, 7000)],
    );
    expect(rows.map((row) => row.seq), [1, 2, 3, 4, 5, 6, 7, 8]);
  });

  test('merge order is millis first, seq breaking ties', () {
    // Each tail arrives in producer order (the merger linear-merges the two
    // pre-ordered tails rather than sorting them on a fill).
    final merger = LogRowMerger();
    final rows = merger.merge(
      [
        _entry(2, 1000, message: 'tie, mid seq'),
        _entry(5, 2000, message: 'later millis'),
      ],
      [
        _entry(1, 1000, message: 'tie, smallest seq'),
        _entry(3, 1000, message: 'tie, larger seq'),
        _entry(4, 2000, message: 'tie at later millis'),
      ],
    );
    expect(rows.map((row) => row.seq), [1, 2, 3, 4, 5]);
  });
}
