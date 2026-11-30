import 'package:flrone/data/traffic_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the first sample records the rates and appends both tails', () {
    final history = TrafficHistory();
    final at = DateTime(2026, 1, 1, 12);
    expect(history.sample({'upload': 10, 'download': 20}, now: at), isTrue);
    expect(history.rates, {'upload': 10, 'download': 20});
    expect(history.upload, [10.0]);
    expect(history.download, [20.0]);
    expect(history.revision, 1);
  });

  test('a sample inside the gap updates rates but appends nothing', () {
    final history = TrafficHistory();
    final first = DateTime(2026, 1, 1, 12);
    history.sample({'upload': 1}, now: first);
    expect(
      history.sample({
        'upload': 2,
      }, now: first.add(const Duration(milliseconds: 699))),
      isFalse,
    );
    expect(history.rates['upload'], 2);
    expect(history.upload, [1.0]);
    expect(history.revision, 1);

    expect(
      history.sample({
        'upload': 3,
      }, now: first.add(const Duration(milliseconds: 700))),
      isTrue,
    );
    expect(history.upload, [1.0, 3.0]);
    expect(history.revision, 2);
  });

  test('the window keeps only the newest points', () {
    final history = TrafficHistory(window: 3);
    var at = DateTime(2026, 1, 1, 12);
    for (var i = 1; i <= 5; i++) {
      history.sample({'upload': i}, now: at);
      at = at.add(const Duration(seconds: 1));
    }
    expect(history.upload, [3.0, 4.0, 5.0]);
    expect(history.download, [0.0, 0.0, 0.0]);
  });

  test('missing rates sample as zero', () {
    final history = TrafficHistory();
    history.sample({'upload': null}, now: DateTime(2026));
    expect(history.upload, [0.0]);
    expect(history.download, [0.0]);
  });

  test('reset clears both tails, rates, the gate and bumps the revision', () {
    final history = TrafficHistory();
    history.sample({'upload': 1}, now: DateTime(2026, 1, 1, 12));
    history.reset();
    expect(history.upload, isEmpty);
    expect(history.download, isEmpty);
    expect(history.rates, isEmpty);
    expect(history.revision, 2);
    // The gate is cleared too: the next rates event samples immediately.
    expect(
      history.sample({'upload': 9}, now: DateTime(2026, 1, 1, 12, 0, 0, 100)),
      isTrue,
    );
  });

  test('a reset on an empty window still bumps the revision', () {
    final history = TrafficHistory();
    history.reset();
    expect(history.revision, 1);
  });
}
