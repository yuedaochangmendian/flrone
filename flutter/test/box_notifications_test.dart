import 'package:flrone/box_types.dart';
import 'package:flrone/data/box_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('duplicate aspects in one notify bump revision and notify once', (
    tester,
  ) async {
    var calls = 0;
    final unit = BoxNotifications(onAllChanged: () => calls++);
    addTearDown(unit.dispose);

    var aspectCalls = 0;
    final view = unit.changesFor({BoxAspect.state});
    void listener() => aspectCalls++;
    view.addListener(listener);
    addTearDown(() => view.removeListener(listener));

    unit.notify([
      BoxAspect.state,
      BoxAspect.traffic,
      BoxAspect.state,
      BoxAspect.traffic,
    ]);

    expect(unit.revisionOf(BoxAspect.state), 1);
    expect(unit.revisionOf(BoxAspect.traffic), 1);
    expect(aspectCalls, 1);
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty aspects still bumps the all-changed callback', (
    tester,
  ) async {
    var calls = 0;
    final unit = BoxNotifications(onAllChanged: () => calls++);
    addTearDown(unit.dispose);

    unit.notify(const <BoxAspect>[]);
    expect(calls, 1);
    expect(unit.revisionOf(BoxAspect.state), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('changesFor caches the same set and coalesces one notification', (
    tester,
  ) async {
    final unit = BoxNotifications(onAllChanged: () {});
    addTearDown(unit.dispose);

    final first = unit.changesFor({BoxAspect.state, BoxAspect.traffic});
    final cached = unit.changesFor({BoxAspect.traffic, BoxAspect.state});
    expect(first, same(cached));

    var forwarded = 0;
    void listener() => forwarded++;
    first.addListener(listener);
    addTearDown(() => first.removeListener(listener));

    unit.notify([BoxAspect.state, BoxAspect.traffic]);
    expect(forwarded, 1);
    unit.notify([BoxAspect.state]);
    expect(forwarded, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('suspend defers high-frequency aspects until resume', (
    tester,
  ) async {
    var all = 0;
    final unit = BoxNotifications(onAllChanged: () => all++);
    addTearDown(unit.dispose);
    var viewCalls = 0;
    final view = unit.changesFor({BoxAspect.traffic});
    void listener() => viewCalls++;
    view.addListener(listener);
    addTearDown(() => view.removeListener(listener));

    unit.suspend();
    unit.dispatch(const [BoxAspect.traffic], false);
    unit.dispatch(const [BoxAspect.traffic], true);
    expect(all, 0);
    expect(viewCalls, 0);
    expect(unit.revisionOf(BoxAspect.traffic), 0);

    unit.resume();
    expect(all, 1);
    expect(viewCalls, 1);
    expect(unit.revisionOf(BoxAspect.traffic), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('batched dispatch fires once after the window', (tester) async {
    var all = 0;
    final unit = BoxNotifications(onAllChanged: () => all++);
    addTearDown(unit.dispose);

    unit.dispatch(const [BoxAspect.logs], true);
    unit.dispatch(const [BoxAspect.logcat], true);
    await tester.pump();
    expect(all, 0);
    await tester.pump(
      BoxNotifications.batchWindow + const Duration(milliseconds: 1),
    );
    expect(all, 1);
    expect(unit.revisionOf(BoxAspect.logs), 1);
    expect(unit.revisionOf(BoxAspect.logcat), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dispose cancels the pending batch and blocks callbacks', (
    tester,
  ) async {
    var all = 0;
    final unit = BoxNotifications(onAllChanged: () => all++);
    unit.dispatch(const [BoxAspect.connections], true);
    unit.dispose();
    // Repeated dispose is safe.
    unit.dispose();

    unit.notify(const [BoxAspect.state]);
    unit.dispatch(const [BoxAspect.state], false);
    unit.dispatch(const [BoxAspect.logs], true);
    expect(all, 0);
    expect(unit.revisionOf(BoxAspect.state), 0);

    await tester.pump(
      BoxNotifications.batchWindow + const Duration(milliseconds: 1),
    );
    expect(all, 0);
    expect(tester.takeException(), isNull);
  });
}
