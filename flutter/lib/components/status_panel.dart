import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show ValueListenable, ValueNotifier, listEquals;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';
import '../pages/configurations.dart';
import '../core/kernel_control.dart';
import '../core/turn_profiler.dart';
import 'start_toggle.dart';
import 'shape_badge.dart';
import 'dashboard_chip.dart';
import '../common/egress_cache.dart';
import '../common/status_probe_machine.dart';

export '../common/status_probe_machine.dart';

/// The transport half of the egress key: everything that can move the exit
/// without being named by the selected profile and group memberships.
String egressTransportContext(BoxController box) => [
  box.dashboard['startedAt'],
  box.dashboard['status'],
  box.dashboard['mode']?.toString().toLowerCase(),
  box.running,
  box.remote,
  box.lan['stamp'],
].join(':');

/// Mobile layout from FlClash's current_outbound.dart, with sing-box data.
class StatusPanel extends ConsumerStatefulWidget {
  const StatusPanel({super.key});
  @override
  ConsumerState<StatusPanel> createState() => _StatusPanelState();
}

class _StatusPanelState extends ConsumerState<StatusPanel>
    with WidgetsBindingObserver, TickerProviderStateMixin {
  // FlClash common/constant.dart: the same window the routed-probe cache uses,
  // so the card's cooldown and the cache's throttle cannot drift apart.
  static const _throttleDuration = EgressCache.throttle;
  // Long enough to swallow the burst of state changes a connect or a profile switch emits, short
  // enough that the card is not visibly waiting: the probe starts as soon as the route is settled.
  static const _moveSettleDuration = Duration(milliseconds: 120);
  bool _checking = false;
  // The delay capsule's own run: a `groups.test` for the selected node. A
  // manual tap sets it immediately; the automatic re-measure at a start sets
  // it once the run actually begins.
  bool _testingDelay = false;
  // The start-time re-measure is owed but has not started: `_syncRoute` only
  // raises this flag, and `_flushRefresh` spends it under the same visibility/
  // settle gates as the egress probe (never a setState from a dependencies
  // callback, never a probe from a hidden page). It stays raised until a run
  // actually starts, so a start whose selection has not landed yet is not lost.
  bool _delayDue = false;
  // The generation of the newest delay run. A route move or a newer run bumps
  // it; only the run that still owns it may clear the skeleton or report, so a
  // 60 s-old run's finally cannot wipe the state a restart just set.
  int _delaySeq = 0;
  // The dashboard status this card last observed. A cold open onto an
  // already-running core is not a start the card witnessed: only a transition
  // from a non-Started status into "Started" re-measures the delay.
  String? _lastDashboardStatus;
  // A probe for this route started inside the cache's throttle (possibly by the State this
  // one replaced): the card is waiting for that window to lapse, not probing.
  bool _cacheWait = false;
  Json? _egress;
  String? _error;
  BoxController? _box;
  Timer? _cooldown, _settle;
  Timer? _routeSync;

  /// S7: the route stamps, the probe-decision flags and the unconfirmed-failure
  /// gate, kept in a plain class so the transitions are unit-testable.
  final _machine = StatusProbeMachine();
  Timer? _failureRetry;
  final _detailsRevision = ValueNotifier(0);
  int _generation = 0;
  // Whether this State has started any egress probe yet. The cold-start failure
  // rule reads this, not `_generation == 1`: the first route snapshot already
  // bumps the generation before the first probe does, so a generation test can
  // never see the first probe (the pre.59 defect — the rule was dead code).
  bool _everProbed = false;
  // The tap intent: FlClash flips `isStart` on the tap frame and the morph is
  // the feedback. Rides over the box state until the two converge (or a failed
  // op drops it); a newer tap flips it again.
  bool? _tapIntent;
  // Serial number of the newest `_toggle`, so a late failure from an earlier
  // one (released by the safety-net timeout) is not reported into its UI.
  int _toggleSeq = 0;
  // True from the frame the button's morph starts until it settles. The probe,
  // the skeletons and the country flag's spin all wait for it: they used to
  // start the moment `transitioning` flipped false (the kernel's Started often
  // lands mid-turn), putting a 60 fps flag spin and a routed HTTP probe into
  // the morph's frame budget.
  bool _turnRunning = false;
  TurnProfiler? _turnProfile;
  bool _foreground = true, _refreshScheduled = false;
  // Whether the card's page is actually showable: the selected tab (not one
  // covered by the PageSwitcher) with its tickers enabled. `_foreground` only
  // knows the app lifecycle; this also drops to false when the Dashboard tab is
  // switched away, so a dashboard push there no longer starts a probe. Coming
  // back raises it and issues exactly one catch-up through `_scheduleRefresh`.
  bool _pageActive = true;
  static bool _visible(AppLifecycleState? state) =>
      state == null ||
      state == AppLifecycleState.resumed ||
      state == AppLifecycleState.inactive;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = _visible(WidgetsBinding.instance.lifecycleState);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _visible(state);
    // Like FlClash, visibility alone does not invalidate a successful answer
    // or cancel work already sent. Route changes still cancel stale requests.
    if (_foreground) {
      if (state == AppLifecycleState.resumed && !_checking) {
        final box = ref.read(boxControllerProvider);
        if (_egress == null || _error != null) {
          _machine.markIpDue();
        } else {
          // A painted answer whose cache entry has since expired used to stay on
          // screen until the next route event. Probe as soon as the card is back
          // instead — but leave an in-flight attempt (throttle) or a fresh hit
          // alone, so returning to the foreground cannot double a request.
          if (box.egressCache.read(_egressKey(box)) is EgressMiss) {
            _machine.markIpDue();
            _cooldown?.cancel();
            _cooldown = null;
          }
        }
      }
      _scheduleRefresh();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final pageActive =
        PageActivityScope.isActiveOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (pageActive != _pageActive) {
      _pageActive = pageActive;
      // Back on the visible tab: catch up on whatever fell due while hidden.
      // `_flushRefresh` still coalesces through the existing settle/cooldown, so
      // returning to the tab can only start one probe, never a burst.
      if (pageActive) _scheduleRefresh();
    }
    final box = ref.read(boxControllerProvider);
    if (!identical(_box, box)) {
      _box?.stateChanges.removeListener(_scheduleRouteSync);
      _box = box;
      box.stateChanges.addListener(_scheduleRouteSync);
    }
    _syncRoute();
  }

  /// A state event can arrive in the middle of a frame. Recomputing the route
  /// and calling setState there put the work in the same UI-isolate turn as the
  /// kernel's `Started` event; a zero-delay timer coalesces the burst and lets
  /// the event callback return first.
  void _scheduleRouteSync() {
    if (_routeSync != null || _box == null) return;
    _routeSync = Timer(Duration.zero, () {
      _routeSync = null;
      if (mounted) _syncRoute();
    });
  }

  /// The cache key for the route this card can see now. The outbound identity
  /// already carries `selectedConfigurationId` and every group's selection, so a
  /// profile switch never aliases another profile's answer.
  EgressKey _egressKey(BoxController box) => EgressKey(
    routeVersion: box.routeVersion,
    outbound: egressOutboundIdentity(
      groups: box.groups,
      profileId: box.selectedConfigurationId,
    ),
    context: egressTransportContext(box),
  );

  void _syncRoute() {
    // Paused applications do not render frames. Observe controller events so
    // route changes cancel stale requests without waiting for a widget rebuild.
    final box = _box!;
    final addresses = box.lanAddresses..sort();
    final change = _machine.noteRoute(
      StatusRouteSnapshot(
        routeVersion: box.routeVersion,
        running: box.running,
        remote: box.remote,
        selectedConfigurationId: box.selectedConfigurationId,
        dashboardStartedAt: box.dashboard['startedAt'],
        dashboardStatus: box.dashboard['status'],
        dashboardRemote: box.dashboard['remote'],
        dashboardMode: box.dashboard['mode'],
        lanStamp: box.lan['stamp'],
        lanAddresses: addresses,
        groups: box.groups,
      ),
    );
    // The network capsule (the exit's type) and the delay capsule must read the
    // same way at a start. When the host reports "Started" the card re-probes
    // the exit, so the delay is re-measured beside it: a number measured before
    // the tunnel came up would be exactly the stale pairing this avoids. The
    // first status a fresh card observes is a baseline, not a transition — a
    // cold open onto an already-running core does not spawn a test session.
    // The re-measure is only marked due here: `_flushRefresh` starts it after
    // the frame, under the same gates as the probe (a dependencies callback
    // must not setState, and a hidden page must not test).
    final status = box.dashboard['status']?.toString();
    final justStarted =
        _lastDashboardStatus != null &&
        _lastDashboardStatus != 'Started' &&
        box.running &&
        !box.remote;
    _lastDashboardStatus = status;
    if (justStarted) _delayDue = true;
    if (change == null) {
      if (justStarted) _scheduleRefresh();
      return;
    }
    final changed = change.changed;
    // The host's stamp is the egress cache's invalidation key; a move drops every
    // answer measured on the old route unless it was only a selection change.
    box.egressCache.noteRoute(
      box.routeVersion,
      keepOlder: change.selectionMoved,
    );
    _generation++;
    // The route moved: a delay run in flight belongs to the old exit; its late
    // finally must not clear the skeleton of whatever runs under the new one.
    // The move also releases the UI lock the old run holds — its result is moot
    // now, and keeping the lock would block every run under the new route
    // (the old finally is a seq-mismatch no-op).
    _delaySeq++;
    _testingDelay = false;
    // A start-time re-measure that never started dies with a stop: the service
    // it was meant to measure is going down, and the next push must not test a
    // dead exit (the host would answer with a probe-box session). A start or a
    // selection move keeps it — those are exactly the routes the pending
    // measurement should read once the selection lands.
    final moveStatus = box.dashboard['status']?.toString();
    if (moveStatus == 'Stopping' || moveStatus == 'Stopped') _delayDue = false;
    // The route moved: an unconfirmed failure belonged to the old one.
    _failureRetry?.cancel();
    _failureRetry = null;
    _machine.success();
    setState(() {
      // A start/stop or a remote session is a different transport, not the same
      // exit under a new selection: the old answer must not stay on screen. A
      // plain route change keeps it until the new probe says whether the IP
      // actually moved.
      final status = box.dashboard['status']?.toString();
      final remote =
          box.remote ||
          (box.dashboard['remote']?.toString().isNotEmpty ?? false);
      if (remote ||
          box.transitioning ||
          status == 'Starting' ||
          status == 'Stopping') {
        _egress = null;
      }
      _error = null;
      _checking = false;
      _cacheWait = false;
    });
    // A terminal Started is the end of the burst the settle window coalesces,
    // not another move inside it: probing through the 120 ms wait only made the
    // card look slow (P1-4). Every other move keeps the settle.
    if (changed && _settle == null && !justStarted) {
      _settle = Timer(_moveSettleDuration, () {
        _settle = null;
        _scheduleRefresh();
      });
    }
    if (justStarted) {
      _settle?.cancel();
      _settle = null;
    }
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) _flushRefresh();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The morph started or settled. While it runs, every deferred card duty
  /// (probe, skeletons, flag spin) holds; when it ends they get their chance.
  ///
  /// The callback fires from `StartToggle.didUpdateWidget`, i.e. inside the
  /// build phase, so only the gate flips synchronously (that is what the next
  /// frame's `_flushRefresh` reads); the profiler work and the rebuild wait a
  /// frame.
  void _onTurnChanged(bool running) {
    if (!mounted) return;
    _turnRunning = running;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (running) {
        _turnProfile?.stop();
        final label = _tapIntent == false ? 'stop' : 'start';
        _turnProfile = TurnProfiler.start(label, _logTurn, vsync: this);
      } else {
        _turnProfile?.stop();
        _turnProfile = null;
        _scheduleRefresh();
      }
      setState(() {});
    });
  }

  /// One line per turn in the app log: frame counts and the worst build/raster/
  /// vsync times. Cheap enough to stay on, and the only profile a device we
  /// cannot attach to will give us.
  void _logTurn(String text) {
    if (!mounted) return;
    final box = ref.read(boxControllerProvider);
    unawaited(
      box.call('log.note', {'text': text}).then((_) {}, onError: (_) {}),
    );
  }

  void _retry() {
    if (_checking) return;
    _machine.requestManualRetry();
    _scheduleRefresh();
  }

  void _flushRefresh() {
    final box = ref.read(boxControllerProvider);
    // A tap intent means a transition is coming; the convergence event re-triggers this
    // through the route stamp change. The 120 ms settle gate still coalesces the route
    // burst before the probe starts, but the 450 ms morph no longer holds the probe back:
    // it can run underneath the turn, while the flag spin stays paused (`_turnRunning`),
    // so a fast answer is ready when the turn ends instead of starting after it.
    // A hidden page (backgrounded app, covered tab) must not start a new probe.
    // An in-flight request is left alone and the cache/failure state is kept, so
    // returning to the tab resumes where it left off instead of re-probing.
    if (!_foreground ||
        !_pageActive ||
        box.transitioning ||
        _tapIntent != null ||
        box.remote) {
      return;
    }
    // The start-time delay re-measure rides the same gates as the probe, plus
    // the running fact: it measures the live exit, and a due flag that outlived
    // its start (the selection had not landed when the user stopped) must not
    // test a service that is down. It is spent only when a run actually starts
    // (`_refreshDelay` returns while the selection has not landed or a run holds
    // the lock), so a start observed before `memberId` arrived is retried on the
    // next push instead of lost.
    if (_delayDue && box.running && _settle == null && !_testingDelay) {
      final latency = ref.read(selectedNodeLatencyProvider);
      final memberId = ref.read(selectedMemberIdProvider);
      if (latency != null && memberId > 0) {
        _delayDue = false;
        unawaited(_refreshDelay(auto: true));
      }
    }
    if (_checking) return;
    if (_machine.ipDue &&
        !_machine.manual &&
        (_settle != null || (!_machine.routeChanged && _cooldown != null))) {
      return;
    }
    if (_machine.ipDue) {
      unawaited(_refresh(manual: _machine.manual));
    }
  }

  Future<void> _refresh({required bool manual}) async {
    final box = ref.read(boxControllerProvider);
    // S7: record the route this probe is answering for. An answer stamped with a newer
    // version is the old exit and is discarded instead of painted.
    _machine.beginProbe(box.routeVersion);
    _failureRetry?.cancel();
    _failureRetry = null;
    // A tap, or a transport-level route move (restart, mode, network), must not be
    // answered from a cache. A selection round trip (A→B→A) is the same exit with a
    // new host version, so it may reuse the answer measured for that outbound.
    final force = _machine.forceProbe;
    // FlClash's routed-probe cache: the answer belongs to the route, not to this State, so a
    // remount under the same stamp reuses it instead of asking the host again. A hit paints
    // immediately; a miss falls through to the existing probe with all of S7 intact.
    final cache = box.egressCache;
    cache.noteRoute(box.routeVersion);
    final key = _egressKey(box);
    Json? remembered;
    var reusedAcrossVersion = false;
    if (force) {
      cache.invalidate(key);
    } else {
      switch (cache.read(key)) {
        case EgressHit(:final answer):
          remembered = answer;
        case EgressFailed(:final message, :final retryAfter)
            when _error == null:
          // A previous State confirmed this failure under the same route. Paint it here
          // and keep the remainder of its cooldown; the due probe waits it out, exactly as
          // the cooldown set by a live failure holds its own retry back.
          _cooldown?.cancel();
          _cooldown = Timer(retryAfter, () {
            _cooldown = null;
            _scheduleRefresh();
          });
          setState(() {
            _egress = null;
            _checking = false;
            _error = message;
          });
          return;
        case EgressFailed():
          // This State painted the failure itself; the cooldown its own probe set owns the
          // next attempt, so the cached entry must not hold it back any longer.
          break;
        case EgressThrottled(:final retryAfter):
          // A probe for this route started very recently (possibly by the State this one
          // replaced). Wait the throttle out instead of asking the host twice.
          _cacheWait = true;
          _cooldown?.cancel();
          _cooldown = Timer(retryAfter, () {
            _cooldown = null;
            _scheduleRefresh();
          });
          setState(() {});
          return;
        case EgressMiss():
          // Back on a recently measured selection: paint that answer instead of
          // probing the same exit a third time. The host version is re-stamped
          // under the identity/transport match so S7's gate accepts it.
          final latest = cache.readLatest(key);
          if (latest != null) {
            remembered = latest..['routeVersion'] = box.routeVersion;
            reusedAcrossVersion = true;
          }
      }
    }
    _machine.probeStarted();
    if (remembered == null) {
      _cooldown?.cancel();
      _cooldown = Timer(_throttleDuration, () {
        _cooldown = null;
        _scheduleRefresh();
      });
    }
    final generation = ++_generation;
    // Captured before the probe runs: the card's very first attempt paints its
    // failure at once (see the S7 comment below). A cached first answer still
    // counts — the point is whether any answer ever reached the screen.
    final coldStart = !_everProbed;
    _everProbed = true;
    setState(() {
      _cacheWait = false;
      _checking = remembered == null;
      _error = null;
    });
    try {
      final Json result;
      if (remembered != null) {
        result = remembered;
      } else {
        box.egressCache.noteAttempt(key);
        // One channel call: the host owns the probe's route, caching and
        // cancellation (FlroneEgress), so there is no Dart-side session.
        result = json(await box.dashboardEgress(force: force));
      }
      if (!mounted || generation != _generation) return;
      // The host stamps the answer with the version it was built under; a route that moved
      // while the request was in flight answers with a newer one. (A wire from a host that
      // has no stamp answers null and cannot prove staleness, so it is accepted.)
      final answerVersion =
          (result['routeVersion'] as num?)?.toInt() ?? box.routeVersion;
      if (_machine.discardStale(answerVersion)) {
        // Do not paint the old exit under the new selection: probe again under it. The
        // answer names the route the host is on now, so the retry starts from that version
        // instead of the one the discarded probe began under.
        return;
      }
      _machine.success();
      if (force) {
        result['checkedAt'] = DateTime.now().millisecondsSinceEpoch;
      }
      if (result.isNotEmpty && (remembered == null || reusedAcrossVersion)) {
        // Remember only what this State accepted: the stale check above has already run, and
        // a reused answer is re-stamped under the current version so the next mount is an
        // exact hit.
        box.egressCache.store(key, result);
      }
      setState(() {
        _egress = result.isEmpty ? null : result;
        _checking = false;
      });
      _detailsRevision.value++;
    } catch (error) {
      if (!mounted || generation != _generation) return;
      final currentVersion = box.routeVersion;
      if (_machine.discardStale(currentVersion)) {
        // The failure belongs to a route that is already gone; the answer under the current
        // one has not been asked for yet. Probe again instead of painting this failure.
        return;
      }
      // S7: one failure is not proof. A probe that loses a race with its own route switch
      // (or a source rate-limiting a single request) must not flash "Check failed" under
      // the new selection, so the first ordinary failure is held back and retried once after
      // a second; only a second failure under the same version is painted. A timeout that
      // spent its whole budget is already a measured answer and is painted at once. The
      // suppression is skipped only for the card's very first probe (a cold open): nothing
      // has ever painted an answer, so there is no covered value to flicker, and holding the
      // failure back doubled the cold-start worst wait (8 s + 1 s + 8 s, P1-4). The user can
      // still tap Retry from the painted failure. Every later route keeps the rule.
      final timedOut = probeTimedOut(
        error,
        () => BoxController.describe(error),
      );
      if (!_machine.failure(
        currentVersion,
        timeout: timedOut,
        coldStart: coldStart,
      )) {
        _failureRetry?.cancel();
        _failureRetry = Timer(const Duration(seconds: 1), () {
          _failureRetry = null;
          if (!mounted) return;
          _machine.requestManualRetry();
          _scheduleRefresh();
        });
        return;
      }
      final message = BoxController.describe(error);
      // Only a painted failure is remembered, and only for the cooldown this card already
      // applies after one; a failure still awaiting confirmation is not.
      box.egressCache.storeFailure(key, message);
      setState(() {
        // A failed check must look failed: Bettbox shows its "try a manual
        // refresh" state rather than pretending the last answer is current.
        _egress = null;
        _error = message;
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _checking = false);
        if (_machine.ipDue) _scheduleRefresh();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _box?.stateChanges.removeListener(_scheduleRouteSync);
    _generation++;
    _cooldown?.cancel();
    _settle?.cancel();
    _routeSync?.cancel();
    _failureRetry?.cancel();
    _detailsRevision.dispose();
    _turnProfile?.cancel();
    super.dispose();
  }

  Future<void> _toggle() async {
    final box = ref.read(boxControllerProvider);
    if (!box.running &&
        box.selectedConfiguration == null &&
        _tapIntent != true) {
      await openForm(context, const AddConfigurationPage());
      return;
    }
    // FlClash's button stays blue and pressable through the transition and
    // flips its shape on the tap frame (`_setLocalRunning` in setup.dart): the
    // tap asks for the opposite of the current visual state — a tap during
    // Starting is a cancel — and the lifecycle chain serialises the requests.
    // The old `_busy`/`transitioning` lock made the button look alive but
    // swallow every tap for seconds.
    final seq = ++_toggleSeq;
    final current =
        _tapIntent ??
        (box.running ||
            (box.transitioning && box.dashboard['status'] == 'Starting'));
    final wantRun = !current;
    setState(() => _tapIntent = wantRun);
    try {
      // A stale completion must not report into a newer toggle (the
      // `_RunRequest`/`_isCurrent` pattern from FlClash's setup.dart). The ops
      // bound their own platform calls (30 s ceiling each); this net is longer
      // than every one of them and only fires for a hang outside those bounds.
      final ok = await (wantRun ? box.serviceStart() : box.serviceStop())
          .timeout(const Duration(seconds: 35));
      if (!ok && seq == _toggleSeq && mounted) {
        // The service API reports its own failure and answers false. The
        // optimistic morph must still fall back to the box's truth.
        setState(() => _tapIntent = null);
        _scheduleRefresh();
      }
    } catch (error) {
      // A stale failure must not roll back a newer tap's intent.
      if (seq != _toggleSeq || !mounted) return;
      if (kernelUnanswered(error)) {
        // The kernel never answered: a transport timeout, a dropped link, or
        // the engine still booting. Keep the optimistic shape — rolling back
        // here showed "stopped" while the tunnel was still coming up, and the
        // heartbeat recovery converges the truth a moment later.
        _scheduleRefresh();
        return;
      }
      // An explicit refusal rolls the optimistic shape back to the box's truth,
      // the way FlClash's `_rollbackRunning` does.
      setState(() => _tapIntent = null);
      box.report(error);
      // The deferred probe has no convergence event to wait for now.
      _scheduleRefresh();
    }
  }

  /// The delay capsule's text: the selected node's last measurement, or a dash
  /// before the first test. -2 is connect-only (a working tunnel whose egress
  /// probe failed) and <= 0 is unreachable, exactly as the Proxies cards read it.
  String _latencyLabel(BuildContext context, NodeLatency latency) {
    if (latency.testedAt <= 0) return '—';
    if (latency.delay == -2) return context.tr('Connect OK');
    if (latency.delay <= 0) return context.tr('Unreachable');
    return '${latency.delay} ms';
  }

  /// Green under 300 ms, amber under 800, red beyond; the first two are the
  /// bands the proxy cards use, the third is the card's only red band. The
  /// capsule keeps the neutral surface the other chips have and carries the
  /// band on its text, matching the rest of the row.
  DashboardChipTone _latencyTone(NodeLatency latency) {
    if (latency.testedAt <= 0) return DashboardChipTone.idle;
    if (latency.delay == -2) return DashboardChipTone.ok;
    if (latency.delay <= 0) return DashboardChipTone.error;
    if (latency.delay < 300) return DashboardChipTone.ok;
    if (latency.delay < 800) return DashboardChipTone.warn;
    return DashboardChipTone.error;
  }

  /// The band colour itself (the chip's text), never its container: the
  /// capsule must read like the type chip beside it, not like an alert.
  Color _latencyInk(BuildContext context, NodeLatency latency) {
    final scheme = context.colorScheme;
    return switch (_latencyTone(latency)) {
      DashboardChipTone.idle => scheme.onSurfaceVariant,
      DashboardChipTone.ok => scheme.success,
      DashboardChipTone.warn => scheme.warning,
      DashboardChipTone.error => scheme.error,
    };
  }

  /// The delay capsule's horizontal inset per side. One constant for the
  /// measurement ([_latencyChipWidth]) and the chip's own padding, so the two
  /// cannot drift (the comment used to claim 12 while the chip wore 6).
  static const _latencyChipHPad = 6.0;

  /// The width the delay capsule needs for its label: the chip's own text style
  /// at the current scale plus its horizontal padding ([_latencyChipHPad] each
  /// side), with a pixel of slack for rounding. The row gives the capsule exactly
  /// this and the type chip the rest, so a long label is rendered in full instead
  /// of being ellipsized by a half-width slot.
  double _latencyChipWidth(BuildContext context, NodeLatency latency) {
    final style = AppTextStyle.caption1
        .of(context, emphasized: true)
        .toTabular;
    final painter = TextPainter(
      text: TextSpan(text: _latencyLabel(context, latency), style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width + _latencyChipHPad * 2 + 1;
  }

  /// Re-measures the selected node through the delay test.
  ///
  /// [auto] is the start-time run that keeps the capsule in step with the
  /// network capsule: it asks the host for the display-only variant (no document
  /// write, no catalog rebuild — the number rides the dashboard's display
  /// overlay), and it is not a user gesture, so a run that refuses or fails must
  /// not raise a banner — the capsule simply returns to the last value. A manual
  /// tap keeps the ordinary storing test, so the Proxies screen shows the same
  /// number afterwards.
  Future<void> _refreshDelay({bool auto = false}) async {
    if (_testingDelay) return;
    final latency = ref.read(selectedNodeLatencyProvider);
    final memberId = ref.read(selectedMemberIdProvider);
    if (latency == null || memberId <= 0) return;
    final box = ref.read(boxControllerProvider);
    final seq = ++_delaySeq;
    setState(() => _testingDelay = true);
    // The host's storing single-node budget has a 45 s floor (FlroneCommands
    // .sessionBudgetMs); wait past it so a slow-but-finishing run is not
    // reported as unfinished while the host still completes it. The display
    // run's own budget is the proxy page's 8 s floor, single attempt, plus a
    // 2 s stop allowance; 15 s covers that tail.
    final budget = auto ? const Duration(seconds: 15) : const Duration(seconds: 60);
    try {
      final ran = await box
          .groupTest(
            latency.tag.isEmpty ? 'node' : latency.tag,
            profileIds: [memberId],
            display: auto,
          )
          .timeout(budget);
      if (!ran && mounted && !auto && seq == _delaySeq) {
        box.showMessage(context.tr('The test did not finish'));
      }
    } catch (error) {
      if (mounted && !auto && seq == _delaySeq) box.report(error);
    } finally {
      // Only the run that still owns the generation may clear the skeleton: a
      // restart or node switch inside the 60 s window bumps `_delaySeq`, and
      // this old run's tail must not wipe the new run's loading state.
      if (mounted && seq == _delaySeq) {
        setState(() => _testingDelay = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // The old `context.box` subscribed to every state aspect. Watch the exact
    // fields this card renders so unrelated state changes don't rebuild it.
    final color = context.colorScheme;
    // One narrow record, not the whole dashboard map: a traffic tick replaces
    // `dashboard` ~1 Hz with counters this card never shows, and the shared
    // `dashboardStatusProvider` also carries `systemProxy` (the network-takeover
    // row's field). `statusCardProvider` compares structurally, so the card
    // rebuilds only when a field it actually paints — or the transport route it
    // probes under — changes.
    final view = ref.watch(statusCardProvider);
    final running = view.running;
    final transitioning = view.transitioning;
    final remote = view.remote;
    final selectedConfiguration = ref.watch(selectedProfileProvider);
    // FlClash flips `isStart` on the tap frame; the tap intent rides over the
    // box state until the two converge (a failed op drops it in _toggle).
    final boxRun = running || (transitioning && view.status == 'Starting');
    if (_tapIntent == boxRun) _tapIntent = null;
    final runTarget = _tapIntent ?? boxRun;
    final status = transitioning
        ? view.status
        : running
        ? 'Running'
        : 'Not running';
    final info = _egress;
    final ip = info?['ip'] as String?;
    // The emphasis visuals follow the tap intent (runTarget), the same source
    // the button and the badge spring from. Core truth here left the card's
    // colours/tones seconds behind its own button — the same mispairing the
    // badge used to have. The status text and the run clock stay on truth.
    final foreground = runTarget ? color.onSurface : color.onSurfaceVariant;
    final scale = math.max(1.0, MediaQuery.textScalerOf(context).scale(1));
    final ipLoading =
        _checking ||
        _cacheWait ||
        (_machine.routeChanged && _machine.ipDue && !transitioning && !remote);
    final loading = ipLoading && ip == null;
    // The network capsule's own loading: a start/stop is a transition the exit
    // answer cannot survive (the sync clears it), so the capsule shows its
    // skeleton instead of claiming "Unknown type" about a probe that has not
    // run yet. The delay capsule mirrors this state (see below).
    final startup = transitioning && !remote;
    final networkLoading = ip == null && (ipLoading || startup);
    // The selected node's last measured latency, for the delay capsule.
    final latency = ref.watch(selectedNodeLatencyProvider);
    // The delay capsule shows a skeleton exactly where the network capsule
    // does: through a start/stop transition and while its own run is in flight.
    final delayLoading = latency != null && (startup || _testingDelay);
    // The card shows the exit region (country + city) instead of the ISP/org.
    // Abbreviate the country to its code (US/JP/…) so the cell never ellipsizes
    // a long name like "United States"; fall back to the full name only if the
    // code is missing.
    var countryText = (info?['country'] as String?)?.trim().toUpperCase() ?? '';
    if (countryText.isEmpty) {
      countryText = (info?['countryName'] as String?)?.trim() ?? '';
    }
    final cityText = (info?['city'] as String?)?.trim() ?? '';
    final region = [
      countryText,
      cityText,
    ].where((part) => part.isNotEmpty).join(' ');
    // FlClash's dashboard cards use a 34 dp corner on phones and 32 dp on
    // desktop-width windows; the old 24 dp xl surface read as a normal panel.
    final cardRadius = MediaQuery.sizeOf(context).width >= 600 ? 32.0 : 34.0;
    // FlClash's `_OutboundMetrics.cellGap`: 24 dp on phones, 28 dp on desktop.
    // Flrone also supports 1.4 text scaling; at large text a fixed 24 dp gap
    // overflows the row on a narrow phone, so keep the original 16 dp there.
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    final narrowCell =
        MediaQuery.sizeOf(context).width < 360 || textScale > 1.2;
    final cellGap = narrowCell
        ? 16.0
        : MediaQuery.sizeOf(context).width >= 600
        ? 28.0
        : 24.0;
    return Semantics(
      container: true,
      label: context.tr('Status'),
      child: CustomPaint(
        painter: _StatusCardShadowPainter(
          shape: AppShape.all(cardRadius),
          shadows: _statusCardShadows(context),
          textDirection: Directionality.of(context),
        ),
        child: BoxPanel(
          padding: EdgeInsets.zero,
          radius: cardRadius,
          clipBehavior: Clip.none,
          child: Stack(
            children: [
              Positioned.fill(
                child: ClipPath(
                  clipper: ShapeBorderClipper(
                    shape: AppShape.all(cardRadius),
                    textDirection: Directionality.of(context),
                  ),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      PositionedDirectional(
                        end: -60,
                        top: -66,
                        child: TweenAnimationBuilder<double>(
                          // The tap intent, like the button itself (FlClash's `isStart`):
                          // core truth here made the 240dp badge spring seconds after the
                          // 88dp button — "it moved, then hitched" — whenever the two
                          // 450 ms timelines diverged during Starting.
                          tween: Tween(end: runTarget ? 1 : 0),
                          duration: context.motionDuration(
                            const Duration(milliseconds: 450),
                          ),
                          curve: Curves.easeOutBack,
                          builder: (_, progress, _) => Transform.rotate(
                            angle: math.pi / 6 * progress,
                            child: Transform.scale(
                              scale: 1 + .12 * progress,
                              child: ShapeBadge(
                                shape: MaterialShapes.cookie12Sided,
                                size: 240,
                                color: Color.lerp(
                                  SurfaceLevel.block.colorOf(color),
                                  Color.alphaBlend(
                                    color.primary.withValues(alpha: .1),
                                    SurfaceLevel.card.colorOf(color),
                                  ),
                                  progress.clamp(0, 1),
                                )!,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 18, 16, 18),
                child: Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            height: 26 * scale,
                            child: Row(
                              spacing: 8,
                              children: [
                                GlyphIcon(
                                  AppGlyphs.status,
                                  size: 18,
                                  color: color.onSurfaceVariant,
                                ),
                                Expanded(
                                  child: LayoutBuilder(
                                    builder: (context, constraints) => Row(
                                      spacing: 8,
                                      children: [
                                        Flexible(
                                          child: Text(
                                            context.tr('Status'),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTextStyle.subheadline.of(
                                              context,
                                              emphasized: true,
                                            ),
                                          ),
                                        ),
                                        ConstrainedBox(
                                          constraints: BoxConstraints(
                                            maxWidth: math.max(
                                              0,
                                              constraints.maxWidth - 8,
                                            ),
                                          ),
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: AlignmentDirectional
                                                .centerStart,
                                            child: DashboardChip(
                                              label: context.tr(status),
                                              tone: runTarget
                                                  ? DashboardChipTone.ok
                                                  : DashboardChipTone.idle,
                                              dot: runTarget,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 12),
                          Row(
                            spacing: 12,
                            children: [
                              _CountryBadge(
                                country: info?['country'] as String?,
                                active: runTarget,
                                // A lookup already in flight keeps its state but
                                // holds the spin while the button turns: the
                                // rotation is 60 fps of re-tessellation, and the
                                // turn owns the frame budget.
                                checking: ipLoading && !_turnRunning,
                                onRefresh:
                                    !transitioning && !remote && !_checking
                                    ? _retry
                                    : null,
                              ),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    // The IP foreground follows the run state;
                                    // fading it beats the hard cut between
                                    // onSurfaceVariant and onSurface.
                                    TweenAnimationBuilder<Color?>(
                                      tween: ColorTween(end: foreground),
                                      duration: context.motionDuration(
                                        const Duration(milliseconds: 200),
                                      ),
                                      curve: Curves.easeOutCubic,
                                      builder: (_, animatedForeground, _) {
                                        final ipStyle = AppTextStyle.title2
                                            .of(context, emphasized: true)
                                            .toTabular
                                            .copyWith(
                                              color:
                                                  animatedForeground ??
                                                  foreground,
                                              letterSpacing: 0,
                                            );
                                        return SizedBox(
                                          height:
                                              AppTextStyle.title2.leading *
                                              scale,
                                          child: Align(
                                            alignment: AlignmentDirectional
                                                .centerStart,
                                            child: ip != null
                                                ? Tooltip(
                                                    message: context.tr(
                                                      'Outbound IP details',
                                                    ),
                                                    child: FocusRing(
                                                      shape: AppShape.xs,
                                                      standsOff: true,
                                                      child: PressRegion(
                                                        onTap: () => openForm(
                                                          context,
                                                          EgressDetails(
                                                            info: info!,
                                                            updates:
                                                                _detailsRevision,
                                                            read: () =>
                                                                _egress ?? info,
                                                          ),
                                                        ),
                                                        shape: AppShape.xs,
                                                        child: _IpText(
                                                          ip: ip,
                                                          style: ipStyle,
                                                        ),
                                                      ),
                                                    ),
                                                  )
                                                : ipLoading
                                                ? SkeletonText(
                                                    width: 140,
                                                    style: ipStyle,
                                                  )
                                                : Text(
                                                    _error == null
                                                        ? '—'
                                                        : context.tr(
                                                            'Check failed',
                                                          ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: ipStyle.copyWith(
                                                      color: _error == null
                                                          ? (animatedForeground ??
                                                                foreground)
                                                          : color.error,
                                                    ),
                                                  ),
                                          ),
                                        );
                                      },
                                    ),
                                    const SizedBox(height: 4),
                                    SizedBox(
                                      height: 28,
                                      child: _error != null && ip == null
                                          ? Align(
                                              alignment: AlignmentDirectional
                                                  .centerStart,
                                              child: Tooltip(
                                                message: _error!,
                                                child: Text(
                                                  context.tr(
                                                    'Tap icon to retry',
                                                  ),
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: _statusLabelStyle(
                                                    context,
                                                  ),
                                                ),
                                              ),
                                            )
                                          // One 28 dp line, never a Wrap. The
                                          // delay capsule is measured to its own
                                          // label (so "Unreachable" and
                                          // "Connect OK" are never ellipsized by
                                          // a half-width slot) and the type chip
                                          // takes what is left, or yields the row
                                          // when too little room remains.
                                          : LayoutBuilder(
                                              builder: (context, constraints) {
                                                // Both stand-in widths clamp to
                                                // the row: on a very narrow card
                                                // an unclamped 64 dp skeleton
                                                // overflowed the line.
                                                final latencyWidth =
                                                    latency == null
                                                    ? 0.0
                                                    : math.min(
                                                        delayLoading
                                                            ? 64.0
                                                            : _latencyChipWidth(
                                                                context,
                                                                latency,
                                                              ),
                                                        constraints.maxWidth,
                                                      );
                                                final typeWidth =
                                                    constraints.maxWidth -
                                                    latencyWidth -
                                                    (latency == null ? 0 : 6);
                                                // The threshold matches the
                                                // skeleton's own 48 dp: a slot
                                                // of 40 could not hold it.
                                                final showType = typeWidth >= 48;
                                                return Row(
                                                  spacing: 6,
                                                  children: [
                                                    // The type chip sizes to its
                                                    // label and only caps at the
                                                    // remaining room, so the delay
                                                    // capsule sits right beside it
                                                    // (a fixed-width slot pushed
                                                    // the capsule to the row's end
                                                    // whenever the label was short).
                                                    if (showType)
                                                      ConstrainedBox(
                                                        constraints:
                                                            BoxConstraints(
                                                              maxWidth: typeWidth,
                                                            ),
                                                        child:
                                                            info?['type']
                                                                is String
                                                            ? DashboardChip(
                                                                label: context
                                                                    .tr(
                                                                      info!['type']
                                                                          as String,
                                                                    ),
                                                                large: true,
                                                              )
                                                            : networkLoading
                                                            ? SkeletonPill(
                                                                width: math.min(
                                                                  48.0,
                                                                  typeWidth,
                                                                ),
                                                                height: 28,
                                                              )
                                                            : DashboardChip(
                                                                label: context
                                                                    .tr(
                                                                      'Unknown type',
                                                                    ),
                                                                large: true,
                                                              ),
                                                      ),
                                                    // FlClash's outbound card
                                                    // shows the exit's latency;
                                                    // a tap re-measures the
                                                    // selected node through the
                                                    // ordinary delay test. The
                                                    // capsule gets exactly the
                                                    // width its label needs, so
                                                    // the number always renders
                                                    // in full.
                                                    if (latency != null)
                                                      SizedBox(
                                                        width: latencyWidth,
                                                        child: Tooltip(
                                                          message: context.tr(
                                                            'Tap to test latency',
                                                          ),
                                                          child: PressRegion(
                                                            onTap: delayLoading
                                                                ? null
                                                                : _refreshDelay,
                                                            shape:
                                                                AppShape.full,
                                                            child: delayLoading
                                                                ? SkeletonPill(
                                                                    width:
                                                                        latencyWidth,
                                                                    height: 28,
                                                                  )
                                                                : DashboardChip(
                                                                    padding:
                                                                        const EdgeInsets.symmetric(
                                                                          horizontal:
                                                                              _latencyChipHPad,
                                                                        ),
                                                                    label:
                                                                        _latencyLabel(
                                                                          context,
                                                                          latency,
                                                                        ),
                                                                    large: true,
                                                                    // Neutral surface, band-coloured
                                                                    // ink: the capsule reads like the
                                                                    // type chip beside it instead of
                                                                    // like an alert slab.
                                                                    textColor:
                                                                        _latencyInk(
                                                                          context,
                                                                          latency,
                                                                        ),
                                                                  ),
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                );
                                              },
                                            ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Row(
                            // FlClash's `_Cells` row: the clock stays narrow and
                            // the location takes the rest, with the metric gap.
                            spacing: cellGap,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 84),
                                child: _StatusCell(
                                  label: 'Run time',
                                  child: RuntimeValue(
                                    // The service's own elapsed time is the
                                    // authority; `startedAt` stays as the fallback
                                    // for a control that cannot report it.
                                    uptime: running
                                        ? ref
                                              .read(boxControllerProvider)
                                              .kernel
                                              .uptime
                                        : null,
                                    startedAt: running ? view.startedAt : null,
                                  ),
                                ),
                              ),
                              Expanded(
                                child: _StatusCell(
                                  label: context.tr('Location'),
                                  child: region.isNotEmpty
                                      ? Tooltip(
                                          message: region,
                                          child: Text(
                                            region,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: _statusCellStyle(context),
                                          ),
                                        )
                                      : loading
                                      ? SkeletonText(
                                          width: 96,
                                          style: _statusCellStyle(context),
                                        )
                                      : Text(
                                          '—',
                                          maxLines: 1,
                                          style: _statusCellStyle(context),
                                        ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 88,
                      child: Center(
                        // FlClash's `_StartToggle` gets `enabled: hasProfile` —
                        // the button stays blue and pressable through the whole
                        // transition, and the morph follows the tap intent on
                        // the tap frame (the transition IS the feedback).
                        child: AnimatedSwitcher(
                          duration: context.motionDuration(
                            const Duration(milliseconds: 200),
                          ),
                          child: remote
                              ? const GlyphIcon(
                                  AppGlyphs.proxies,
                                  key: ValueKey('remote'),
                                  size: 60,
                                )
                              : RepaintBoundary(
                                  child: StartToggle(
                                    key: const ValueKey('toggle'),
                                    size: 88,
                                    enabled:
                                        running ||
                                        selectedConfiguration != null,
                                    running: runTarget,
                                    suspended: false,
                                    onTap: _toggle,
                                    onTurnChanged: _onTurnChanged,
                                  ),
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// FlClash's `DashboardShadows.e1` for the status card. CSS blur is twice its
/// sigma; Flutter turns blur radius r into sigma 0.577r+0.5, so convert it.
List<BoxShadow> _statusCardShadows(BuildContext context) {
  double blur(double cssBlur) => cssBlur <= 1 ? 0 : (cssBlur / 2 - .5) / .57735;
  BoxShadow shadow(int alpha, double y, double cssBlur, [double spread = 0]) =>
      BoxShadow(
        color: Color.fromARGB(alpha, 0, 0, 0),
        offset: Offset(0, y),
        blurRadius: blur(cssBlur),
        spreadRadius: spread,
      );
  return context.colorScheme.brightness == Brightness.dark
      ? [shadow(0x80, 1, 2), shadow(0x8C, 10, 28, -6)]
      : [shadow(0x0D, .5, 1), shadow(0x0A, 2, 6), shadow(0x17, 12, 32, -6)];
}

/// `ShapeDecoration`'s shadows double-darken beneath an opaque superellipse;
/// FlClash paints each shadow through the border's interior and lets the card
/// fill cover the centre, so the rim stays clean under Impeller.
class _StatusCardShadowPainter extends CustomPainter {
  const _StatusCardShadowPainter({
    required this.shape,
    required this.shadows,
    required this.textDirection,
  });

  final RoundedSuperellipseBorder shape;
  final List<BoxShadow> shadows;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final shadow in shadows) {
      shape.paintInterior(
        canvas,
        rect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
        textDirection: textDirection,
      );
    }
  }

  @override
  bool shouldRepaint(_StatusCardShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      !listEquals(oldDelegate.shadows, shadows) ||
      oldDelegate.textDirection != textDirection;
}

/// FlClash stops shrinking at 75% so a long IPv6 address remains readable.
class _IpText extends StatelessWidget {
  const _IpText({required this.ip, required this.style});
  final String ip;
  final TextStyle style;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = MeasureScope.of(context)
          .computeTextSize(Text(ip, style: style))
          .width;
      if (width * .75 <= constraints.maxWidth) {
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(ip, maxLines: 1, style: style),
        );
      }
      return TooltipText(
        text: Text(
          ip,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      );
    },
  );
}

/// The regional-indicator emoji for a two-letter ISO code, the way Bettbox's network card shows the flag.
String _countryCodeToEmoji(String? code) {
  if (code == null || code.length != 2) return code ?? '';
  final first = code.codeUnitAt(0) - 0x41 + 0x1F1E6;
  final second = code.codeUnitAt(1) - 0x41 + 0x1F1E6;
  return String.fromCharCodes([first, second]);
}

class _CountryBadge extends StatefulWidget {
  const _CountryBadge({
    this.country,
    required this.active,
    required this.checking,
    this.onRefresh,
  });
  final String? country;
  final bool active, checking;
  final VoidCallback? onRefresh;
  @override
  State<_CountryBadge> createState() => _CountryBadgeState();
}

class _CountryBadgeState extends State<_CountryBadge>
    with SingleTickerProviderStateMixin {
  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1500),
  );
  bool _hovered = false, _focused = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _spin();
  }

  @override
  void didUpdateWidget(_CountryBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.checking != widget.checking) _spin();
  }

  void _spin() {
    if (context.disableAnimations) {
      _turn.value = 0;
    } else if (widget.checking) {
      _turn.repeat();
    } else {
      final rest = (_turn.value * 4).ceil() / 4;
      _turn.animateTo(
        rest,
        duration: const Duration(milliseconds: 1500) * (rest - _turn.value),
      );
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = widget.active
        ? context.colorScheme.onSurface
        : context.colorScheme.onSurfaceVariant;
    final enabled = widget.onRefresh != null;
    final country = widget.country?.trim();
    final code = country == null || country.isEmpty
        ? null
        : country.toUpperCase();
    // Two-letter ISO codes render as regional-indicator emoji; anything else keeps its text.
    final showsFlag = code != null && code.length == 2;
    final background = Color.alphaBlend(
      color.withValues(alpha: enabled && _hovered ? .08 : 0),
      SurfaceLevel.inset.colorOf(context.colorScheme),
    );
    return Tooltip(
      message: context.tr('Retry'),
      child: Semantics(
        button: true,
        label: context.tr('Retry'),
        enabled: enabled,
        child: PressRegion(
          onTap: widget.onRefresh,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: AnimatedBuilder(
              animation: _turn,
              builder: (_, child) {
                final rotation = _turn.value * 2 * math.pi;
                return ShapeBadge(
                  shape: MaterialShapes.clover4Leaf,
                  color: background,
                  size: 48,
                  rotation: rotation,
                  ring: _focused ? focusRingSide(context.colorScheme) : null,
                  child: child,
                );
              },
              child: code == null
                  ? GlyphIcon(AppGlyphs.proxies, size: 48 * .42, color: color)
                  : showsFlag
                  ? FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _countryCodeToEmoji(code),
                        key: const Key('country-badge-flag'),
                        // Bundled Twemoji: Android ROMs without flag emoji in their
                        // system font would otherwise render two boxed letters.
                        style: const TextStyle(
                          fontSize: 24,
                          fontFamily: 'Twemoji',
                          fontFamilyFallback: ['Twemoji'],
                        ),
                      ),
                    )
                  : Text(
                      code,
                      maxLines: 1,
                      style: AppTextStyle.footnote
                          .of(context, emphasized: true)
                          .copyWith(
                            color: color,
                            letterSpacing: .04 * AppTextStyle.footnote.size,
                          ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

TextStyle _statusLabelStyle(BuildContext context) => AppTextStyle.caption1
    .of(context)
    .toTabular
    .copyWith(color: context.colorScheme.onSurfaceVariant);
TextStyle _statusCellStyle(BuildContext context) =>
    AppTextStyle.subheadline.of(context, emphasized: true).toTabular;

class _StatusCell extends StatelessWidget {
  const _StatusCell({required this.label, required this.child});
  final String label;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        context.tr(label),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: _statusLabelStyle(context),
      ),
      const SizedBox(height: 2),
      child,
    ],
  );
}

class RuntimeValue extends StatefulWidget {
  const RuntimeValue({super.key, this.uptime, this.startedAt});

  /// The service's own elapsed time, preferred over [startedAt]: it comes from
  /// the core, so a wall-clock jump cannot make the figure jump or go negative.
  final Duration? uptime;

  /// The fallback when the control cannot report an elapsed time.
  final int? startedAt;
  @override
  State<RuntimeValue> createState() => RuntimeValueState();
}

class RuntimeValueState extends State<RuntimeValue>
    with WidgetsBindingObserver {
  Timer? _timer;
  bool _pageActive = true;

  /// The last service snapshot and when it was taken: ticks add the local
  /// elapsed time to it, and every rebuild re-syncs from the service.
  Duration? _base;
  DateTime? _syncedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sync();
    _schedule();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = PageActivityScope.isActiveOf(context);
    if (active == _pageActive) return;
    _pageActive = active;
    _schedule();
    if (active) {
      // Catch up instead of showing the frozen figure from the covered tab;
      // the build that follows this dependency change paints it.
      _sync();
    }
  }

  void _sync() {
    _base = widget.uptime;
    _syncedAt = DateTime.now();
  }

  @override
  void didUpdateWidget(RuntimeValue oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uptime != widget.uptime ||
        oldWidget.startedAt != widget.startedAt) {
      _sync();
    }
  }

  /// The clock only ticks while both the app and its page are showable: a
  /// backgrounded app or a tab covered by PageSwitcher stops waking up every
  /// second to format a time nobody is reading.
  void _schedule() {
    _timer?.cancel();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (_pageActive &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _elapsed != null) setState(() {});
      });
    }
  }

  Duration? get _elapsed {
    final base = _base;
    if (base != null) {
      final syncedAt = _syncedAt;
      if (syncedAt == null) return base;
      final extra = DateTime.now().difference(syncedAt);
      return extra.isNegative ? base : base + extra;
    }
    final startedAt = widget.startedAt;
    if (startedAt == null) return null;
    final elapsed = DateTime.now().millisecondsSinceEpoch - startedAt;
    return Duration(milliseconds: elapsed < 0 ? 0 : elapsed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _schedule();
    if (state == AppLifecycleState.resumed && mounted) {
      _sync();
      setState(() {});
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final elapsed = _elapsed;
    final seconds = elapsed == null
        ? 0
        : math.min(999 * 3600 + 59 * 60 + 59, math.max(0, elapsed.inSeconds));
    final text = elapsed == null
        ? '—'
        : [
            seconds ~/ 3600,
            seconds ~/ 60 % 60,
            seconds % 60,
          ].map((n) => n.toString().padLeft(2, '0')).join(':');
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: _statusCellStyle(context),
    );
  }
}

class EgressDetails extends StatelessWidget {
  const EgressDetails({super.key, required this.info, this.updates, this.read});
  final Json info;
  final ValueListenable<int>? updates;

  /// Reads the panel's *current* egress. `info` is only the open-time
  /// snapshot; the [updates] notifier fires when a refreshed answer replaces
  /// it, and without this the rebuilt page kept showing the stale copy.
  final Json Function()? read;
  @override
  Widget build(BuildContext context) => updates == null
      ? _page(context)
      : ValueListenableBuilder<int>(
          valueListenable: updates!,
          builder: (context, _, _) => _page(context),
        );
  Widget _page(BuildContext context) {
    final info = read?.call() ?? this.info;
    // The live answer can be replaced while the sheet is open; an answer with no
    // string IP (an error/route payload) must disable Copy, not throw on the cast.
    final ip = info['ip'];
    return BoxPage(
      title: 'Outbound IP',
      actions: [
        IconButtonData(
          glyph: AppGlyphs.copy,
          tooltip: context.tr('Copy'),
          onPressed: ip is String
              ? () => Clipboard.setData(ClipboardData(text: ip))
              : null,
        ),
      ],
      children: [
        DetailRows({
          'IP': info['ip'], 'Country': info['countryName'] ?? info['country'],
          if (info['city'] != null) 'City': info['city'],
          if (info['region'] != null) 'Region': info['region'],
          'Organization': info['organization'],
          if (info['isp'] != null) 'ISP': info['isp'],
          'ASN': info['asn'],
          'Type': context.tr(
            info['type'] is String ? info['type'] as String : 'Unknown type',
          ),
          'IP source': info['ipSource'],
          'Last checked': localDate(_latestCheckTimestamp(info)),
        }),
      ],
    );
  }
}

/// The egress probe's own stamp for the details sheet's "last checked" row.
num? _latestCheckTimestamp(Json info) => info['checkedAt'] as num?;
