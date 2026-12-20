// The app shell: the root widget tree (BoxApp) and the home navigation shell
// (HomePage), moved out of the process entrypoint so widget tests can pump the
// real app without importing `main.dart` — importing the process entry pulls
// in service-main registration and the startup side effects, which tests must
// not depend on. Widget tests import this file instead of the entrypoint;
// only `main.dart` itself wires the controller and calls runApp.
import 'dart:async';

import 'package:flutter/foundation.dart'
    show debugPrint, defaultTargetPlatform, kDebugMode;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app_view_scope.dart';
import 'common/refresh_gate.dart';
import 'common/vpn_watch_armer.dart';
import 'providers/box_providers.dart';
import 'widgets.dart';
import 'pages/dashboard_page.dart';
import 'pages/backup_page.dart';
import 'pages/proxies_page.dart';
import 'pages/configurations.dart';
import 'pages/tools_page.dart';
import 'pages/vpn_auth.dart';
import 'theme_settings.dart';
import 'components/page_switcher.dart';
import 'services/boot_guard.dart';
import 'services/missed_subscription_check.dart';

/// The process owner of the app's [BoxController].
///
/// `main.dart` builds the controller once and hands it to this object; a
/// [BoxApp] only borrows it. That keeps the controller's lifetime out of
/// `_BoxAppState`: replacing or re-pumping the shell no longer closes a
/// controller that the next shell (or a still-cancelling VPN-auth subscription)
/// is using, and the process-level document owner never ends up pointing at a
/// disposed store.
///
/// [dispose] is the only place that closes the controller, and it is async on
/// purpose: the mounted shell registers its own teardown with [attachUi] (the
/// VPN-auth status subscription, which dispatches through the controller), and
/// [dispose] awaits that before closing. A widget-local owner (the default when
/// [BoxApp.owner] is omitted, as most widget tests do) keeps the same order.
class AppControllerOwner {
  AppControllerOwner(this.controller);

  /// The single controller this owner closes.
  final BoxController controller;

  Future<void> Function()? _uiTeardown;
  Future<void>? _uiTeardownDone;
  Future<void>? _disposal;

  /// Registers the mounted shell's teardown, replacing any previous one.
  void attachUi(Future<void> Function() teardown) {
    _uiTeardown = teardown;
    _uiTeardownDone = null;
  }

  /// Runs the registered shell teardown once; a later [dispose] awaits the same
  /// future instead of racing it.
  Future<void> disposeUi() {
    final pending = _uiTeardownDone;
    if (pending != null) return pending;
    final teardown = _uiTeardown;
    _uiTeardown = null;
    return _uiTeardownDone = teardown == null
        ? Future<void>.value()
        : teardown();
  }

  /// Closes [controller] once, after the shell teardown has finished.
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    await disposeUi();
    controller.dispose();
  }
}

class BoxApp extends StatefulWidget {
  const BoxApp({super.key, required this.controller, this.owner});

  /// The app's controller: [owner]'s when one is supplied, otherwise owned by
  /// this widget for its lifetime (the widget-test path).
  final BoxController controller;

  /// The process owner from `main.dart`. Omitted by widget tests, which get a
  /// widget-local owner and the same ordered teardown on unmount.
  final AppControllerOwner? owner;

  @override
  State<BoxApp> createState() => _BoxAppState();
}

class _BoxAppState extends State<BoxApp> with WidgetsBindingObserver {
  late final AppControllerOwner _owner;
  late final bool _ownsOwner;
  final _banner = GlobalKey<_BannerBridgeState>();
  final _navigatorKey = GlobalKey<NavigatorState>();
  StreamSubscription<BoxMessageEvent>? _messages;
  StreamSubscription<Json>? _reports;

  /// The watcher belongs to a Go Instance, so a stop/start (or a reload that
  /// rebuilds the instance) needs a new arm. The run key is the dashboard's
  /// `startedAt`, cleared on stop; the policy handles the "no endpoint yet"
  /// false answer with a bounded retry instead of latching true forever.
  late final VpnWatchArmer _vpnWatchArmer = VpnWatchArmer(
    runKey: _vpnWatchRunKey,
    arm: () => widget.controller.vpnWatchStatus(),
    // The armer already retries a failed arm; surfacing it as well raised an
    // error dialog for a watch that was simply arriving with the new core. A
    // refusal the kernel answered while the box was swapping is classified
    // unanswered, and an unanswered call is not a failure the user can act on —
    // the retry owns it. Anything else still reaches the report sink.
    onError: (error) {
      if (!vpnWatchErrorIsReportable(error)) return;
      widget.controller.report(error);
    },
  );

  /// Bettbox's missed-update catch-up: the subscriptions that became due while
  /// the app was closed are refreshed when the UI comes back (5 s after
  /// resume, at most once a minute). Bettbox arms this only on the resumed
  /// callback, so this does too. The controller method is a no-op on an engine
  /// without the document owner, so widget tests stay silent.
  late final MissedSubscriptionCheck _missedSubscriptions =
      MissedSubscriptionCheck(
        run: () async {
          await widget.controller.refreshDueSubscriptions();
        },
      );

  /// Bettbox's foreground profiles timer: every 24 h while the app is in front,
  /// refresh the subscriptions whose interval elapsed. It is cancelled when the
  /// app leaves the foreground and recreated on the next resume (a fresh 24 h
  /// period), exactly like `_autoUpdateProfilesTask` in Bettbox.
  Timer? _autoRefreshTimer;

  void _syncAutoRefreshTimer({AppLifecycleState? state}) {
    final current = state ?? WidgetsBinding.instance.lifecycleState;
    final resumed = current == null || current == AppLifecycleState.resumed;
    final shouldRun = resumed && widget.controller.subscriptionRuntime != null;
    if (!shouldRun) {
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
      return;
    }
    _autoRefreshTimer ??= Timer.periodic(const Duration(hours: 24), (_) {
      unawaited(_runAutoRefresh());
    });
  }

  Future<void> _runAutoRefresh() async {
    try {
      await widget.controller.refreshDueSubscriptions();
    } catch (error) {
      debugPrint('subscription auto-refresh failed: $error');
    }
  }

  String? _vpnWatchRunKey() {
    final box = widget.controller;
    if (!box.running) return null;
    final startedAt = (box.dashboard['startedAt'] as num?)?.toInt() ?? 0;
    if (startedAt <= 0) return null;
    // A reload can replace the instance without moving `startedAt` (the host
    // keeps the connected-at stamp). The route version moves with every
    // selection, mode, route and reload, so it is part of the run identity.
    return '$startedAt:${box.routeVersion ?? 0}';
  }

  /// The one queue of pushed VPN sign-in challenges. It presents a challenge
  /// sheet from the app shell (so one arriving over another screen is queued),
  /// and publishes the current pending challenge so the dashboard hint can be
  /// tapped as a manual fallback. Never holds answers.
  late final VpnAuthHost _vpnAuthHost = VpnAuthHost(
    VpnAuthCoordinator(present: _presentVpnChallenge),
    ValueNotifier<VpnChallenge?>(null),
  );

  /// Last screen-off value actually sent to the core. `inactive` is still on
  /// screen (a shade/dialog), so it must not flip this: only a hidden app makes
  /// the auto-selectors probe less often. This is a UI-lifecycle backgrounding
  /// hint only — device doze is driven by the Android host via setDoze.
  /// Tracked here so a burst of lifecycle callbacks cannot spam the action bus
  /// with repeated identical writes.
  bool _screenOffSent = false;

  /// Whether the background memory trim was already sent for this
  /// backgrounding. Like [_screenOffSent] this is a transition guard: `hidden`
  /// arrives before `paused`, and a burst of lifecycle callbacks must not
  /// spam the action bus (or fight the service engine's own trim cooldown).
  bool _backgroundTrimSent = false;

  /// Startup-attempt bookkeeping (FlClash's boot guard): a launch that dies
  /// before the UI is up is recorded, and the next launch starts degraded
  /// instead of repeating whatever killed it.
  late final BootGuard _bootGuard = BootGuard(
    store: PreferencesBootRecordStore(
      readValue: () => widget.controller.preferences[BootGuard.preferenceKey],
      writeValue: (value) async {
        await widget.controller.setPreferences({
          BootGuard.preferenceKey: value,
        });
      },
    ),
  );

  /// Releases the VPN-auth status subscription before the controller closes.
  ///
  /// `cancel()` detaches the stream subscription synchronously, so no status
  /// can dispatch through the controller after this call returns; only its
  /// bookkeeping future may still be pending. That future is deliberately not
  /// awaited: a broadcast-stream cancel future is not delivered under the
  /// fake-async zone widget tests run in, and the synchronous detach is the
  /// ordering guarantee the teardown needs.
  Future<void> _releaseVpnAuthHost() {
    unawaited(_vpnAuthHost.dispose());
    return Future<void>.value();
  }

  /// Presents one challenge as a dialog and routes its submit/cancel through
  /// the controller. The dialog itself never pops — it reports the outcome and
  /// this host decides: a successful submit/cancel closes it and clears the
  /// hint, a failed one throws back into the sheet so its fields stay put.
  Future<void> _presentVpnChallenge(VpnChallenge challenge) async {
    // BannerHost sits above the Navigator, so its context cannot push a dialog.
    final outerContext = _navigatorKey.currentContext;
    if (outerContext == null) return;
    final box = widget.controller;
    // The hint tracks what is on screen so a tap can reopen it.
    _vpnAuthHost.pending.value = challenge;
    var settled = false;

    try {
      await showVpnChallengeDialog(
        // ignore: use_build_context_synchronously — captured synchronously above.
        outerContext,
        challenge: challenge,
        onSubmit: (answer) async {
          await box.vpnSubmitChallenge(
            challenge.endpointTag,
            challenge.id,
            answer,
          );
          settled = true;
          // ignore: use_build_context_synchronously
          if (outerContext.mounted) Navigator.pop(outerContext);
        },
        onCancel: () async {
          await box.vpnCancelChallenge(challenge.endpointTag, challenge.id);
          settled = true;
          // ignore: use_build_context_synchronously
          if (outerContext.mounted) Navigator.pop(outerContext);
        },
        onOpenUrl: (url) => box.openUrl(url),
      );
    } finally {
      if (_vpnAuthHost.pending.value?.id == challenge.id && settled) {
        _vpnAuthHost.pending.value = null;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _owner = widget.owner ?? AppControllerOwner(widget.controller);
    _ownsOwner = widget.owner == null;
    assert(identical(_owner.controller, widget.controller));
    _owner.attachUi(_releaseVpnAuthHost);
    WidgetsBinding.instance.addObserver(this);
    _messages = widget.controller.messageEvents.listen((message) {
      _banner.currentState?.host?.show(
        message.text,
        level: switch (message.level) {
          BoxMessageLevel.info => BannerLevel.info,
          BoxMessageLevel.warning => BannerLevel.warning,
          BoxMessageLevel.error => BannerLevel.error,
        },
      );
    });
    // A subscription update's change window (SubscriptionReportDialog): the
    // report body selectable, a copy action beside OK.
    _reports = widget.controller.subscriptionReports.listen((report) {
      final context = _navigatorKey.currentContext;
      if (context == null || !mounted) return;
      final text = report['text']?.toString() ?? '';
      // The listener captures its context synchronously; the dialog owns the
      // context used by its deferred builder and actions.
      showAppDialog<void>(
        // ignore: use_build_context_synchronously
        context,
        child: Builder(
          builder: (dialogContext) => AlertDialog(
            title:
                report['title']?.toString() ??
                dialogContext.tr('Change of configuration'),
            child: SelectableText(
              text.trim().isEmpty ? dialogContext.tr('Nothing changed') : text,
            ),
            actions: [
              TextButton(
                onPressed: () =>
                    Clipboard.setData(ClipboardData(text: text.trim())),
                child: Text(dialogContext.tr('Copy')),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(dialogContext.tr('OK')),
              ),
            ],
          ),
        ),
      );
    });
    // A pushed challenge must be queued app-wide, not just on the dashboard.
    // The Go watcher is armed once the tunnel is up (see _maybeArmVpnWatch);
    // arming at startup would attach a kernel no core has started and leave a
    // retry loop spinning behind every screen.
    _vpnAuthHost.coordinator.start(widget.controller.vpnStatuses);
    widget.controller.addListener(_maybeArmVpnWatch);
    _syncAutoRefreshTimer();
    unawaited(_startup());
  }

  /// First attach, then the boot guard, then whatever this launch does by itself.
  ///
  /// `initialize()` is what loads `preferences`, so the guard cannot read its
  /// marker before it; everything after it runs in the same order for every
  /// launch, which is what makes a marker meaningful.
  Future<void> _startup() async {
    await widget.controller.initialize();
    if (!mounted) return;
    await _runBootGuard();
    if (!mounted) return;
    _markRunningWhenUp();
  }

  Future<void> _runBootGuard() async {
    final box = widget.controller;
    final profileId = box.selectedConfigurationId > 0
        ? box.selectedConfigurationId
        : null;
    BootDecision decision;
    try {
      decision = await _bootGuard.evaluate(profileId: profileId);
    } catch (error) {
      // Bookkeeping must never be the reason a launch fails: without a marker
      // the app behaves as it always did.
      box.report(error);
      return;
    }
    if (decision.isDegraded) {
      _showBootNotice(decision);
      // FlClash's clearProfile: forget the selection so nothing re-arms the
      // profile that just crashed the launch. The authority is the selection
      // document the next build reads, so that is what gets cleared.
      if (decision.recovery == BootRecovery.clearProfile) {
        unawaited(box.clearSelection());
      }
      return;
    }
    await _autoStartOnLaunch(decision);
  }

  /// The launch-time automatic start, gated by the guard.
  ///
  /// There is deliberately no start here today: when the Android service starts
  /// (a tap, the tile, a widget, the boot receiver) the service engine brings the
  /// core up by itself, and a launcher launch only attaches to what is already
  /// running. Keeping the decision in one place means the day an auto-connect
  /// lands it has this gate rather than its own private check.
  Future<void> _autoStartOnLaunch(BootDecision decision) async {
    // The guard's answer is final: a degraded launch does no automatic work.
    if (decision.isDegraded) return;
    final profileId = widget.controller.selectedConfigurationId;
    await _bootGuard.markAttempt(profileId: profileId > 0 ? profileId : null);
  }

  /// Arms the Go status watcher for the current core run. Best effort: a
  /// failure leaves the dashboard hint as the manual fallback. The policy keeps
  /// one watch per run key and retries a "no endpoint yet" answer a bounded
  /// number of times; it resets itself as soon as the tunnel stops.
  void _maybeArmVpnWatch() {
    unawaited(_vpnWatchArmer.onState());
  }

  /// Wall-clock start of the [_markRunningWhenUp] poll; the loop stops re-arming
  /// after [_markRunningDeadline] so a host that never answers `ready` and never
  /// errors cannot leave a post-frame callback alive for the whole session.
  DateTime? _markRunningStartedAt;
  static const _markRunningDeadline = Duration(minutes: 5);

  /// The UI is really up: `ready` (or the error screen that replaces it) has
  /// painted. Marking earlier would turn every slow start into a recorded crash.
  void _markRunningWhenUp() {
    if (!mounted) return;
    final box = widget.controller;
    if (!box.ready && box.startupError == null) {
      final startedAt = _markRunningStartedAt ??= DateTime.now();
      if (DateTime.now().difference(startedAt) < _markRunningDeadline) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _markRunningWhenUp(),
        );
      } else {
        // A wedged service engine: stop waiting and leave one line behind
        // instead of one callback per frame. The launch is not marked up.
        debugPrint(
          'boot guard: the host never became ready; '
          'stopped waiting to mark this launch up',
        );
      }
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_bootGuard.markRunning().then((_) {}, onError: (Object _) {}));
    });
  }

  void _showBootNotice(BootDecision decision, [int attempt = 0]) {
    final state = _banner.currentState?.host;
    final context = state?.context;
    if (state == null || context == null) {
      // The guard runs as soon as the host answers `ready`, which can be before
      // the shell has built its banner host. A few frames is enough; past that
      // the notice is dropped rather than held against a teardown.
      if (attempt < 30) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showBootNotice(decision, attempt + 1);
        });
      }
      return;
    }
    state.show(
      decision.recovery == BootRecovery.clearProfile
          ? context.tr(
              'The previous launch kept failing, so the remembered profile was cleared. Start the tunnel when you are ready.',
            )
          : context.tr(
              'The previous launch was interrupted before the app was ready. Nothing was started automatically this time.',
            ),
      level: decision.recovery == BootRecovery.clearProfile
          ? BannerLevel.error
          : BannerLevel.warning,
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _messages?.cancel();
    _reports?.cancel();
    widget.controller.removeListener(_maybeArmVpnWatch);
    _vpnWatchArmer.dispose();
    _missedSubscriptions.dispose();
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    // The VPN-auth subscription dispatches through the controller, so its
    // teardown is awaited before the controller can close. A process owner
    // (main.dart) outlives this widget; only a widget-local owner closes its
    // controller here.
    unawaited(_owner.disposeUi());
    if (_ownsOwner) unawaited(_owner.dispose());
    super.dispose();
  }

  final _themes = <String, ThemeData>{};

  @override
  void didChangeLocales(List<Locale>? locales) => setState(_themes.clear);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // Keep ingesting bridge events either way; only a hidden app holds their
    // rebuilds. `inactive` is still on screen (split screen, the shade, a system
    // dialog), and FlClash keeps its dashboard live there — the speed card used
    // to freeze the moment another window took focus.
    final suspended = RefreshGate.suspendedFor(state);
    // The host keeps its 1 s ticker running either way; this only tells it
    // whether a snapshot is worth building (FlClash's UI-only dashboard poll).
    widget.controller.setUiVisible(!suspended);
    _syncScreenOff(state);
    _syncBackgroundMemoryTrim(state);
    if (suspended) {
      widget.controller.suspendRefreshes();
    } else {
      widget.controller.resumeRefreshes();
    }
    if (state == AppLifecycleState.resumed) {
      // Bettbox re-checks missed subscription updates on every foreground
      // (`_scheduleMissedUpdateCheck`) and cancels the pending check the
      // moment the app leaves it (inactive included).
      _missedSubscriptions.schedule();
    } else {
      _missedSubscriptions.cancel();
    }
    _syncAutoRefreshTimer(state: state);
  }

  /// Sends the screen-off hint only on a real transition. The kernel may not
  /// have attached yet (a cold start, or no VPN has ever run); that is not an
  /// error worth surfacing to the user, but the flag is still updated so a
  /// later resumed callback does not replay a stale "on" write.
  void _syncScreenOff(AppLifecycleState state) {
    final off = switch (state) {
      AppLifecycleState.paused ||
      AppLifecycleState.hidden ||
      AppLifecycleState.detached => true,
      AppLifecycleState.resumed => false,
      // `inactive` is visible: keep the last value.
      AppLifecycleState.inactive => _screenOffSent,
    };
    if (off == _screenOffSent) return;
    _screenOffSent = off;
    unawaited(
      widget.controller.setScreenOff(off).then((_) {}, onError: (_) {}),
    );
  }

  /// One idle-only kernel trim when the app goes to background (the
  /// `forceGc` action with `idleOnly: true`: a light Go GC plus the platform's
  /// native allocator purge, refused by the Go side while a VPN instance
  /// runs), then a `memoryMetrics` snapshot of the state it left behind.
  ///
  /// Fire-and-forget: nothing here may delay the lifecycle callback, and a
  /// failure (bus not attached, core still starting) is only a debugPrint —
  /// the service engine runs its own trims, this is the UI side's extra pass.
  void _syncBackgroundMemoryTrim(AppLifecycleState state) {
    final background = switch (state) {
      AppLifecycleState.hidden ||
      AppLifecycleState.paused ||
      AppLifecycleState.detached => true,
      AppLifecycleState.resumed => false,
      // `inactive` is still on screen: keep the last value.
      AppLifecycleState.inactive => _backgroundTrimSent,
    };
    if (background == _backgroundTrimSent) return;
    _backgroundTrimSent = background;
    if (!background) return;
    unawaited(() async {
      try {
        final gc = await widget.controller.forceGcIdle();
        final metrics = await widget.controller.memoryMetrics();
        if (kDebugMode) {
          debugPrint(
            'background memory trim: collected=${gc.collected} '
            'idle=${gc.idle} goroutines=${metrics.goroutines}',
          );
        }
      } catch (error) {
        debugPrint('background memory trim failed: $error');
      }
    }());
  }

  /// Prism's theme is the only one: every page, component and control in this
  /// app reads it, so there is no parallel Material scheme to keep in sync.
  ThemeData _theme(Brightness brightness) {
    final prefs = widget.controller.preferences;
    final scheme = appColorScheme(widget.controller, brightness);
    final family = prefs['fontFamily'] as String?;
    final key = "$brightness:${scheme.hashCode}:$family";
    final fallback = appFontFamilyFallback(
      platform: defaultTargetPlatform,
      locales: WidgetsBinding.instance.platformDispatcher.locales,
      fontFamily: family,
    );
    return _themes.putIfAbsent(
      key,
      // The theme takes its elevated scheme from the color scheme itself, as
      // upstream's does; a dark mode no longer opts in by hand.
      () => ThemeData(
        colorScheme: scheme,
        fontFamily: family,
        fontFamilyFallback: fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      boxControllerProvider.overrideWithValue(widget.controller),
      vpnAuthHostProvider.overrideWithValue(_vpnAuthHost),
    ],
    child: BoxScope(
      controller: widget.controller,
      // The theme reads the preferences through the provider layer: rebuilds on
      // an appearance change are the provider notification's job now.
      child: Consumer(
        builder: (context, ref, _) {
          final prefs = ref.watch(preferencesProvider);
          final media = MediaQuery.of(context);
          final scale = appTextScale(
            prefs,
            media.textScaler.scale(1),
          ).clamp(.8, 1.4);
          final glass = (prefs['liquidGlass'] ?? 'none');
          return PrismApp(
            navigatorKey: _navigatorKey,
            title: 'Flrone',
            debugShowCheckedModeBanner: false,
            // Phones get the ordinary touch layout; tablets, desktop-width
            // windows and Android TV (typically 960x540 or wider) get Prism's
            // remote-focus traversal and visible focus ring.
            remoteFocus: media.size.width >= 600,
            theme: _theme(Brightness.light),
            darkTheme: _theme(Brightness.dark),
            themeMode: ThemeMode.values.firstWhere(
              (mode) => mode.name == prefs['theme'],
              orElse: () => ThemeMode.system,
            ),
            supportedLocales: const [Locale('en'), Locale('zh')],
            localizationsDelegates: const [
              BoxUiDelegate(),
              GlobalWidgetsLocalizations.delegate,
            ],
            textScale: scale,
            minTextScale: .8,
            maxTextScale: 1.4,
            liquidGlass: glass == 'none'
                ? null
                : (glass == 'ultra'
                      ? LiquidGlassQuality.ultra
                      : LiquidGlassQuality.standard),
            stackedBanners: media.size.width >= 600,
            // Banners hang below the page bar so they never cover its buttons.
            bannerTopInset: media.padding.top + pageToolbarHeight,
            // Prism no longer derives the viewport scope or hands out its
            // banner host: the app's builder owns both, as FlClash's does.
            builder: (context, child) => withAppViewScope(
              context,
              _BannerBridge(
                key: _banner,
                child: child ?? const SizedBox.shrink(),
              ),
            ),
            home: widget.controller.ready
                ? const HomePage()
                : Surface(
                    color: context.colorScheme.surface,
                    child: SafeArea(
                      child: Center(
                        child: widget.controller.startupError == null
                            ? const ActivityIndicator()
                            : ErrorState(
                                widget.controller.startupError!,
                                retry: widget.controller.initialize,
                              ),
                      ),
                    ),
                  ),
          );
        },
      ),
    ),
  );
}

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});
  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  int _index = 0;

  /// The desktop sidebar starts labelled — the app has no other textual
  /// navigation — and its toggle collapses it to icons.
  bool _sidebarExpanded = true;
  StreamSubscription<IntentAvailableEvent>? _intents;
  BoxController? _box;
  bool _handlingIntent = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_box != null) return;
    _box = ref.read(boxControllerProvider);
    _intents = _box!.intents.listen((_) => _drainIntents());
    WidgetsBinding.instance.addPostFrameCallback((_) => _drainIntents());
  }

  Future<void> _drainIntents() async {
    if (_handlingIntent || !mounted) return;
    _handlingIntent = true;
    try {
      while (mounted && _box!.pendingIntents.isNotEmpty) {
        await _import(_box!.pendingIntents.removeAt(0));
      }
    } finally {
      _handlingIntent = false;
    }
  }

  Future<void> _import(String uri) async {
    try {
      // A file the platform handed us: the host reads it and says which it is, because a .thrbackup is a
      // binary container the config importer cannot parse and a document is text it can.
      if (uri.startsWith('content://') || uri.startsWith('file://')) {
        final data = json(await _box!.filesOpen(uri));
        final backup = json(data['backup']);
        if (backup.isNotEmpty) {
          if (mounted) await restoreBackupFile(context, backup, box: _box!);
        } else if (mounted) {
          await openForm(context, ConfigurationForm(initial: data));
        }
        return;
      }
      final data = json(await _box!.configurationDecodeIntent(uri));
      if (mounted) await openForm(context, ConfigurationForm(initial: data));
    } catch (error) {
      _box!.report(error);
    }
  }

  @override
  void dispose() {
    _intents?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mobile = context.isMobileView;
    // Watch the two preference values the shell actually renders. Watching the
    // whole provider would rebuild the navigation and page host for unrelated
    // preferences (proxy selection, log level) as well as a start/stop.
    final floating = ref.watch(
      preferencesProvider.select(
        (prefs) => prefs['floatingNavigation'] != false,
      ),
    );
    final tabAnimation = ref.watch(preferencesProvider.select(tabAnimationOf));
    // A tab exists only when the host answers for it; the Proxies tab needs selector groups.
    final caps = ref.watch(capabilitiesProvider);
    final items = <(String, Glyph)>[
      ('Dashboard', AppGlyphs.dashboard),
      if (caps.of('proxyGroups')) ('Proxies', AppGlyphs.proxies),
      ('Profiles', AppGlyphs.profiles),
      ('Tools', AppGlyphs.tools),
    ];
    final pages = <Widget>[
      const DashboardPage(),
      if (caps.of('proxyGroups')) const ProxiesPage(),
      const ConfigurationsPage(),
      const ToolsPage(),
    ];
    // Pruning a tab that the user was standing on must not leave the index past the end.
    final index = _index.clamp(0, pages.length - 1);
    final content = PageSwitcher(
      index: index,
      animation: tabAnimation,
      onSelected: (index) => setState(() => _index = index),
      children: [
        for (var i = 0; i < pages.length; i++)
          TickerMode(
            enabled: i == index,
            child: PageActivityScope(isActive: i == index, child: pages[i]),
          ),
      ],
    );
    // The shell is a bare surface: every page brings its own prism bar.
    return Surface(
      color: context.colorScheme.surface,
      child: Row(
        children: [
          if (!mobile)
            NavigationSidebar(
              selectedIndex: index,
              expanded: _sidebarExpanded,
              onSelected: (index) => setState(() => _index = index),
              onToggle: () =>
                  setState(() => _sidebarExpanded = !_sidebarExpanded),
              destinations: [
                for (final item in items)
                  SidebarDestination(
                    glyph: item.$2,
                    label: context.tr(item.$1),
                  ),
              ],
            ),
          Expanded(
            child: Column(
              children: [
                Expanded(
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: BottomInsetScope(
                          inset: mobile && floating
                              ? NavigationDock.insetOf(context)
                              : 0,
                          child: MediaQuery.removePadding(
                            context: context,
                            removeBottom: mobile,
                            removeLeft: mobile,
                            removeRight: mobile,
                            child: content,
                          ),
                        ),
                      ),
                      if (mobile && floating)
                        PositionedDirectional(
                          start: 0,
                          end: 0,
                          bottom: 0,
                          child: NavigationDock(
                            selectedIndex: index,
                            onSelected: (index) =>
                                setState(() => _index = index),
                            destinations: [
                              for (final item in items)
                                NavigationDockDestination(
                                  glyph: item.$2,
                                  label: context.tr(item.$1),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (mobile && !floating)
                  NavigationBar(
                    selectedIndex: index,
                    onDestinationSelected: (index) =>
                        setState(() => _index = index),
                    destinations: [
                      for (final (i, item) in items.indexed)
                        NavigationDestination(
                          icon: AnimatedGlyph(
                            glyph: item.$2,
                            filled: i == index,
                          ),
                          label: context.tr(item.$1),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Reaches Prism's banner host from the controller's listeners, which stand
/// outside the widget tree. Upstream's `PrismApp` has no key for its host
/// (FlClash shows a notice from a context under it), so this state sits under
/// the host through the app's `builder` and looks the host up by ancestor.
class _BannerBridge extends StatefulWidget {
  const _BannerBridge({super.key, required this.child});

  final Widget child;

  @override
  State<_BannerBridge> createState() => _BannerBridgeState();
}

class _BannerBridgeState extends State<_BannerBridge> {
  BannerHostState? get host => BannerHost.maybeOf(context);

  @override
  Widget build(BuildContext context) => widget.child;
}
