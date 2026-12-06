import 'package:flrone/data/auto_apply_controller.dart';
import 'package:flutter_test/flutter_test.dart';

/// Mutable service flags plus the reload/notify counters the controller drives.
/// No BoxController, kernel or platform channel is involved.
class _Harness {
  _Harness({
    bool running = false,
    bool transitioning = false,
    Future<bool> Function()? reloadResult,
  }) : running = running,
       transitioning = transitioning,
       _reloadResult = reloadResult {
    controller = AutoApplyController(
      isDisposed: () => disposed,
      isRemote: () => remote,
      isRunning: () => this.running,
      isTransitioning: () => this.transitioning,
      reload: () async {
        reloads++;
        final result = _reloadResult;
        return result == null ? true : await result();
      },
      notifyState: () => notifies++,
      debounce: const Duration(milliseconds: 10),
    );
  }

  late final AutoApplyController controller;

  bool disposed = false;
  bool remote = false;
  bool running;
  bool transitioning;
  int reloads = 0;
  int notifies = 0;
  final Future<bool> Function()? _reloadResult;

  Future<void> settle() => Future.delayed(const Duration(milliseconds: 30));
}

void main() {
  testWidgets(
    'running schedule reloads once and a second schedule resets the window',
    (tester) async {
      final h = _Harness(running: true);
      h.controller.schedule();
      // The test binding drives a virtual clock, so the second schedule lands inside
      // the 10 ms debounce window no matter how loaded the runner is.
      await tester.pump(const Duration(milliseconds: 5));
      h.controller.schedule();
      await tester.pump(const Duration(milliseconds: 30));
      await tester.idle();
      expect(h.reloads, 1);

      h.controller.schedule();
      await tester.pump(const Duration(milliseconds: 30));
      await tester.idle();
      expect(h.reloads, 2);
      expect(h.notifies, 0);
    },
  );

  test(
    'a change during Starting waits for the dashboard and a stop cancels it',
    () async {
      final h = _Harness(running: false, transitioning: true);
      h.controller.schedule();
      await h.settle();
      expect(h.reloads, 0);

      // The dashboard mutates the controller state before onDashboard runs;
      // the controller's own callbacks read that new state when scheduling.
      h.running = true;
      h.controller.onDashboard(running: true, transitioning: false);
      await h.settle();
      expect(h.reloads, 1);

      // Arm again while starting, then drop the pending change on a stopped dashboard.
      h.running = false;
      h.transitioning = true;
      h.controller.schedule();
      h.running = false;
      h.controller.onDashboard(running: false, transitioning: false);
      h.running = true;
      h.controller.onDashboard(running: true, transitioning: false);
      await h.settle();
      expect(h.reloads, 1);
    },
  );

  test(
    'a successful reload clears a Reload badge and reports it once',
    () async {
      final h = _Harness(running: true);
      h.controller.applyRequired = 'Reload';
      h.controller.schedule();
      await h.settle();
      expect(h.reloads, 1);
      expect(h.controller.applyRequired, isNull);
      expect(h.notifies, 1);
    },
  );

  test(
    'a failed reload raises Reload once but never downgrades Restart',
    () async {
      final failed = _Harness(running: true, reloadResult: () async => false);
      failed.controller.schedule();
      await failed.settle();
      expect(failed.reloads, 1);
      expect(failed.controller.applyRequired, 'Reload');
      expect(failed.notifies, 1);

      final restart = _Harness(running: true, reloadResult: () async => false)
        ..controller.applyRequired = 'Restart';
      restart.controller.schedule();
      await restart.settle();
      expect(restart.reloads, 1);
      expect(restart.controller.applyRequired, 'Restart');
      expect(restart.notifies, 0);
    },
  );

  test(
    'applyChanged does not reload when disposed, remote or stopped',
    () async {
      final disposed = _Harness(running: true)..disposed = true;
      await disposed.controller.applyChanged();
      expect(disposed.reloads, 0);

      final remote = _Harness(running: true)..remote = true;
      await remote.controller.applyChanged();
      expect(remote.reloads, 0);

      final stopped = _Harness(running: false);
      await stopped.controller.applyChanged();
      expect(stopped.reloads, 0);
    },
  );

  test('cancel drops the scheduled reload inside the window', () async {
    final h = _Harness(running: true);
    h.controller.schedule();
    h.controller.cancel();
    await h.settle();
    expect(h.reloads, 0);
  });

  test('clear empties the badge and reports the change', () {
    final h = _Harness()..controller.applyRequired = 'Restart';
    h.controller.clear();
    expect(h.controller.applyRequired, isNull);
    expect(h.notifies, 1);
  });
}
