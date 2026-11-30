import 'package:flrone/box_events.dart' show SubscriptionReportCollector;
import 'package:flrone/data/subscription_run_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('idle removes the group and busy states keep it', () {
    final run = SubscriptionRunState();
    run.applyState(7, 1);
    expect(run.states, {7: 1});
    run.applyState(7, 2);
    expect(run.states, {7: 2});
    run.applyState(9, 2);
    expect(run.states, {7: 2, 9: 2});
    run.applyState(7, 0);
    expect(run.states, {9: 2});
  });

  test('a collector holds reports and reports that it consumed them', () {
    final run = SubscriptionRunState();
    final collector = SubscriptionReportCollector();
    run.collector = collector;
    expect(run.collect({'kind': 'error', 'text': 'boom'}), isTrue);
    expect(collector.reports.single['text'], 'boom');
  });

  test('without a collector the event is left to the normal surfaces', () {
    final run = SubscriptionRunState();
    expect(run.collect({'kind': 'popup'}), isFalse);
    expect(run.collector, isNull);
  });

  test('clearing the collector stops holding later reports', () {
    final run = SubscriptionRunState();
    final first = SubscriptionReportCollector();
    run.collector = first;
    expect(run.collect({'text': 'held'}), isTrue);

    run.collector = null;
    expect(run.collect({'text': 'surface'}), isFalse);
    expect(first.reports, hasLength(1));

    final second = SubscriptionReportCollector();
    run.collector = second;
    expect(run.collect({'text': 'held again'}), isTrue);
    expect(second.reports.single['text'], 'held again');
  });
}
