import 'dart:async';
import 'dart:convert' show jsonDecode;
import 'dart:io';

import 'box_events.dart';
import 'box_types.dart';
export 'box_events.dart';
export 'box_types.dart';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'capabilities.dart';
import 'common/async_gate.dart';
import 'common/build_flavor.dart';
import 'common/byte_text.dart';
import 'common/egress_cache.dart';
import 'common/refresh_gate.dart';
import 'core/action.dart';
import 'core/kernel_control.dart';
import 'core/kernel_memory.dart';
import 'core/kernel_service.dart';
import 'core/kernel_worker.dart';
import 'core/log_batch.dart';
import 'core/platform_value.dart';
import 'core/throne_kernel.dart';
import 'data/box_log_buffer.dart' show BoxLogBuffer;
import 'data/box_lifecycle.dart' show BoxLifecycle;
import 'data/box_notifications.dart' show BoxNotifications;
import 'data/bulk_decoder.dart' show BulkDecoder;
import 'data/box_catalog_state.dart' show BoxCatalogState;
import 'data/auto_apply_controller.dart' show AutoApplyController;
import 'data/lan_state.dart' show LanState;
import 'data/selection_restore.dart' show SelectionRestore;
import 'data/configuration_stats_cache.dart' show ConfigurationStatsCache;
import 'data/subscription_run_state.dart' show SubscriptionRunState;
import 'data/traffic_history.dart' show TrafficHistory;
import 'data/visibility_owners.dart' show VisibilityOwners;
import 'data/rule_set_catalog.dart'
    show RuleSetCatalogSource, readRuleSetCatalogText;
import 'data/configuration_store.dart'
    show profilesFileName, documentsDirFromReply;
import 'data/configuration_store_source.dart' show ConfigurationStoreSource;
import 'data/loopback_document_relay.dart' show buildLoopbackDocumentRelay;
import 'data/configuration_document_status.dart'
    show ConfigurationDocumentStatus;
import 'data/connections_feed.dart' show ConnectionsFeed;
import 'data/mode_selection.dart'
    show
        ModeSelection,
        decodeModeSelections,
        decodeNodeModes,
        encodeModeSelections,
        encodeNodeModes,
        modeSelectionPreferenceKey,
        modeSelectionToRestore,
        nodeModePreferenceKey,
        nodeModeToRestore;
import 'data/configuration_document_service.dart'
    show
        ConfigurationDocumentService,
        ProfileSelectionDocument,
        ConfigurationSelectionTarget,
        SelectionDocumentPublisher;
import 'services/boot_guard.dart' show BootGuard, BootRecord, BootStage;
import 'services/missed_subscription_check.dart' show dueGidsFromReply;
import 'services/subscription_control.dart' show SubscriptionControl;
import 'services/ui_overlay.dart'
    show mergeSettings, splitSettings, tunnelRestartKeys, uiOnlyKeys;
import 'services/webdav_account.dart' show WebDavAccountStore;
import 'services/webdav_client.dart' show WebDavChecker, defaultWebDavCheck;
// ADR 0005 phase 4: the WebDAV file protocol and the THRN codec are Dart-owned.
// Only the byte conversion (Room export / staged restore) still crosses the
// channel; the typed `webdavUpload`/`webdavRead` facades use these services.
import 'services/backup_webdav.dart'
    show
        WebDavBackupFactory,
        WebDavBackupTransport,
        WebDavBackupEntry,
        WebDavUploadResult,
        defaultWebDavBackupFactory,
        partProfiles,
        partRoutes,
        partSettings;
import 'services/backup_store.dart' show thrnDecodeFromFile;
import 'services/backup_write.dart' show RestoreResult;
import 'services/backup_configuration_names.dart'
    show previewProfileNamesFromDatabase;
import 'services/backup_write.dart'
    show
        BackupEnvironment,
        BackupEnvironmentFactory,
        createBackup,
        restoreBackup;
import 'services/room_snapshot_host.dart'
    show RoomSnapshotHost, tolerantBase64Decode;

part 'box_api/configurations_api.dart';
part 'box_api/routes_settings_api.dart';
part 'box_api/backup_api.dart';
part 'box_api/logs_groups_api.dart';
part 'box_api/webdav_api.dart';
part 'box_api/network_api.dart';
part 'box_api/platform_api.dart';
part 'box_api/dashboard_api.dart';

/// The app's controller. It doubles as the [KernelHost] for the in-process
/// `KernelService`: [kernel] is the driver built here or an injected
/// [KernelControl] test double.
class BoxController extends ChangeNotifier implements KernelHost {
  BoxController({
    MethodChannel? channel,
    Stream<dynamic>? events,
    KernelControl? kernelControl,
    WebDavChecker? webDavChecker,
    WebDavBackupFactory? webDavBackupFactory,
    // S-07 test seam: stage the newest remote backup and build the envelope
    // without dart:io. Widget tests run in a fake-async zone where real file
    // I/O never completes; production leaves this null and uses the streamed
    // [WebDavBackupService.stage] path.
    Future<Map<String, dynamic>?> Function(WebDavBackupEntry entry)?
    webDavRestoreStager,
    BackupEnvironmentFactory? backupEnvironmentFactory,
    Future<dynamic> Function(String scope)? backupCreator,
    Future<List<String>> Function(
      dynamic backup,
      String scope,
      String strategy,
    )?
    backupRestorer,
    Future<ConfigurationDocumentStatus> Function()?
    configurationDocumentStatusFn,
    Future<Json> Function()? profileDocumentKotlinViewFn,
    Future<Object?> Function(ActionMethod method, Json? data)?
    connectionActionOverride,
    ConfigurationStoreSource? configurationStoreSource,
    this.documentRelay,
    Future<NativeStartOutcome> Function(String coreConfig, String identity)?
    nativeStart,

    /// Receives the adopted handle: the process owner refuses a stale one, so a stop
    /// issued before a newer run took over cannot close that run (T7-01/t9).
    Future<void> Function(int handle)? nativeStop,
  }) : _channel = channel ?? const MethodChannel('io.flrone/box'),
       // EventChannel uses the same codec as MethodChannel, so its payloads
       // arrive as `_Map<Object?, Object?>` too.
       _events =
           (events ??
                   const EventChannel('io.flrone/events')
                       .receiveBroadcastStream())
               .map<dynamic>(normalizePlatformValue),
       // WebDAV connectivity is pure HTTP now (data-authority phase 1). Injectable
       // so widget tests exercise the page without opening a socket.
       webDavCheck = webDavChecker ?? defaultWebDavCheck,
       // ADR 0005 phase 4: the WebDAV backup transport is Dart-owned. Inject the
       // service factory so widget tests need no HTTP server or Room.
       webDavBackup = webDavBackupFactory ?? defaultWebDavBackupFactory,
       webDavRestoreStager = webDavRestoreStager,
       // ADR 0005 phase 4: the backup write path is Dart-owned. The environment
       // factory resolves the Room path and host facts; tests inject a synthetic
       // one so they need no device or native sqlite. Null means "resolve from
       // data.path on this controller" (see BackupApi.resolveEnvironment).
       backupEnvironment = backupEnvironmentFactory,
       backupCreateFn = backupCreator,
       backupRestoreFn = backupRestorer,
       // Diagnostics seam: tests inject a fake document status without touching
       // the real filesystem.
       configurationDocumentStatusFn = configurationDocumentStatusFn,
       profileDocumentKotlinViewFn = profileDocumentKotlinViewFn,
       _connectionActionOverride = connectionActionOverride,
       // Test seam: a memory-backed document store keeps the Dart-owned
       // profile ops (stats/nodeList/reorder) off the real filesystem.
       _configurationStoreOverride = configurationStoreSource {
    // Notification unit first: every callback installed below (and the field
    // initializers) may call `_notify`/`_dispatch` as soon as they run.
    notifications = BoxNotifications(
      onAllChanged: _notifyAllListeners,
      isDisposed: () => _disposed,
    );
    // In-process by default: tests get the local driver, main.dart may inject
    // a different KernelControl before the app starts.
    visibility = VisibilityOwners();
    catalog = BoxCatalogState();
    kernel =
        kernelControl ??
        KernelService(this, nativeStart: nativeStart, nativeStop: nativeStop);
    logBuffer = BoxLogBuffer(
      hostLogLevel: () => _hostSettings['logLevel'] as String?,
      onLogsChanged: () => _dispatch(const [BoxAspect.logs], true),
      onLogcatChanged: () => _dispatch(const [BoxAspect.logcat], true),
    );
    // When a test injects a store but no relay, fall back to a loopback that
    // runs the document op against that store with this controller's host seams.
    // This keeps the pre-S6 widget tests meaningful; production supplies a
    // real relay to the document owner.
    documentRelay ??= configurationStoreSource == null
        ? null
        : _loopbackDocumentRelay(configurationStoreSource);
    connectionsFeed = ConnectionsFeed(
      attached: () =>
          _connectionActionOverride != null || kernel.attached != null,
      invoke: (method, data) {
        final override = _connectionActionOverride;
        if (override != null) return override(method, data);
        final attached = kernel.attached;
        if (attached == null) {
          throw const KernelProxyException(
            'The core is still starting. Try again in a moment.',
            unanswered: true,
          );
        }
        return attached.invoke<Object?>(method, data: data);
      },
      onChanged: () => _dispatch(const [BoxAspect.connections], true),
    );
    lifecycle = BoxLifecycle(
      events: _events,
      kernel: () => kernel,
      isDisposed: () => _disposed,
      onEvent: _onEvent,
      onKernelEvent: _onKernelEvent,
      onError: report,
      onConnectFailed: notifyListeners,
      rearmConnections: () => connectionsFeed.rearm(),
      call: call,
    );
    selectionRestore = SelectionRestore(
      isRemote: () => remote,
      selectedConfigurationId: () => selectedConfigurationId,
      configurations: () => configurations,
      profilesMode: () => (preferences['profilesMode'] as num?)?.toInt(),
      readSelection: () async {
        final state = await (await _profileSelection).read();
        if (state == null) return null;
        return (
          memberId: state.selectedProfileId,
          groupId: state.currentGroupId,
        );
      },
      isSingleNodeContainer: (id) => configurations.any(
        (profile) =>
            (profile['id'] as num?)?.toInt() == id && profile['single'] == true,
      ),
      selectQuietly: _selectConfigurationQuietly,
    );
    autoApply = AutoApplyController(
      isDisposed: () => _disposed,
      isRemote: () => remote,
      isRunning: () => running,
      isTransitioning: () => transitioning,
      reload: () async => kernel.ffiMode
          ? await _kernelOp(
              this,
              () => kernel.reloadService(
                reason: 'refresh changed the running config',
              ),
            )
          : await act('service.reload'),
      notifyState: () => _notify([BoxAspect.state]),
    );
    lanState = LanState(
      isDisposed: () => _disposed,
      isRemote: () => remote,
      isTransitioning: () => transitioning,
      isRunning: () => running,
      selectedConfigurationId: () => selectedConfigurationId,
      call: call,
      report: report,
      notifyState: () => _notify([BoxAspect.state]),
    );
    traffic = TrafficHistory();
    subscriptionRun = SubscriptionRunState();
    profileStatsCache = ConfigurationStatsCache(
      read: (id) => profileDocuments.stats(id),
    );
    bulkDecoder = BulkDecoder(
      isDisposed: () => _disposed,
      apply: (type, value) {
        switch (type) {
          case 'connections':
            _applyConnections(value);
          case 'groups':
            _applyGroups(value);
          case 'logs':
            _applyLogs(value);
          case 'logcat':
            _applyLogcat(value);
        }
      },
      report: report,
    );
  }

  /// Builds an in-process stand-in for the owner from an injected test store.
  /// Host seams route back through this controller so a test still observes
  /// data.refresh / revision.edit / sort.reposition.
  /// The implementation lives in `data/loopback_document_relay.dart`.
  Future<dynamic> Function(String method, Map<String, dynamic> args)
  _loopbackDocumentRelay(ConfigurationStoreSource source) =>
      buildLoopbackDocumentRelay(
        source,
        call: call,
        readDefaultGroupName: _hostDefaultGroupName,
      );

  final MethodChannel _channel;
  final Stream<dynamic> _events;

  /// Test seam for the core connection feed: a widget test has no service
  /// engine, so it records/answers the watch and close actions directly.
  final Future<Object?> Function(ActionMethod method, Json? data)?
  _connectionActionOverride;

  /// Runs the WebDAV connectivity probe in pure Dart. See `services/webdav_client.dart`.
  final WebDavChecker webDavCheck;

  /// Builds the WebDAV backup service for the current account (ADR 0005 phase 4).
  final WebDavBackupFactory webDavBackup;

  /// S-07: test seam for the staged WebDAV restore envelope (null in production).
  final Future<Map<String, dynamic>?> Function(WebDavBackupEntry entry)?
  webDavRestoreStager;

  /// Resolves the host facts the Dart backup writer needs (ADR 0005 phase 4).
  /// Null means resolve from `data.path` on this controller.
  final BackupEnvironmentFactory? backupEnvironment;

  /// Test seams for the two backup write operations; null uses the Dart
  /// implementation in `box_api.dart` (ADR 0005 phase 4).
  final Future<dynamic> Function(String scope)? backupCreateFn;
  final Future<List<String>> Function(
    dynamic backup,
    String scope,
    String strategy,
  )?
  backupRestoreFn;

  /// Test seam for the configuration-document diagnostics; null uses the real
  /// document store (see [profileDocumentStatus]).
  final Future<ConfigurationDocumentStatus> Function()?
  configurationDocumentStatusFn;

  /// Test seam for [profileDocumentKotlinView]; null reads the host's own view.
  final Future<Json> Function()? profileDocumentKotlinViewFn;

  /// Test seam for the Dart-owned profile document ops: a memory-backed source
  /// keeps widget tests off the real filesystem. Null resolves `data.path`.
  final ConfigurationStoreSource? _configurationStoreOverride;

  /// P14: the host-backed backup I/O (Android, where dart:ffi cannot load
  /// SQLite): the container SQL transport and the settings/markers document
  /// ops (ADR 0006 stage C2c2a removed the live-Room row pump). Created lazily
  /// from this controller's channel; a single stateless instance serves all
  /// backups. Tests inject their own into create/restore.
  RoomSnapshotHost? _roomSnapshotHost;
  RoomSnapshotHost get roomSnapshotHost =>
      _roomSnapshotHost ??= RoomSnapshotHost(
        call: (method, [args]) =>
            call(method, args is Map ? Map<String, dynamic>.from(args) : null),
      );

  /// Exposed so `box_api` can resolve the concrete type from the factory. The
  /// account read is asynchronous since S10: the password is a Keystore
  /// envelope and opening it crosses the `io.flrone/secure` channel.
  Future<WebDavBackupTransport?> newWebDavBackup() async =>
      webDavBackup(await webDavAccount.read(), appVersion: version);

  /// The WebDAV account is a value in the preferences document, owned by Dart
  /// (ADR 0005 phase 1). Reads consult [preferences]; writes go through the
  /// existing `preferences.set` channel, which the host mirrors to Room for the
  /// phase-4 container codec.
  late final WebDavAccountStore webDavAccount = WebDavAccountStore(
    readPreferences: () => preferences,
    writePreferences: (values) async {
      // Go through the raw channel, not setPreferences(): the account form shows
      // a save error when the write fails, so the exception must propagate (the
      // old webdav.set did). setPreferences swallows errors into report().
      preferences = json(await preferencesSet(values));
      _notify([BoxAspect.state, BoxAspect.appearance]);
    },
  );

  /// Unified event bus (Bettbox `ClashMessage`-style): the single one-way stream between
  /// backend and UI. Consumers subscribe to the slice they need with `where((event) => event is X)`.
  /// The derived streams are cached so repeated access yields the same broadcast stream, the
  /// way `StreamController.stream` did.
  final eventBus = BoxEventBus();
  Stream<T> _eventsOf<T extends BoxEvent>() =>
      eventBus.stream.where((event) => event is T).cast<T>();

  /// The typed message stream keeps the banner severity. Consumers that only
  /// need the text derive it with `messageEvents.map((event) => event.text)`.
  late final Stream<BoxMessageEvent> messageEvents =
      _eventsOf<BoxMessageEvent>();
  late final Stream<Json> subscriptionReports =
      _eventsOf<SubscriptionReportEvent>().map((event) => event.report);
  late final Stream<Json> trafficDeltas = _eventsOf<BoxTrafficDeltaEvent>().map(
    (event) => event.payload,
  );
  late final Stream<List<Json>> vpnStatuses = _eventsOf<VpnStatusEvent>().map(
    (event) => event.statuses,
  );
  late final Stream<IntentAvailableEvent> intents =
      _eventsOf<IntentAvailableEvent>();

  /// The kernel attach/lifecycle unit: both subscriptions, the startup
  /// warm-up retry, reconnect and the UI visibility report live here. The
  /// controller keeps the public `attachKernel`/`setUiVisible` surface and the
  /// `ready`-result application.
  late final BoxLifecycle lifecycle;

  /// The logs/logcat tails, their kernel single-line buffer and flush timer, and
  /// the shared arrival sequence. Notification policy still lives here: the
  /// buffer calls back into `_dispatch` with the same aspects the old methods did.
  late final BoxLogBuffer logBuffer;

  /// Kernel lines arrive one IPC message at a time. Appending to the public
  /// list per line copied the whole 512-row window for every line and handed
  /// the UI a new identity mid-start; this buffer lets one short timer merge a
  /// burst (and its notification) into one list replacement.
  static const kernelLogBatchWindow = logBatchWindow;

  /// The in-process FFI driver by default, or an injected [KernelControl].
  late KernelControl kernel;

  /// Test seam: replace the control with an in-process [KernelService] bound to
  /// this controller and attach the fake kernel/worker. The old tests used to
  /// call `box.kernel.debugAttach(k, w)`; this is the same seam at the
  /// controller level, since [kernel] is the engine-agnostic control face.
  @visibleForTesting
  KernelService debugAttach(ThroneKernel attached, KernelWorker worker) {
    final service = KernelService(this);
    kernel = service;
    service.debugAttach(attached, worker);
    return service;
  }

  /// The notification/dispatch unit: revisions, aspect notifiers, cached
  /// aspect-set views, batching and background deferral live here. Every
  /// notification path on the controller delegates to it.
  late final BoxNotifications notifications;

  /// The per-aspect revision vector. Mirrors `BoxScope`'s snapshot so a
  /// non-UI consumer can ask what changed without subscribing to all aspects.
  int revisionOf(BoxAspect aspect) => notifications.revisionOf(aspect);

  /// A [Listenable] that fires only when one of [aspects] changes.
  ///
  /// The returned view is cached by its exact aspect set (order and duplicates
  /// are irrelevant), holds no data, and is disposed with this controller.
  /// Existing `BoxScope`/`ChangeNotifier` consumers keep using
  /// `notifyListeners()` — this is an additional, narrower fan-out.
  Listenable changesFor(Set<BoxAspect> aspects) =>
      notifications.changesFor(aspects);

  // More than one ProxiesPage can be alive at once (the dock tab and a nested
  // sheet opened from the dashboard). A plain bool lets the nested page's
  // dispose switch off the rows the still-mounted tab is reading.
  late final VisibilityOwners visibility;
  Listenable get stateChanges => notifications.stateChanges;
  @override
  Json dashboard = {};
  // ADR 0005 phase 2: the host snapshot holds only the authoritative (Room/Throne)
  // rows and the host-derived keys. `settings` is recomputed on every read as
  // mergeSettings(host, preferences), so the UI-only overlay (Dart-owned) and the
  // service keys (Kotlin-owned) can never overwrite each other, and a fresh host
  // snapshot is never masked by a stale cached whole-map merge.
  Json _hostSettings = {};
  Json get settings => mergeSettings(_hostSettings, preferences);
  set settings(Json value) => _hostSettings = value;
  Json preferences = {};

  /// The log-capture verdict (`openLogs`), the Logs screen's toolbar toggle.
  /// Off by default: while it is off the host records nothing and the two log
  /// tails negotiate no subscription, so an unopened capture costs no sampling.
  bool get logCaptureEnabled => preferences['openLogs'] == true;

  /// Dashboard fields the FFI driver owns while it runs the core. In that mode the service
  /// side runs no box of its own: its snapshot's copy of these fields is a row of zeros,
  /// and the host's traffic publish deliberately preserves the dashboard's values instead
  /// of refreshing them. Letting the channel's copies land on the dashboard flipped every
  /// figure between the two sources once a second.
  static const driverOwnedDashboard = {
    'status',
    'startedAt',
    'uploadTotal',
    'downloadTotal',
    'connections',
    'memory',
    'goroutines',
    'trafficAvailable',
  };

  /// One rule for the two dashboard feeds: a frame writes only the fields it
  /// carries, and [driverOwnedDashboard] is one producer per field.
  ///
  /// The wire itself carries the ownership fact. In ffiMode the host omits the
  /// live fields from its dashboard map (it has no box to measure them), so a
  /// channel frame overlays everything it sends and leaves the driver's values
  /// in place. Outside ffiMode the channel is the sole producer and its map is
  /// the whole dashboard. A driver frame writes only the live fields it
  /// measures. No mode flag or transient "is an instance present" read is
  /// involved, so a stop/reload window cannot let the service side's zeros land
  /// on the driver's numbers.
  static Json mergeDashboard(
    Json current,
    Json incoming, {
    required bool fromDriver,
  }) {
    if (fromDriver) {
      final merged = Map<String, dynamic>.of(current);
      for (final key in driverOwnedDashboard) {
        if (incoming.containsKey(key)) merged[key] = incoming[key];
      }
      return merged;
    }
    final merged = Map<String, dynamic>.of(incoming);
    for (final key in driverOwnedDashboard) {
      if (!incoming.containsKey(key) && current.containsKey(key)) {
        merged[key] = current[key];
      }
    }
    return merged;
  }

  /// Test hook: pretend the FFI driver owns the core, so the arbitration between the two
  /// sources can be exercised without the library. Null asks the driver.
  @visibleForTesting
  bool? debugDriverActive;

  /// Whether the FFI driver is attached. Not an arbitration input any more
  /// (the wire's field set is the ownership fact, see [mergeDashboard]); the
  /// speed card's diagnostic reads it.
  bool get driverAttached => debugDriverActive ?? kernel.driverReady;

  BoxCapabilities capabilities = BoxCapabilities.empty;

  /// `ActivityManager.isLowRamDevice`, as the host reports it in `ready`.
  ///
  /// Android's own memory class, not a build flag: it tightens the
  /// decoded-image budget and widens the sparkline sample gap on devices that
  /// cannot afford the full-rate window. Defaults to false, so a host that
  /// does not answer keeps the full-quality path.
  bool lowRam = false;

  /// Latest pushed VPN endpoint statuses (empty before the first watch/push).
  /// Kept so a sheet opened after a challenge arrived can render at once; it
  /// never holds submitted answers or credentials.
  List<Json> vpnStatusSnapshot = const <Json>[];
  Json memory = {};
  @override
  List<Json> get configurations => catalog.configurations;
  set configurations(List<Json> value) => catalog.configurations = value;

  /// The catalog state owns these rows and their merge rules; the controller
  /// keeps the event dispatch and selection publication around them.
  late final BoxCatalogState catalog;

  List<Json> get groups => catalog.groups;
  set groups(List<Json> value) => catalog.groups = value;

  /// Whether a groups event (or the `ready` snapshot) has landed at least once.
  /// The Proxies page distinguishes "catalog not delivered yet" from a genuinely
  /// empty catalog with this, instead of showing a false empty state.
  bool get groupsReceived => catalog.groupsReceived;
  set groupsReceived(bool value) => catalog.groupsReceived = value;

  /// The outbound picker's node catalog is the largest bridge payload and is
  /// opened repeatedly while profiles/groups stay untouched. GroupCatalogApi
  /// caches one non-empty rows snapshot keyed by the `state` aspect revision;
  /// the storage lives in [catalog], with these accessors keeping the existing
  /// `BoxController` / extension surface unchanged.
  List<Json>? get groupNodesCache => catalog.groupNodesCache;
  set groupNodesCache(List<Json>? value) => catalog.groupNodesCache = value;
  int get groupNodesCacheRevision => catalog.groupNodesCacheRevision;
  set groupNodesCacheRevision(int value) =>
      catalog.groupNodesCacheRevision = value;

  /// The connections page's real state: bounded rows plus the core-side watch
  /// demand and its serial send chain. Its [ConnectionsFeed.onChanged] hook is
  /// this controller's `_dispatch`, so the feed never needs to know BoxAspect.
  late final ConnectionsFeed connectionsFeed;

  /// The one-shot restore of the remembered profile selection. State and
  /// decision rules live in the helper; the controller supplies the live state
  /// through callbacks and still owns the selection itself.
  late final SelectionRestore selectionRestore;

  List<Json> get logs => logBuffer.logs;
  List<Json> get logcat => logBuffer.logcat;
  List<Json> get connections => connectionsFeed.rows;
  Json testSession = {};

  /// Last rule-set update reported by the kernel worker. Wire shape
  /// `{updated: int, error: String, at: epochMs}`; empty until the first
  /// automatic update, which is the only one this build runs. Sent under
  /// [BoxAspect.ruleSetsStatus] so only the routing caption watches it.
  Json ruleSetsStatus = {};

  /// Live subscription queue state by group id (0 idle / 1 queued / 2 running), pushed by
  /// `subscriptionState` events. The profile page ORs this into its own spinner set so a
  /// refresh stays "updating" for the whole download, not just the enqueue round-trip.
  late final SubscriptionRunState subscriptionRun;

  Map<int, int> get subscriptionStates => subscriptionRun.states;

  /// Non-null while a multi-profile refresh collects its own reports: the
  /// per-item subscription surfaces (error snackbars, change windows, status
  /// lines) are then held in the collector instead of surfacing one by one, so
  /// a run over N subscriptions ends in one aggregated result. The installing
  /// caller must clear it in a `finally`; a leftover collector would silence
  /// every later report.
  SubscriptionReportCollector? get subscriptionCollector =>
      subscriptionRun.collector;

  set subscriptionCollector(SubscriptionReportCollector? value) =>
      subscriptionRun.collector = value;

  /// The recording floor reported by the channel's `logs` state. Owned by the
  /// buffer, read through here so pages and tests keep the same surface.
  String? get defaultLogLevel => logBuffer.defaultLogLevel;

  /// The speed card's latest rates and two sparkline windows. The state lives
  /// in [TrafficHistory]; the controller keeps these accessors so pages and
  /// tests see the same surface as before.
  late final TrafficHistory traffic;
  Json get rates => traffic.rates;
  set rates(Json value) => traffic.rates = value;
  List<double> get uploadHistory => traffic.upload;
  List<double> get downloadHistory => traffic.download;
  int get sampleRevision => traffic.revision;

  /// Bettbox keeps a 30 point window sampled once a second, so the chart spans half a minute.
  static const trafficWindow = TrafficHistory.defaultWindow;
  static const trafficSampleGap = TrafficHistory.defaultGap;

  // Speed-pipeline diagnostics for the card's long-press panel. The card can
  // only distinguish "no sample" (`--`) from a measured zero; these counters
  // say which stage of the kernel → IPC → controller path is silent.
  int driverEventCount = 0;
  int driverRateCount = 0;
  DateTime? lastDriverEventAt;
  DateTime? lastDriverRateAt;
  Json? lastDriverDashboard;

  /// Whether the FFI driver owns the core for this UI (the channel's rates are
  /// discarded while it does).
  bool get driverActive => driverAttached;

  /// The values behind the speed card, for its long-press diagnostic.
  Json get speedDiagnostics => {
    'driverActive': driverActive,
    'kernelConnected': kernel.ffiMode,
    // Connected is not enough: a `connect()` that completes without installing
    // the event listener drops every driver event on the broadcast floor while
    // `active` still reports true (the exact bug this panel was built for).
    'eventsAttached': lifecycle.eventsAttached,
    'events': driverEventCount,
    'lastEventAgo': lastDriverEventAt == null
        ? -1
        : DateTime.now().difference(lastDriverEventAt!).inSeconds,
    'rateEvents': driverRateCount,
    'lastRateAgo': lastDriverRateAt == null
        ? -1
        : DateTime.now().difference(lastDriverRateAt!).inSeconds,
    'rates': rates,
    'uploadTotal': lastDriverDashboard?['uploadTotal'],
    'downloadTotal': lastDriverDashboard?['downloadTotal'],
    'memory': lastDriverDashboard?['memory'],
    'goroutines': lastDriverDashboard?['goroutines'],
    // The three fields that separate "box not running" from "no connections"
    // from "traffic manager not counting" — the diagnosis the rates alone
    // cannot make.
    'status': lastDriverDashboard?['status'],
    'connections': lastDriverDashboard?['connections'],
    'trafficAvailable': lastDriverDashboard?['trafficAvailable'],
    // The one readiness answer (idle/starting/running/stopping/lost/recovering):
    // the panel used to infer it from the three booleans this map already had.
    'kernelPhase': kernel.kernelPhase.name,
  };

  String version = '', coreVersion = '';

  /// The upstream commit the core was built from (`BuildConfig.THRONE_CORE_REF`).
  String coreRef = '';

  /// The ref shortened for a subtitle; empty when the host did not send one.
  String get coreRefShort =>
      coreRef.length > 7 ? coreRef.substring(0, 7) : coreRef;
  int systemAccentColor = 0xff007aff;
  bool _disposed = false;
  bool ready = false;
  bool serviceSettingsChanging = false;
  String? startupError;
  final pendingIntents = <String>[];

  /// The rules-only re-apply state (debounce timer, pending start change, and
  /// the apply badge). State and decision rules live in the helper; the
  /// controller supplies the live service state through callbacks and keeps the
  /// existing public read/write surface.
  late final AutoApplyController autoApply;

  String? get applyRequired => autoApply.applyRequired;
  set applyRequired(String? value) => autoApply.applyRequired = value;

  /// Launcher icons by package name, as raw PNG bytes.
  ///
  /// These are outside `imageCache`'s budget (that one counts decoded frames), so without a
  /// ceiling every package the access-control screen ever showed stayed resident for the life of
  /// the process — hundreds of icon-sized buffers on a long-lived install. Cleared on a memory
  /// trim below, and bounded here so it cannot outgrow the icon budget in the first place; a
  /// cleared entry is simply re-fetched the next time a row needs it.
  static const maxCachedAppIcons = 96;
  final appIcons = <String, Future<Uint8List?>>{};

  /// Connection process paths -> {package,label,icon}, one row avatar per distinct path.
  /// Bounded oldest-first like `appIcons`; a path identifies one install (its directory
  /// changes on update), so the lookup is repeated only when a genuinely new path appears.
  static const maxCachedProcesses = 128;
  final processInfo = <String, Future<Json>>{};

  /// FlClash's `maxConcurrentProcessLookups`: the connections page asks for one
  /// `apps.process` round trip per visible row from `build`, so a fast scroll
  /// used to put every distinct path on the channel at once. The gate holds the
  /// platform thread's queue at eight; a cached path never reaches it.
  static const maxConcurrentProcessLookups = 8;
  final _processGate = AsyncGate(limit: maxConcurrentProcessLookups);
  late final ConfigurationStatsCache profileStatsCache;

  /// The encoded bulk-feed decode queue; the apply switch and failure sink are
  /// supplied by this controller.

  /// ADR 0005 final stage: the Dart-owned profiles/groups document. Kotlin reads
  /// the same file directly (DartProfileStore.kt) to build the core config; this
  /// source is the write authority behind `profiles.applyDocument`. Upgrades
  /// from pre-document installs are no longer supported, so there is no legacy
  /// migration source: the document is seeded by first use (or a backup restore)
  /// and is the only catalog this side reads.
  late final ConfigurationStoreSource configurationStore =
      _configurationStoreOverride ??
      ConfigurationStoreSource(
        resolvePath: () => dataPath(),
        // S6: the owner is the only writer; this view reparses on an
        // external stamp change and refuses local edits.
        readOnly: true,
      );

  /// ADR 0005 final stage follow-up: the eight document-only profile ops
  /// (`stats`, `reorder`, `clearTestResults`, `nodeList`, `nodeReorder`, and
  /// the configuration editor's `config`/`read`/`write`) are Dart-owned now.
  /// They read/write the same [configurationStore] document; the host keeps only
  /// the narrow side effects — `sort.reposition` (GroupSort), `revision.edit`
  /// (the newest-intent bump before a save) and the `data.refresh` catalog
  /// push. The URL-edit refresh hook is the local subscription runtime or a
  /// no-op; it never crosses the bridge.
  late final ConfigurationDocumentService
  profileDocuments = ConfigurationDocumentService(
    storeSource: configurationStore,
    refreshCatalog: () async {
      // The Dart write already landed. A host that cannot answer the cache
      // invalidation (detached engine, shutdown) must not turn a successful
      // edit into a reported failure, or a retry would hit the revision guard.
      try {
        await call('data.refresh');
      } catch (error) {
        report(error);
      }
    },
    repositionTestResults: (groupId) async {
      await configurationPlatform('sort.reposition', {'id': groupId});
    },
    beginGroupEdit: (groupId) async {
      await configurationPlatform('revision.edit', {'id': groupId});
    },
    rescheduleSubscriptions: (groupId) async {
      // FD-10: the local runtime owns the queue when the owner install ran.
      final runtime = subscriptionRuntime;
      if (runtime == null) {
        // No queue to enqueue on (it was never installed or is torn down).
        // This is an explicit no-op: the resume catch-up
        // (`MissedSubscriptionCheck` -> `subscription.due`) refreshes the
        // group on the next foreground because the URL edit cleared its
        // last-update stamp.
        return;
      }
      try {
        await runtime.refresh(groupId, showDiff: false);
      } catch (error) {
        // A saved URL edit must not turn into a failed save because the
        // refresh enqueue raced teardown; the next poll retries anyway.
        report(error);
      }
    },
    readDefaultGroupName: _hostDefaultGroupName,
  );

  /// The localized default group name (`data.path`'s `defaultGroupName`);
  /// imported documents may still carry a legacy container recognised by it.
  Future<String> _hostDefaultGroupName() async {
    final reply = json(await dataPath());
    final name = reply['defaultGroupName'];
    return name is String && name.isNotEmpty
        ? name
        : ConfigurationDocumentService.defaultGroupNameFallback;
  }

  /// ADR 0008 S4: Dart is the only writer of `profile_selection.json`. It lives
  /// beside `profiles.json` — resolve its directory and filesystem through the
  /// same store so the two documents never drift, and a test store stays a test
  /// store. The document owner projects the prepared selection just before Go
  /// reads it; UI selections write it here.
  ///
  /// The directory is resolved lazily and cached: the store path is
  /// `<documents>/profiles.json`, so its parent is the documents directory.
  Future<ProfileSelectionDocument> get _profileSelection async {
    final cached = _profileSelectionDoc;
    if (cached != null) return cached;
    final store = await configurationStore.store();
    final created = ProfileSelectionDocument(
      store.path.substring(0, store.path.length - profilesFileName.length - 1),
      fs: store.fs,
    );
    _profileSelectionDoc = created;
    return created;
  }

  ProfileSelectionDocument? _profileSelectionDoc;
  SelectionDocumentPublisher? _selectionPublisher;

  /// Set while a mode memory is being replayed: the selection and mode memories
  /// must not read each other inside one replay, or they would ping-pong.
  bool _replayingModeSelection = false;

  /// Writes the selection document Dart owns (ADR 0008 S4). Every UI selection
  /// path calls this after the host mirrored the choice into settings, so the
  /// document is the projection Go reads at the next build. Failures are
  /// reported, never fatal to the tap; the owner also projects the prepared
  /// selection before `configBuild`, which repairs a missed write.
  Future<bool> recordSelection({
    required int profileId,
    required int groupId,
  }) async {
    if (profileId <= 0) return false;
    try {
      final doc = await _profileSelection;
      final publisher = _selectionPublisher ??= SelectionDocumentPublisher(doc);
      await publisher.publish(
        profileId: profileId,
        groupId: groupId,
        onError: report,
      );
      return true;
    } catch (error) {
      // Covers a failed data.path resolution / publisher construction: the
      // publisher itself reports write errors via onError.
      report(error);
      return false;
    }
  }

  /// Recomputes the selection from the current dashboard + groups wire and
  /// publishes it when it changed. The groups event's `selectedId` is the
  /// member (`DataStore.selectedProxy`) inside the selected group; the
  /// dashboard's `selectedProfileId` is that group's id (`current_group`).
  /// Hydration, dedup, serialized writes and failure retry live in
  /// [SelectionDocumentPublisher] so the first frame in a fresh process does
  /// not rewrite an unchanged document (which would invalidate the A15
  /// applied-config fingerprint).
  void _publishSelectionDocument() {
    if (remote) return;
    final groupId = selectedConfigurationId;
    if (groupId <= 0) return;
    int memberId = 0;
    for (final group in groups) {
      if ((group['id'] as num?)?.toInt() == groupId) {
        memberId = (group['selectedId'] as num?)?.toInt() ?? 0;
        break;
      }
    }
    if (memberId <= 0) return;
    unawaited(recordSelection(profileId: memberId, groupId: groupId));
  }

  /// The rule-set catalog reader (`routes.ruleSets`'s replacement, ADR 0005
  /// phase 3). It parses `<filesDir>/routeprofiles/srslist.h` via the `data.path`
  /// fact; no FFI driver, no channel handler, no second writer.
  late final RuleSetCatalogSource ruleSets = RuleSetCatalogSource(
    readText: () => readRuleSetCatalogText(() => dataPath()),
  );

  /// FlClash's routed probe answer, kept for the controller's lifetime so the status card can
  /// remount without re-probing a route that has not moved. Not persisted: an exit address is
  /// only trusted inside one session's route stamp.
  final egressCache = EgressCache();

  /// Bettbox's `maxLogLength`: the log tail keeps a fixed window, so a long-running
  /// service cannot grow the list without bound however long the screen stays open.
  static const maxLogLength = logRingLimit;

  /// The connections feed's ceiling. The page is a live session's rows plus the
  /// host's closed ring (200), so this never trims in practice; it only stops a
  /// pathological connection count from growing the list without bound.
  static const maxConnectionRows = ConnectionsFeed.defaultCapacity;

  /// The high-frequency list events whose notifications are worth merging: a burst of
  /// these arriving inside one [batchWindow] rebuilds the UI once instead of once each.
  static const _batchedTypes = {'logs', 'logcat', 'connections'};
  static const batchWindow = BoxNotifications.batchWindow;

  RefreshGate get refreshGate => notifications.refreshGate;

  /// Replays aspects that arrived while the app was hidden. Called on resume so
  /// the first frame back shows current data instead of a stale dashboard.
  void resumeRefreshes() => notifications.resume();

  /// Stops tick-driven rebuilds while hidden. Data still lands in the fields.
  void suspendRefreshes() => notifications.suspend();

  /// Tells the host whether the UI can be seen.
  ///
  /// FlClash polls its dashboard only while the window is visible. Here the
  /// bridge's 1 s ticker keeps looping either way, but while hidden it skips the
  /// rates/dashboard snapshot: there is no frame to draw it in, and the first
  /// tick after resume pushes a fresh sample. Fire-and-forget on purpose — a
  /// lifecycle callback must not wait on a channel round trip, and the host
  /// defaults to visible, so a lost call costs one ignored sample at most.
  void setUiVisible(bool visible) => lifecycle.setUiVisible(visible);

  /// Only the controller itself may call its superclass notification, so the
  /// unit receives this tear-off instead of calling `super` itself.
  void _notifyAllListeners() => super.notifyListeners();

  /// Routes an event's aspects through the visibility gate.
  void _dispatch(Iterable<BoxAspect> aspects, bool batched) =>
      notifications.dispatch(aspects, batched);

  void _notify(Iterable<BoxAspect> aspects) => notifications.notify(aspects);

  // Preserve explicit notifications for callers that mutate several fields.
  @override
  void notifyListeners() => notifications.notifyAll();

  void setDataVisible(BoxData data, Object owner, bool visible) {
    if (_disposed) return;
    final changed = visibility.setData(data, owner, visible);
    if (ready && changed) _syncData(data);
  }

  /// Ref-counted counterpart for the group rows, so closing one of several
  /// live Proxies pages cannot turn off the visibility the others rely on.
  void setGroupsVisible(Object owner, bool visible) {
    if (_disposed) return;
    final changed = visibility.setGroup(owner, visible);
    if (ready && changed) {
      unawaited(act('groups.visible', {'visible': visibility.groupsVisible}));
    }
  }

  void _syncData(BoxData data) {
    // Must stay synchronous: BoxDataSubscription's demand contract expects one
    // bridge call per visibility change, and its tests assert the exact order.
    // The debouncer is for user-driven bursts (see BoxController.debouncer),
    // not for this negotiated subscription state.
    //
    // The two log tails are also gated on capture (openLogs): while it is off
    // the host records nothing, so a visible Logs page negotiates visible=false
    // and no reader runs. The host applies the same gate on its side.
    final captureGated = data == BoxData.logs || data == BoxData.logcat;
    final visible =
        visibility.dataVisible(data) && (!captureGated || logCaptureEnabled);
    unawaited(
      act(
        switch (data) {
          BoxData.memory => 'dashboard.memory.visible',
          BoxData.logcat => 'logs.logcat.visible',
          BoxData.testSession => 'groups.testSession.visible',
          _ => 'logs.visible',
        },
        {
          'visible': visible,
          // One recording level for both tails: the host log level setting becomes
          // logcat's filter spec, so the ring records at the floor the settings show.
          if (data == BoxData.logcat)
            'level': _hostSettings['logLevel'] ?? defaultLogLevel,
        },
      ),
    );
    // The kernel's tail is a separate producer; tell it whether anybody is
    // looking, so an unopened log screen costs no polling work.
    if (data == BoxData.logs) {
      unawaited(kernel.setKernelLogsVisible(visible).catchError((Object _) {}));
    }
  }

  /// Re-negotiates the two log tails after the capture verdict moved. Called
  /// when `openLogs` changes (the toolbar toggle, a restore, another engine's
  /// write): a tail that was off starts sampling, a tail that was on stops.
  void _resyncLogTails() {
    for (final data in const [BoxData.logs, BoxData.logcat]) {
      if (visibility.dataKeys.contains(data)) _syncData(data);
    }
  }

  Future<Json> profileStats(int id) => profileStatsCache.stats(id);

  Future<Uint8List?> appIcon(String package) {
    // Oldest-first eviction: insertion order is the closest thing this map has to an LRU, and
    // the screen scrolls forward, so the entries dropped are the ones least likely to be asked
    // for again. A re-fetch is one channel round trip and the icon decodes from bytes anyway.
    if (appIcons.length >= maxCachedAppIcons &&
        !appIcons.containsKey(package)) {
      appIcons.remove(appIcons.keys.first);
    }
    return appIcons.putIfAbsent(package, () async {
      try {
        return await call('apps.icon', {'package': package}) as Uint8List?;
      } catch (_) {
        return null;
      }
    });
  }

  Future<Json> processInfoFor(String path) {
    if (processInfo.length >= maxCachedProcesses &&
        !processInfo.containsKey(path)) {
      processInfo.remove(processInfo.keys.first);
    }
    return processInfo.putIfAbsent(path, () async {
      try {
        return json(
          await _processGate.run(() => call('apps.process', {'path': path})),
        );
      } catch (_) {
        return <String, dynamic>{};
      }
    });
  }

  bool get remote => dashboard['remote'] != null;
  bool get running => remote
      ? dashboard['remoteConnected'] == true
      : dashboard['status'] == 'Started';
  bool get transitioning =>
      ['Starting', 'Stopping'].contains(dashboard['status']);
  int get selectedConfigurationId =>
      (dashboard['selectedProfileId'] as num?)?.toInt() ?? -1;

  /// The member inside the selected group, as the groups wire reports it. This
  /// is the id the selection document and the host settings name; 0 when the
  /// wire has no row yet.
  int get selectedMemberId {
    final groupId = selectedConfigurationId;
    if (groupId <= 0) return 0;
    for (final group in groups) {
      if ((group['id'] as num?)?.toInt() == groupId) {
        return (group['selectedId'] as num?)?.toInt() ?? 0;
      }
    }
    return 0;
  }

  /// Named alias for [selectedConfigurationId]: the selected *configuration*
  /// (= subscription / profile) id.
  ///
  /// One id carries three names across the stack — "configuration" in the UI,
  /// `selectedProfileId` on the dashboard and `id` on the groups wire — because
  /// a configuration is also the container ("group") of its proxy members.
  /// This alias exposes the user-facing name so new code can use
  /// `configurationId` instead of the older [selectedConfigurationId]; it only
  /// delegates, it is not a second source of truth. The old name is kept for
  /// existing call sites.
  int get configurationId => selectedConfigurationId;

  /// Named alias for [selectedMemberId]: the selected *member* (node / proxy)
  /// id inside the selected group/configuration.
  ///
  /// Where [configurationId] names the group, this names the row inside it.
  /// `0` means the wire has no matching row yet. Delegates to
  /// [selectedMemberId]; new code should prefer this name.
  int get memberId => selectedMemberId;

  /// [selectedMemberId] with the last persisted selection document as the
  /// fallback (a stopped process may not have the groups wire filled yet).
  /// Used by previous/next, which needs the member it is stepping away from.
  Future<int> currentSelectionMemberId() async {
    final fromWire = selectedMemberId;
    if (fromWire > 0) return fromWire;
    try {
      final state = await (await _profileSelection).read();
      return state?.selectedProfileId ?? 0;
    } catch (error) {
      report(error);
      return 0;
    }
  }

  /// The host's route version: moves whenever anything that decides where traffic exits
  /// changed (selection, mode, route profile, reload, service state). A probe records the
  /// version it started under and discards an answer stamped with a different one; null on a
  /// wire from a host that predates the stamp, where the caller falls back to no gate.
  int? get routeVersion => (dashboard['routeVersion'] as num?)?.toInt();
  Json? get selectedConfiguration {
    for (final profile in configurations) {
      if (profile['id'] == selectedConfigurationId) return profile;
    }
    return null;
  }

  /// The group the selection document names, or 0 when nothing is selected.
  /// The node page's "leave node mode" path needs the profile the user last
  /// picked; the document is that memory (there is no preference copy).
  Future<int> rememberedGroupId() async {
    try {
      return (await (await _profileSelection).read())?.currentGroupId ?? 0;
    } catch (error) {
      report(error);
      return 0;
    }
  }

  /// Forgets the persisted selection (the boot guard's clearProfile recovery).
  /// The authority is `profile_selection.json`; clearing it is what stops the
  /// next build from re-arming the profile that crashed the launch.
  Future<void> clearSelection() async {
    try {
      await (await _profileSelection).clear();
    } catch (error) {
      report(error);
    }
  }

  Future<bool> _selectConfigurationQuietly(int id) async {
    // Dart-owned selection (ADR 0008 S4): resolve the group's member, mirror the
    // ids into settings, project the document, then follow with the core. The
    // restored preference is a group id, matching `configurationSelect`.
    // rememberNodeMode: false — a startup restore is not the user choosing this
    // node now, so it must not replay that node's remembered outbound mode.
    return configurationSelect(id, rememberNodeMode: false);
  }

  /// The LAN state owns the host's snapshot, the toggle's in-flight flag and
  /// their decision rules; these accessors keep the existing controller surface.
  late final LanState lanState;

  Json get lan => lanState.lan;
  set lan(Json value) => lanState.lan = value;
  bool get lanChanging => lanState.changing;
  set lanChanging(bool value) => lanState.changing = value;

  List<String> get lanAddresses => lanState.addresses;
  bool get canSetLanProxy => lanState.canSetProxy;
  List<String> get lanProxyEndpoints => lanState.proxyEndpoints;
  String? get lanCopyText => lanState.copyText;

  Future<void> refreshLan() => lanState.refresh();
  Future<bool> setLanProxy(
    bool enabled, {
    int? port,
    int? profileId,
    String? revision,
  }) => lanState.setProxy(
    enabled,
    port: port,
    profileId: profileId,
    revision: revision,
  );

  Future<void> initialize() async {
    // One attach per controller: `BoxApp._startup` calls this on mount, and a
    // test (or the error-state retry) may already have attached. A second
    // `lifecycle.start()` cancels the live event subscription and installs a
    // new one; an event landing in that cancel window is dropped. The retry
    // path still needs a re-attach after a FAILED first attempt, so the guard
    // keys on `ready`, not on "called once".
    if (ready) return;
    startupError = null;
    notifyListeners();
    // S6: this controller owns the document. The UI engine reads a stamp-checked
    // local view and relays every structural write through [documentRelay].
    // There is no io.flrone/profiles_doc handler here — attaching one would
    // make this engine a second owner.
    // The kernel lives in this process. The lifecycle unit installs the event
    // listeners before the connect, makes the non-blocking first attach and
    // (for a remote control) schedules the one prewarm retry.
    await lifecycle.start();
    try {
      await _applyReady(json(await call('ready')));
    } catch (error) {
      startupError = describe(error);
    }
    notifyListeners();
  }

  /// Applies the `ready` answer. Kept as one method so `initialize` still wraps
  /// the whole result in one try/catch and notifies exactly once at the end.
  Future<void> _applyReady(Json result) async {
    version = result['version'] as String? ?? '';
    coreVersion = result['coreVersion'] as String? ?? '';
    coreRef = result['coreRef'] as String? ?? '';
    buildFlavor = result['flavor'] as String? ?? 'full';
    systemAccentColor =
        (result['systemAccentColor'] as num?)?.toInt() ?? 0xff007aff;
    // One producer per field: in ffiMode the channel's await-ready map carries
    // no driver fields (status, startedAt, totals...). Seed the driver half from
    // the driver itself, or the first frame paints no status until the next 1 Hz
    // pulse. The channel half then lands under the same merge rule.
    dashboard = mergeDashboard(
      kernel.dashboardSlice,
      json(result['dashboard']),
      fromDriver: false,
    );
    catalog.replaceConfigurations(rows(result['profiles']));
    // `ready` already carries the catalog's group rows and the host baselines
    // them so the pump stays silent; seed them here or the Proxies screen
    // renders its empty state until a visibility toggle or catalog bump.
    if (result['groups'] is List) {
      catalog.seedGroups(rows(result['groups']));
    }
    // Order matters: the host snapshot is authoritative for its own keys; the
    // Dart preferences overlay is layered on top by the `settings` getter.
    _hostSettings = json(result['settings']);
    capabilities = BoxCapabilities.parse(result['capabilities']);
    preferences = json(result['preferences']);
    if (result['lan'] is Map) lan = json(result['lan']);
    final intent = result['intent'] as String?;
    if (intent != null) pendingIntents.add(intent);
    // A low-RAM device gets a smaller decoded-image budget than the desktop-sized default,
    // and the speed card's sparkline samples half as often (the day/hour totals come from
    // the cumulative dashboard counters, so the slower window loses no traffic count).
    lowRam = result['lowRam'] == true;
    traffic.setLowRam(lowRam);
    imageCache.maximumSizeBytes = (lowRam ? 24 : 50) << 20;
    // An AppRestart-level write or reset from before this attach; a reload does not clear it.
    applyRequired = result['applyRequired'] as String?;
    ready = true;
    // ADR 0002 phase 3c: mount the host's document views and publish host facts
    // before the first route read, which now goes to Go. The legacy one-time
    // route seed was retired with the Room chain; a failed attach is not fatal —
    // the kernel answers an empty set and the routing screen shows the Default.
    try {
      await dataSeedDocuments();
    } catch (error) {
      report(error);
    }
    for (final data in visibility.dataKeys) {
      _syncData(data);
    }
    // A Proxies page can mount before `ready` completes; its first
    // setGroupsVisible saw ready=false and sent nothing. Re-assert the
    // negotiated state now that the bridge is attached.
    if (visibility.groupsVisible) {
      unawaited(act('groups.visible', {'visible': true}));
    }
  }

  /// Kernel-event policy that stays with the controller: log lines are a
  /// kernel-log concern, so they go straight into [logBuffer] instead of
  /// the general event application path. Every other event is a driver event.
  void _onKernelEvent(Map<String, dynamic> event) {
    if (event['type'] == 'kernelLog') {
      logBuffer.onKernelLog(json(event['value']));
      return;
    }
    if (event['type'] == 'kernelLogs') {
      final value = event['value'];
      if (value is Map) {
        final payload = value['payload'];
        if (payload is String) {
          logBuffer.onKernelLogsPayload(payload, reset: value['reset'] == true);
        }
        return;
      }
      // The list shape is what older peers sent (and what the handshake tests feed).
      if (value is List) {
        for (final line in value) {
          logBuffer.onKernelLog(json(line));
        }
      }
      return;
    }
    _onEvent(event, fromDriver: true);
  }

  /// Connects the kernel control and guarantees the event listener is installed,
  /// whichever path needed the connection. `serviceStart` used to call
  /// `kernel.connect()` on its own: the connect could succeed before anything
  /// subscribed `kernel.events`, so every driver event was dropped by the
  /// broadcast controller — the speed card counted zero while the kernel
  /// reported an active, started core.
  Future<void> attachKernel({Duration timeout = Duration.zero}) =>
      lifecycle.attach(timeout: timeout);

  Future<bool> watchConnectionFeed(
    String feed,
    bool enabled, {
    int intervalMs = 0,
    bool details = false,
  }) => connectionsFeed.watch(
    feed,
    enabled,
    intervalMs: intervalMs,
    details: details,
  );

  /// Runs one connection control against the running core. The page's close
  /// button and "close all" used to go through the Clash API; the tracker is
  /// now reached directly over the action bus.
  Future<bool> invokeConnectionAction(ActionMethod method, [Json? data]) async {
    final override = _connectionActionOverride;
    if (override != null) {
      try {
        final reply = await override(method, data);
        return reply is bool ? reply : true;
      } catch (error) {
        report(error);
        return false;
      }
    }
    final attached = kernel.attached;
    if (attached == null) {
      report(
        const KernelProxyException(
          'The core is still starting. Try again in a moment.',
          unanswered: true,
        ),
      );
      return false;
    }
    try {
      final reply = await attached.invoke<Object?>(method, data: data);
      return reply is bool ? reply : true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  /// Drops the rendered rows after the page's feed is turned off, so a later
  /// open cannot flash the previous session's list before the first snapshot.
  void clearConnections() {
    // The feed's onChanged hook is this controller's dispatch, so a non-empty
    // clear notifies exactly once; a second dispatch here would rebuild twice.
    connectionsFeed.clear();
  }

  /// How long an on-demand attach waits for the driver to become available.
  ///
  /// A routing screen opened before startup finished uses this window instead
  /// of reporting the kernel unavailable. Attaching does not start the tunnel:
  /// `connect` only establishes the transport, and the prewarmed process opens
  /// the FFI driver on its own.
  static const kernelAttachTimeout = BoxLifecycle.attachTimeout;

  /// The wait before the startup attach's one retry, behind the prewarm window
  /// (`SagerNet.kt` prewarms 3 s after `Application.onCreate`). A mutable seam
  /// only so a test need not sleep through it. Kept as a getter/setter pair so
  /// existing test seams keep working while the value lives in the unit.
  @visibleForTesting
  static Duration get kernelAttachRetryDelay =>
      // The forwarding getter is itself the test seam; the unit's field is
      // annotated for direct tests of the extracted unit.
      // ignore: invalid_use_of_visible_for_testing_member
      BoxLifecycle.attachRetryDelay;
  @visibleForTesting
  static set kernelAttachRetryDelay(Duration value) =>
      // ignore: invalid_use_of_visible_for_testing_member
      BoxLifecycle.attachRetryDelay = value;

  /// Every method-channel reply is normalized here. Without this, callers that
  /// cast a reply to `Json` fail with
  /// `type '_Map<Object?, Object?>' is not a subtype of type 'Map<String, dynamic>'`.
  @override
  Future<dynamic> call(String method, [Json? args]) async =>
      normalizePlatformValue(
        await _channel.invokeMethod<dynamic>(method, args),
      );

  /// S6: relay one structural document op to the owner. Kotlin's
  /// `DartProfileWriter` forwards this envelope over `io.flrone/profiles_doc`; the owner runs the existing Dart document op and
  /// replies with its result/error. The error text is preserved verbatim — no
  /// silent null for a structural write. After a successful reply the local
  /// read-only view is invalidated so the next read reparses the owner's bytes.
  Future<dynamic> Function(String method, Map<String, dynamic> args)?
  documentRelay;

  Future<dynamic> relayDocument(String method, [Json args = const {}]) async {
    final relay = documentRelay;
    if (relay == null) {
      throw StateError('no document owner relay is configured');
    }
    final result = await relay(method, args);
    configurationStore.invalidate();
    return result;
  }

  /// Diagnostics for the in-app "configuration document" section: a forced
  /// re-parse of `<filesDir>/documents/profiles.json`, never a cached snapshot.
  /// The returned sealed type is the only shape the UI sees (see
  /// [ConfigurationDocumentStatus]).
  Future<ConfigurationDocumentStatus> profileDocumentStatus() =>
      configurationDocumentStatusFn?.call() ?? configurationStore.status();

  /// The *host's* view of the same document: the directory Kotlin reads,
  /// whether the file is there, the row counts its parser produced, and the
  /// parse error when it has one. Dart's own status answers from the file it
  /// wrote; a catalog that stays empty while that status looks healthy means
  /// the two sides disagree about the file, and this is the row that says why.
  Future<Json> profileDocumentKotlinView() async =>
      profileDocumentKotlinViewFn?.call() ??
      json(await call('data.profilesView'));

  void clearApplyRequired() => autoApply.clear();

  /// Runs a bridge action and reports its reply. A boolean reply is the host's
  /// own verdict (the test-session bus's start answers false when a session is
  /// already running), so it is returned as-is rather than flattened to true.
  /// Any other reply means the call completed without throwing.
  Future<bool> act(String method, [Json? args]) async {
    try {
      final reply = await call(method, args);
      return reply is bool ? reply : true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  Future<bool> setPreference(String key, dynamic value) =>
      setPreferences({key: value});

  Future<bool> setPreferences(Json values) async {
    final hadCapture = logCaptureEnabled;
    try {
      preferences = json(await preferencesSet(values));
      _notify([BoxAspect.state, BoxAspect.appearance]);
      // The capture verdict moved: the tails re-negotiate now, not on the next
      // page mount, so the toggle starts/stops sampling while the screen is open.
      if (logCaptureEnabled != hadCapture) _resyncLogTails();
      return true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  Future<void> setSetting(
    String key,
    dynamic value, {
    bool restart = true,
    bool autoRestart = false,
  }) async {
    // ADR 0005 phase 2: UI-only keys are Dart-owned; they never touch the channel
    // and never raise a reload/restart badge (there is no service input behind them).
    if (uiOnlyKeys.contains(key)) {
      await setPreference(key, value);
      return;
    }
    if (serviceSettingsChanging || autoRestart && transitioning && !remote) {
      return;
    }
    // Every write applies on its own: Reload/TunnelRestart are performed by the host
    // (settings.set), and an AppRestart key simply takes effect on the next launch.
    // No restart flag crosses the channel any more.
    if (autoRestart) {
      serviceSettingsChanging = true;
      _notify([BoxAspect.state]);
    }
    try {
      final saved = json(await settingsSet(key, value));
      if (!_disposed) {
        _hostSettings = saved;
        // No manual Apply badge any more: the host reloads Reload-level writes and the
        // dashboard stays free of a restart prompt.
        applyRequired = null;
        _notify([BoxAspect.state]);
      }
    } catch (error) {
      report(error);
    } finally {
      if (autoRestart) {
        serviceSettingsChanging = false;
        if (!_disposed) _notify([BoxAspect.state]);
      }
    }
  }

  Future<bool> setSettings(Json values, {bool restart = true}) async {
    // Split the batch: overlay keys go to the Dart `preferences` document, the
    // rest to the authoritative channel. Only the authoritative half can carry
    // a restart, so a pure-UI batch never raises the badge.
    final parts = splitSettings(values);
    var ok = true;
    if (parts.overlay.isNotEmpty) {
      ok = await setPreferences(parts.overlay) && ok;
    }
    if (parts.authoritative.isNotEmpty) {
      // A patch that touches the tunnel's shape needs a new descriptor. The host
      // performs the restart (settings.patch covers every caller), so the UI must
      // not raise the manual "Restart Flrone" badge for it.
      final tunnelPatch =
          restart &&
          running &&
          !remote &&
          parts.authoritative.keys.any(tunnelRestartKeys.contains);
      try {
        _hostSettings = json(
          await settingsPatch(parts.authoritative, restart: tunnelPatch),
        );
        applyRequired = null;
        _notify([BoxAspect.state]);
      } catch (error) {
        report(error);
        ok = false;
      }
    }
    return ok;
  }

  /// Returns the listed settings (every Throne setting when [keys] is empty) to their Throne defaults.
  /// Restarting stays on demand: the bridge reloads or raises the restart badge only when a key that
  /// actually changed needs it, and a reset that changed nothing leaves the running core alone.
  /// UI-only keys are dropped from the Dart overlay instead of crossing the channel.
  Future<bool> resetSettings(List<String> keys) async {
    final overlayKeys = keys.where(uiOnlyKeys.contains).toList();
    final authoritativeKeys = keys
        .where((key) => !uiOnlyKeys.contains(key))
        .toList();
    var ok = true;
    if (overlayKeys.isNotEmpty) {
      final cleared = <String, dynamic>{
        for (final key in overlayKeys) key: null,
      };
      ok = await setPreferences(cleared) && ok;
    }
    if (authoritativeKeys.isNotEmpty || keys.isEmpty) {
      // An empty list means "all Throne settings"; the channel still owns that.
      try {
        _hostSettings = json(await settingsReset(authoritativeKeys));
        _notify([BoxAspect.state]);
      } catch (error) {
        report(error);
        ok = false;
      }
    }
    return ok;
  }

  void report(Object error) {
    if (!_disposed) {
      eventBus.emit(
        BoxMessageEvent(describe(error), level: BoxMessageLevel.error),
      );
    }
  }

  /// UI-initiated banner message, emitted on [messageEvents].
  void showMessage(String text) {
    if (!_disposed) eventBus.emit(BoxMessageEvent(text));
  }

  /// A user-facing one-liner for [error].
  ///
  /// The engine-link and action-bus exceptions carry a sentence their own code
  /// wrote; the class prefix in front of it ("KernelProxyException: ...") reads
  /// as an internal failure rather than an answer, so it is dropped here. A
  /// refusal keeps the kernel's code for a report, since the text alone cannot
  /// be matched back to the Go handler.
  static String describe(Object error) => switch (error) {
    PlatformException() => error.message ?? error.code,
    KernelProxyException(:final message, :final code) =>
      code == null ? message : '$message ($code)',
    ActionException(:final message) => message,
    _ => error.toString(),
  };

  /// [event] from the driver's own status feed, as opposed to the channel.
  @visibleForTesting
  void handleEvent(dynamic event, {bool fromDriver = false}) =>
      _onEvent(event, fromDriver: fromDriver);

  /// [event] raised by this engine's own local subsystems (W1: the
  /// subscription runtime hosted next to the document owner). Same dispatcher
  /// as the channel events — spinners, snackbars and the report dialog cannot
  /// tell which engine raised the event, and must not need to.
  void handleLocalEvent(dynamic event) => _onEvent(event);

  /// The subscription queue this engine hosts, when it owns the document
  /// (`ui_engine.dart` sets it inside [installDocumentOwner]). UI-originated
  /// refresh/create operations call it directly — the same single-writer
  /// queue a Kotlin-routed command lands on, one round trip shorter. Null on
  /// an engine without the owner install (production has no other engine to
  /// route the command to).
  SubscriptionControl? subscriptionRuntime;

  /// Releases [subscriptionRuntime] and detaches its Kotlin command handler.
  /// Set by `ui_engine.dart` (box.dart cannot import that file), so a disposed
  /// controller never leaves a queue whose next job would write through a dead
  /// host. Null on an engine without the owner install.
  Future<void> Function()? subscriptionRuntimeDisposer;

  /// Times one event's synchronous handling. The turn profiler showed the
  /// start freeze sits on the UI isolate (`ui drift` ≈ frame gap); a line here
  /// names the event type when the cost is in the handler rather than in the
  /// rebuild the notification schedules.
  void _onEvent(dynamic event, {bool fromDriver = false}) {
    if (_disposed) return;
    final began = DateTime.now();
    try {
      _applyEvent(event, fromDriver: fromDriver);
    } finally {
      final ms = DateTime.now().difference(began).inMilliseconds;
      if (ms >= 12) _noteSlowEvent(event, ms);
    }
  }

  DateTime? _lastSlowEventNote;

  void _noteSlowEvent(dynamic event, int ms) {
    final now = DateTime.now();
    final last = _lastSlowEventNote;
    if (last != null && now.difference(last) < const Duration(seconds: 2)) {
      return;
    }
    _lastSlowEventNote = now;
    final item = event is Map<String, dynamic> ? event : json(event);
    final value = item['value'];
    final size = value is Map
        ? value.length
        : value is List
        ? value.length
        : 0;
    // Enough to tell a small live-fields dashboard from one carrying a catalog;
    // the field list is only built on this slow path.
    final keys = value is Map && value.length > 12
        ? ' keys=${value.keys.take(8).join(',')}'
        : '';
    unawaited(
      call('log.note', {
        'text': 'slow event ${item['type']} ${ms}ms (fields=$size$keys)',
      }).then((_) {}, onError: (_) {}),
    );
  }

  void _applyEvent(dynamic event, {bool fromDriver = false}) {
    if (_disposed) return;
    final item = json(event);
    final value = item['value'];
    final type = '${item['type']}';
    if (value is Uint8List && bulkEventTypes.contains(type)) {
      // The host encodes on its producing thread and hands over bytes; where they are decoded
      // is this isolate's decision (see [bulkDecodeBytes]). Own a copy before queueing: the
      // codec returns a view into the event's envelope buffer, and the decode runs after this
      // dispatch returns (or on another isolate).
      bulkDecoder.enqueue(type, Uint8List.fromList(value));
      return;
    }
    if (fromDriver) {
      driverEventCount++;
      lastDriverEventAt = DateTime.now();
      if (item['type'] == 'dashboard') {
        lastDriverDashboard = json(value);
      } else if (item['type'] == 'rates') {
        driverRateCount++;
        lastDriverRateAt = DateTime.now();
      }
    }
    // One dispatch contract: a handler returns the aspects it changed (null =
    // nothing to notify). The tail below is the ONLY place an event notifies,
    // so a handler cannot mutate state and silently skip the notification by
    // returning early — the mixed contract this switch used to have.
    final aspects = _applyEventFields(type, value, fromDriver: fromDriver);
    if (aspects == null) return;
    // A burst of list events shares one rebuild; everything else notifies as it
    // lands. While hidden, high-frequency aspects are held for the resume flush.
    _dispatch(aspects, _batchedTypes.contains(type));
  }

  /// The field half of one event: mutate the controller's state and answer with
  /// the aspects that moved, or null when the event changed nothing a watcher
  /// reads (or published its own notification through a dedicated feed).
  List<BoxAspect>? _applyEventFields(
    String type,
    Object? value, {
    required bool fromDriver,
  }) {
    var aspects = const [BoxAspect.state];
    switch (type) {
      case 'memory':
        final nextMemory = json(value);
        if (const DeepCollectionEquality().equals(memory, nextMemory)) {
          return null;
        }
        memory = nextMemory;
        aspects = const [BoxAspect.memory];
      case 'lan':
        lan = json(value);
      // The system is short of memory: ART's gc/trimHeap cannot touch the Dart heap, so the
      // decoded images (the largest thing the UI keeps) are dropped here instead.
      case 'memoryTrim':
        imageCache.clear();
        imageCache.clearLiveImages();
        // Icon bytes are not counted by imageCache; a trim is exactly when they should go.
        appIcons.clear();
        processInfo.clear();
        return null;
      // Go pushes the OpenVPN/OpenConnect status list on every endpoint change.
      // Cache the newest snapshot and fan it out; the value is a JSON array,
      // never an answer or a secret.
      case 'vpnStatus':
        final statuses = value is List
            ? [
                for (final item in value)
                  if (item is Map) json(item),
              ]
            : <Json>[];
        vpnStatusSnapshot = List<Json>.unmodifiable(statuses);
        eventBus.emit(VpnStatusEvent(vpnStatusSnapshot));
        return null;
      // The host's traffic poller: one attributed delta per tick (hosts/nodes/rules/apps).
      case 'trafficDeltas':
        eventBus.emit(BoxTrafficDeltaEvent(json(value)));
        return null;
      case 'dashboard':
        // One merge rule for both feeds: each frame writes only the fields its
        // source owns (see [mergeDashboard]).
        final nextDashboard = mergeDashboard(
          dashboard,
          json(value),
          fromDriver: fromDriver,
        );
        if (const DeepCollectionEquality().equals(dashboard, nextDashboard)) {
          return null;
        }
        const counters = {
          'memory',
          'goroutines',
          'uploadTotal',
          'downloadTotal',
          'connections',
        };
        Json state(Json data) => Map.fromEntries(
          data.entries.where((entry) => !counters.contains(entry.key)),
        );
        aspects =
            const DeepCollectionEquality().equals(
              state(dashboard),
              state(nextDashboard),
            )
            ? const [BoxAspect.traffic]
            : const [BoxAspect.state, BoxAspect.traffic];
        final wasRunning = running;
        dashboard = nextDashboard;
        selectionRestore.dashboardArrived();
        // ADR 0008 P1-5: the dashboard is the authoritative state event for a
        // selection change (it carries the current group id), so publish the
        // shared selection document from here. Go/Kotlin read the file; writing
        // stays in Dart. The groups event writes too for the member id, which
        // arrives on a separate frame.
        _publishSelectionDocument();
        // The selection the profiles screen remembered is restored here, from
        // a state event that actually carries `selectedConfigurationId` (a profiles
        // event alone cannot tell whether the host has a selection).
        selectionRestore.maybeRestore();
        // The tunnel is up but this controller has not attached to the kernel
        // yet (cold start, or a controller recreated while the core kept
        // running). Attaching is idempotent.
        if (running && !remote) unawaited(lifecycle.reconnect());
        // A driver restart re-created the Go feed; re-arm the demand on
        // the transition into a running core, not only on the next page open.
        if (!wasRunning && running) unawaited(connectionsFeed.send());
        // Bettbox clears its traffic window and totals when the session ends, so the next start
        // draws a curve of its own instead of continuing the one the previous session left.
        if (wasRunning && !running) {
          traffic.reset();
        }
        // A rules-only change waiting for the tunnel: a start that finishes arms
        // its window (the build it ran may predate the change), a stop drops it.
        autoApply.onDashboard(running: running, transitioning: transitioning);
      case 'profiles':
        // S6: the owner changed the document; drop the local read-only view so
        // the next read reparses the new bytes (the catalog wire itself only
        // carries the rows, not the full document).
        configurationStore.invalidate();
        profileStatsCache.clear();
        catalog.replaceConfigurations(rows(value));
        selectionRestore.maybeRestore();
      case 'groups':
        // The helper owns its dispatch: the encoded bulk frame reaches it
        // without passing through this switch, so both paths notify from there.
        _applyGroups(value);
        return null;
      case 'subscriptionState':
        // Queue state of one subscription group (gid -> 0 idle / 1 queued / 2 running).
        // Idle removes the entry; queued/running keep the profile card's spinner alive
        // across the whole download. State is merged into BoxAspect.state so watchers
        // rebuild immediately, without waiting for the (possibly absent) report event.
        final queue = json(value);
        final gid = (queue['gid'] as num?)?.toInt();
        final state = (queue['state'] as num?)?.toInt() ?? 0;
        if (gid == null) return null;
        subscriptionRun.applyState(gid, state);
      // The three live feeds notify through their own change callbacks (the
      // same ones the bulk-decode path uses), so a map frame and an encoded
      // frame dispatch identically. Nothing for the event tail to add.
      case 'connections':
        _applyConnections(value);
        return null;
      case 'logs':
        _applyLogs(value);
        return null;
      case 'logcat':
        _applyLogcat(value);
        return null;
      case 'testSession':
        testSession = json(value);
        aspects = const [BoxAspect.testSession];
      case 'ruleSets':
        // Kernel's post-start rule-set update result: {updated, error, at}.
        // A dedicated aspect keeps the caption out of the 1 Hz traffic rebuilds.
        ruleSetsStatus = json(value);
        aspects = const [BoxAspect.ruleSetsStatus];
      case 'settings':
        _hostSettings = json(value);
      case 'preferences':
        final nextPreferences = json(value);
        if (const DeepCollectionEquality().equals(
          preferences,
          nextPreferences,
        )) {
          return null;
        }
        final hadCapture = logCaptureEnabled;
        preferences = nextPreferences;
        // A restore or another engine's write can move the capture verdict too.
        if (logCaptureEnabled != hadCapture) _resyncLogTails();
        aspects = const [BoxAspect.state, BoxAspect.appearance];
      case 'rates':
        // The host does not emit rates in ffiMode (the driver's status feed is
        // their only producer); nothing to arbitrate here.
        // A hidden app has no frame for the chart, so no point is appended: the FFI status
        // feed keeps ticking while backgrounded, and appending to a window nobody draws was
        // pure per-second list/allocation work. The rate itself stays current and the first
        // tick after resume appends again, so the first frame back is neither stale nor
        // empty. The traffic ledger samples the cumulative dashboard totals independently,
        // so no traffic count is lost. `inactive` windows (shade, split screen, a dialog)
        // are still visible and keep sampling.
        traffic.sample(json(value), append: refreshGate.shouldRebuild);
        aspects = const [BoxAspect.traffic];
      case 'error':
        eventBus.emit(BoxMessageEvent(value.toString()));
        return null;
      case 'applyRequired':
        // An explicit notice supersedes a rules-only reload still waiting in the
        // window: that reload would build the config the explicit path is about
        // to replace, from a selection the user has already moved past.
        autoApply.cancel();
        applyRequired = value.toString();
      case 'configChanged':
        // A refresh moved only the running config's content; the host already
        // re-derived that the profile and route a build resolves are the running
        // ones. Collapse the burst into one reload (see
        // [AutoApplyController.schedule]).
        autoApply.schedule();
        return null;
      case 'applyFailed':
        // A reload could not apply its build and fell back to the previous config
        // (KernelService.reloadService): the change is still pending, so the
        // manual badge returns even though the tunnel stayed up.
        autoApply.raiseReloadBadge();
        return null;
      case 'serviceReload':
        // A widget/tile/notification reload reached the FFI driver (FlroneKernel.onReloadWanted).
        unawaited(
          kernel.reloadService(reason: 'widget/tile/notification reload'),
        );
        return null;
      case 'serviceStartWanted':
        // t13/T7-06: an automatic start (tile, boot, always-on VPN) could not build its own
        // config because this engine owns the selection document, so the service handed the
        // start over (FlroneKernel.onStartWanted). Running our own start is the only path that
        // can build that config: `startService` builds it and starts the native core, and its
        // `state.markRunning` report is what ends the service's bounded wait — the service fails
        // the start (and stops) if no report arrives, so this must not be swallowed.
        unawaited(
          kernel.startService().catchError((Object error) {
            report(error);
          }),
        );
        return null;
      case 'serviceStop':
        // A widget/tile/notification stop in ffiMode: the service is already
        // stopping, so the driver only closes the core it owns.
        unawaited(
          kernel.stopCoreFromHost().catchError((Object error) {
            report(error);
          }),
        );
        return null;
      case 'wifi.state':
        // The Android monitor saw the SSID/BSSID change (FlroneKernel.onWifiChanged); the core
        // that owns the routing rules is Dart's, so the re-read happens here.
        unawaited(
          kernel.updateWifiState().catchError((Object error) {
            report(error);
          }),
        );
        return null;
      case 'subscriptionReport':
        // Errors and untitled status lines are snackbars; a popup report opens the change window
        // (SubscriptionReportDialog equivalence) — the app shell listens on the stream. While a
        // multi-profile run collects them, none of those surfaces pops: the run ends in one result.
        final report = json(value);
        if (subscriptionRun.collect(report)) return null;
        if (report['kind'] == 'popup') {
          eventBus.emit(SubscriptionReportEvent(report));
        } else {
          final group = report['groupName']?.toString() ?? '';
          eventBus.emit(
            BoxMessageEvent(
              group.isEmpty
                  ? report['text'].toString()
                  : '$group: ${report['text']}',
              level: report['kind'] == 'error'
                  ? BoxMessageLevel.error
                  : BoxMessageLevel.info,
            ),
          );
        }
        return null;
      case 'intentAvailable':
        call('intent.take')
            .then((uri) {
              if (uri is String) {
                pendingIntents.add(uri);
                eventBus.emit(const IntentAvailableEvent());
              }
            })
            .catchError(report);
        return null;
      default:
        return null;
    }
    return aspects;
  }

  /// Bulk feeds decode in arrival order: an isolate hop is long enough for a later batch to
  /// overtake the one before it, and both log tails are ordered streams. The queue itself
  /// lives in [BulkDecoder].
  late final BulkDecoder bulkDecoder;

  /// One page of connections, whole. Split out of the event switch so the encoded bulk path
  /// and the map path share exactly one implementation.
  void _applyConnections(Object? value) {
    connectionsFeed.replace(rows(value));
  }

  /// The group rows, whole. Both shapes land here: the counts-only map every other screen
  /// renders, and the encoded node rows the Proxies screen asks for via `groups.visible`.
  ///
  /// Groups are not a batched type, so this notifies like any other state event — the bulk hop
  /// only moves the decode, not the moment the field becomes readable.
  void _applyGroups(Object? value) {
    // The catalog owns the previous-items merge.
    catalog.applyGroups(rows(value));
    // ADR 0008 P1-5: the groups wire carries the selected member id; combined
    // with the dashboard's group id it completes the selection document.
    _publishSelectionDocument();
    // Groups are not a batched type: both the map frame and the encoded bulk
    // frame notify here, at the moment the field becomes readable.
    _dispatch(const [BoxAspect.state], false);
  }

  /// One batch of the host's own log tail (`core.log`), with the channel/kernel id-space rule.
  void _applyLogs(Object? value) => logBuffer.applyLogs(value);

  /// Drops this process's FFI kernel rows and any pending kernel lines.
  void clearKernelLogs() => logBuffer.clearKernelLogs();

  /// One batch of the Android logcat ring.
  void _applyLogcat(Object? value) => logBuffer.applyLogcat(value);

  @override
  void dispose() {
    _disposed = true;
    // The local subscription queue is a controller-lifetime resource: cancel
    // it before the host bridge and the document store it writes through go
    // away. The disposer also detaches the Kotlin command handler.
    final subscriptionDisposer = subscriptionRuntimeDisposer;
    subscriptionRuntimeDisposer = null;
    if (subscriptionDisposer != null) unawaited(subscriptionDisposer());
    autoApply.cancel();
    logBuffer.dispose();
    lifecycle.dispose();
    configurationStore.dispose();
    kernel.dispose();
    catalog.clearCaches();
    eventBus.close();
    // The unit must be released after the other units but before the
    // controller's own ChangeNotifier: once disposed, no callback can fire a
    // notification through this controller again.
    notifications.dispose();
    super.dispose();
  }
}

/// Hands the one [BoxController] to a widget subtree.
///
/// It used to be the app's second notification system: a `ListenableBuilder`
/// over the controller plus an `InheritedModel` keyed by [BoxAspect], rebuilt
/// on every notify and subscribed per aspect. That duplicated the Riverpod
/// bridge (`boxAspectsChangesProvider` → field providers), so one field change
/// rebuilt two trees. Rebuilds now belong to the provider layer alone; this is
/// only a read path for the action helpers that need the controller itself
/// (`restoreDefaultsAction`, `openUrl`).
class BoxScope extends StatelessWidget {
  const BoxScope({super.key, required this.controller, required this.child});
  final BoxController controller;
  final Widget child;
  @override
  Widget build(BuildContext context) =>
      _BoxControllerScope(controller: controller, child: child);

  /// The controller, without subscribing — no rebuild follows from this call.
  /// [aspect] is accepted for source compatibility and ignored: per-aspect
  /// rebuilds are the provider layer's job (`logsProvider`, `trafficProvider`,
  /// ...).
  static BoxController of(
    BuildContext context, {
    BoxAspect aspect = BoxAspect.state,
  }) => context
      .dependOnInheritedWidgetOfExactType<_BoxControllerScope>()!
      .controller;
}

class _BoxControllerScope extends InheritedWidget {
  const _BoxControllerScope({required this.controller, required super.child});
  final BoxController controller;
  @override
  bool updateShouldNotify(_BoxControllerScope oldWidget) =>
      controller != oldWidget.controller;
}

extension BoxContext on BuildContext {
  /// The controller for an action closure. Not a rebuild subscription.
  BoxController get box => BoxScope.of(this);

  /// Same read; the aspect argument is gone with the per-aspect inheritance.
  BoxController watchBox(BoxAspect aspect) => BoxScope.of(this);
}

/// A byte count as `0 B`, `1.0 KB`, `175.5 GB`; the shared ladder lives in
/// [memoryBytesText], the panel's display keeps the trailing `.0`.
String bytes(num value) => memoryBytesText(value);
