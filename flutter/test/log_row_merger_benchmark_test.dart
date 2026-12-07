import 'dart:math';

import 'package:flrone/box.dart' show Json;
import 'package:flrone/pages/logs_page.dart';
import 'package:flutter_test/flutter_test.dart';

/// Timing comparison for [LogRowMerger]'s tail adoption. It prints the per-batch
/// cost of the production merger next to a baseline copy of the pre-fast-path
/// adoption (the build-a-Set-of-every-entry path) over the same scenario, and
/// gates a generous ceiling so the fast path cannot silently regress to the
/// quadratic adoption.
///
/// Scenario: both tails start at 5000 entries; 200 batches append 5-20 fresh
/// rows to each tail with the old list kept as an identity prefix of the new
/// one (the `appendAll` / retained-`replaceAll` shape), which is the shape the
/// adoption logic exists for.
///
/// Run standalone with:
///   flutter test test/log_row_merger_benchmark_test.dart
class _BaselineTail {
  List<Json> entries = const [];
  final List<LogRow> rows = <LogRow>[];
}

/// Copy of the pre-fast-path [LogRowMerger] adoption (Set-per-batch).
class _BaselineMerger {
  final _logs = _BaselineTail();
  final _cat = _BaselineTail();
  final List<LogRow> _merged = <LogRow>[];

  List<LogRow> get rows => List.unmodifiable(_merged);

  static int _compare(LogRow a, LogRow b) {
    final byTime = a.millis.compareTo(b.millis);
    if (byTime != 0) return byTime;
    return a.seq.compareTo(b.seq);
  }

  List<LogRow> merge(List<Json> logs, List<Json> logcat) {
    _adopt(_logs, logs);
    _adopt(_cat, logcat);
    if (_appended) _mergeFresh();
    return rows;
  }

  bool _appended = false;

  void _adopt(_BaselineTail tail, List<Json> entries) {
    var trim = 0;
    if (tail.entries.isNotEmpty) {
      final previousFirst = tail.entries.first;
      trim = entries.indexOf(previousFirst);
      if (trim < 0) {
        tail.rows.clear();
        for (final entry in entries) {
          tail.rows.add(LogRow(entry));
        }
        tail.entries = entries;
        return;
      }
    } else if (entries.isNotEmpty) {
      _appended = true;
    }
    if (trim > 0) {
      tail.rows.removeRange(0, trim.clamp(0, tail.rows.length));
    }
    final known = tail.entries.toSet();
    for (final entry in entries) {
      if (known.contains(entry)) continue;
      tail.rows.add(LogRow(entry));
      _appended = true;
    }
    tail.entries = entries;
  }

  void _mergeFresh() {
    final out = <LogRow>[];
    var a = 0, b = 0;
    while (a < _logs.rows.length || b < _cat.rows.length) {
      final LogRow? fromLogs = a < _logs.rows.length ? _logs.rows[a] : null;
      final LogRow? fromCat = b < _cat.rows.length ? _cat.rows[b] : null;
      if (fromLogs == null) {
        out.add(fromCat!);
        b++;
      } else if (fromCat == null) {
        out.add(fromLogs);
        a++;
      } else if (_compare(fromLogs, fromCat) <= 0) {
        out.add(fromLogs);
        a++;
      } else {
        out.add(fromCat);
        b++;
      }
    }
    _merged
      ..clear()
      ..addAll(out);
    _appended = false;
  }
}

Json _entry(int seq, int millis) => {
  'seq': seq,
  'receivedAt': millis,
  'level': 'info',
  'message': 'bench row $seq',
};

/// Builds one fresh appended batch of [count] rows after [lastSeq]/[lastMillis].
List<Json> _appendedRows(int count, int lastSeq, int lastMillis) => [
  for (var i = 1; i <= count; i++) _entry(lastSeq + i, lastMillis + i),
];

List<double> _percentiles(List<double> samples, List<double> fractions) {
  final sorted = List<double>.of(samples)..sort();
  return [for (final f in fractions) sorted[((sorted.length - 1) * f).round()]];
}

void _report(String name, List<double> micros) {
  final p = _percentiles(micros, [0.5, 0.99]);
  // Timings are the deliverable here; print is the only channel a test has.
  // ignore: avoid_print
  print(
    '$name: median ${p[0].toStringAsFixed(1)} us/batch, '
    'p99 ${p[1].toStringAsFixed(1)} us, '
    'max ${micros.reduce(max).toStringAsFixed(1)} us',
  );
}

/// Runs [merger] over the shared batch scenario and returns the per-batch
/// adoption times in microseconds. List building happens outside the timed
/// region: production receives prebuilt snapshots.
List<double> _run(
  List<LogRow> Function(List<Json>, List<Json>) merge,
  List<List<Json>> logBatches,
  List<List<Json>> catBatches,
) {
  final samples = <double>[];
  merge(logBatches.first, catBatches.first);
  final sw = Stopwatch();
  for (var i = 1; i < logBatches.length; i++) {
    sw
      ..reset()
      ..start();
    merge(logBatches[i], catBatches[i]);
    sw.stop();
    samples.add(sw.elapsedMicroseconds.toDouble());
  }
  return samples;
}

void main() {
  test('log row merger adoption benchmark (timings printed, not gated)', () {
    const ring = 5000;
    const batches = 200;
    final random = Random(20261130);

    var logSeq = 0, logMillis = 1_000_000, catSeq = ring, catMillis = 1_000_000;
    var logs = [
      for (var i = 0; i < ring; i++) _entry(++logSeq, logMillis += 1),
    ];
    var logcat = [
      for (var i = 0; i < ring; i++) _entry(++catSeq, catMillis += 1),
    ];
    var totalAppended = 0;
    final logBatches = <List<Json>>[logs];
    final catBatches = <List<Json>>[logcat];
    for (var b = 0; b < batches; b++) {
      final logAdd = _appendedRows(5 + random.nextInt(16), logSeq, logMillis);
      logSeq += logAdd.length;
      logMillis += logAdd.length;
      logs = [...logs, ...logAdd];
      final catAdd = _appendedRows(5 + random.nextInt(16), catSeq, catMillis);
      catSeq += catAdd.length;
      catMillis += catAdd.length;
      logcat = [...logcat, ...catAdd];
      totalAppended += logAdd.length + catAdd.length;
      logBatches.add(logs);
      catBatches.add(logcat);
    }

    final baseline = _run(_BaselineMerger().merge, logBatches, catBatches);
    final production = _run(LogRowMerger().merge, logBatches, catBatches);
    _report('baseline (Set per batch)  ', baseline);
    _report('production (LogRowMerger) ', production);

    // A generous ceiling so a silent regression to the quadratic adoption fails
    // here while a slow shared CI runner still passes comfortably.
    final productionMedian = _percentiles(production, [0.5]).single;
    expect(
      productionMedian,
      lessThan(200000),
      reason:
          'LogRowMerger adoption lost its fast path '
          '(median ${productionMedian.toStringAsFixed(0)} us/batch)',
    );

    // Sanity, not a timing gate: both paths must land on the same row count.
    final check = LogRowMerger();
    final baselineCheck = _BaselineMerger();
    for (var i = 0; i < logBatches.length; i++) {
      final p = check.merge(logBatches[i], catBatches[i]).length;
      final b = baselineCheck.merge(logBatches[i], catBatches[i]).length;
      expect(p, b, reason: 'batch $i diverged from the baseline');
    }
    expect(check.rows, hasLength(2 * ring + totalAppended));
  });
}
