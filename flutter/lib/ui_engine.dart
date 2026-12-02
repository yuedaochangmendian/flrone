// The document-owner installation for the UI engine (single-engine phase W1).
//
// This engine hosts the single writer of `documents/profiles.json`
// ([ProfileDocumentOwner]) while the kernel stays where it is today: the
// service engine, reached through the UI's [KernelProxy]. The kernel
// switchover is a later phase (W5) and is deliberately NOT touched here —
// running the FFI driver in this engine while `ServiceEngineManager` still
// brings the service engine up on every start would produce two cores and two
// TUNs.
//
// Responsibilities, all installed once from `main.dart` before `runApp`:
//
//   * `io.flrone/profiles_doc` — Kotlin's write bridge (DartProfileWriter)
//     delivers its envelope here; the owner runs the document op and replies.
//     Kotlin elects this engine as the primary owner (`attachUi`), so every
//     Kotlin catalog write (ProfileManager, GroupRepo, backup, the
//     subscription poller) lands on this owner.
//   * The controller's `documentRelay` routes UI-originated structural writes
//     to the local owner instead of the cross-engine `profiles.relay` hop —
//     the same single writer, one fewer round trip.
//   * The one-time legacy Xray row migration rides the owner. Its action
//     crossing goes through the *service* kernel (`controller.kernel.attached`),
//     exactly like every other action the UI engine issues today; a null
//     attach throws so the owner's lazy scan fails fast and is retried once
//     the driver attaches.
//
// Failure contract: the document handler answers failures to Kotlin (fail
// closed) — a structural write is never silently lost.

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import 'dart:async' show unawaited;

import 'box.dart';
import 'core/action.dart' show ActionMethod;
import 'core/platform_value.dart';
import 'data/configuration_store.dart' show ConfigurationStoreFs;
import 'data/legacy_xray_migration.dart' show LegacyXrayMigrationReply;
import 'data/profile_document_owner.dart';
import 'services/subscription_runtime.dart';

/// The channel Kotlin's [DartProfileWriter] writes through. The name must stay
/// identical to the constant in `DartProfileWriter.kt`.
const profilesDocChannel = MethodChannel('io.flrone/profiles_doc');

/// The channel Kotlin's [SubscriptionRouter] delivers subscription queue
/// commands through. The name must stay identical to the constant in
/// `SubscriptionRouter.kt`. This is NOT the box bridge: the box channel is
/// Dart→Kotlin only (BoxController never installs a handler for it), so a
/// Kotlin→Dart command sent there would come back `notImplemented`.
const uiSubscriptionsChannel = MethodChannel('io.flrone/ui_subscriptions');

/// Installs the document-owner wiring on [controller]. The kernel wiring is
/// untouched: [BoxController.kernel] stays whatever the caller built (the
/// production [KernelProxy] in main.dart, the in-process driver in tests).
///
/// [storeFs] is a test seam: the owner's store is its own instance (the file
/// on disk is the shared truth between it and the controller's view), so a
/// test needs to hand the owner the same in-memory filesystem it asserts on.
///
/// Returns the document owner so tests (and later phases) can drive or
/// detach it explicitly.
ProfileDocumentOwner installDocumentOwner(
  BoxController controller, {
  ConfigurationStoreFs? storeFs,
}) {
  final owner = ProfileDocumentOwner(
    // The host fact the store path comes from: the same `document.path`
    // answer ServiceBridge serves for the service engine. The UI bridge
    // (FlronePlatformBridge) carries the identical arm.
    () async {
      final reply = await controller.call('document.path');
      return reply is Map
          ? Map<String, dynamic>.from(reply)
          : <String, dynamic>{};
    },
    // The scan needs the Go action bus, which lives behind the service
    // kernel. A lazy scan before the driver attaches (or with the proxy
    // disconnected) fails fast (no marker); the owner retries it once the
    // attach lands — the same semantics as the service path.
    migrateLegacyXrayRow: (type, json) async {
      final attached = controller.kernel.attached;
      if (attached == null) {
        throw StateError('the kernel action bus is not attached yet');
      }
      final reply = await attached.invoke<Object?>(
        ActionMethod.profileMigrate,
        data: <String, dynamic>{'type': type, 'json': json},
      );
      final parsed = LegacyXrayMigrationReply.fromWire(reply);
      if (parsed == null) {
        throw StateError('profileMigrate answered a non-object');
      }
      return parsed;
    },
    refreshCatalog: () async {
      try {
        await controller.call('data.refresh');
      } catch (_) {
        // An invalidation that cannot reach the host (engine teardown) must
        // not turn a successful document write into a failure.
      }
    },
    storeFs: storeFs,
  );
  // The narrow Kotlin duties ride the same write path as before (S6): the UI
  // engine reaches them through the box bridge's `profiles.platform` arm.
  owner.bindDuties(
    repositionTestResults: (groupId) =>
        controller.configurationPlatform('sort.reposition', {'id': groupId}),
    beginGroupEdit: (groupId) =>
        controller.configurationPlatform('revision.edit', {'id': groupId}),
    rescheduleSubscriptions: () =>
        controller.configurationPlatform('subscription.schedule', {}),
  );

  // The subscription queue rides the owner too (single-writer S6): a refresh
  // writes profiles.json through this engine's document store, so the queue
  // must live here — the W1 service-side gate (`ownerRetired`) refuses every
  // service-side write, and a queue left in the service engine would fail on
  // the first refresh. The shared runtime (`subscription_runtime.dart`) is the
  // exact wiring the service worker ran; only the seams differ:
  //   * the store is the owner's own (this engine is the one writer);
  //   * the host seam is the box bridge (`subscription.fetch`,
  //     `revision.ticket`, `revision.holds`, `subscription.foreground`),
  //     whose Kotlin arms call the SAME objects ServiceBridge does;
  //   * events go straight into the controller's dispatcher — the same
  //     `subscriptionState` / `subscriptionReport` handling (spinners,
  //     snackbars, the report dialog) the service engine's events fed.
  final runtime = SubscriptionRuntime(
    host: (method, [args]) => controller.call(method, args),
    storeOf: () => owner.store,
    emit: (type, value) => controller.handleLocalEvent(<String, dynamic>{
      'type': type,
      'value': value,
    }),
    actionInvoke: (method, data) async {
      final attached = controller.kernel.attached;
      if (attached == null) {
        throw StateError('the kernel action bus is not attached yet');
      }
      return attached.invoke<Object?>(method, data: data);
    },
    driverReady: () => controller.kernel.driverReady,
  );
  _subscriptionRuntime = runtime;
  // The UI's own refresh/create entry points reach the queue through the
  // controller (no import cycle: box.dart declares the field, this file fills
  // it).
  controller.subscriptionRuntime = runtime;
  controller.subscriptionRuntimeDisposer = disposeSubscriptionRuntime;
  _controllerDetachers.add(() => controller.subscriptionRuntime = null);

  // Kotlin's subscription command surface into THIS engine's queue
  // (`SubscriptionRouter`): fire-and-forget refresh/refreshAll/awaitIdle and
  // the awaitable refreshMany/create the poller and the editor rely on. The
  // reply contract is the service engine's old one, byte for byte: refreshMany
  // answers `{ok, gids}` after the queue idled, create answers
  // `{ok, gid, name, added, reportText}` (or fails with the editor sentence).
  uiSubscriptionsChannel.setMethodCallHandler((call) async {
    final args = normalizePlatformValue(call.arguments);
    final map = args is Map
        ? Map<String, dynamic>.from(args)
        : <String, dynamic>{};
    switch (call.method) {
      case 'subscription.refresh':
        final gid = (map['gid'] as num?)?.toInt() ?? 0;
        unawaited(
          runtime
              .refresh(
                gid,
                showDiff: map['showDiff'] == true,
                foreground: map['foreground'] != false,
              )
              .then(
                (_) {},
                onError: (Object error) {
                  debugPrint('uiEngine: subscription.refresh failed: $error');
                },
              ),
        );
        return null;
      case 'subscription.refreshAll':
        unawaited(
          runtime
              .refreshAll(
                onlyAllowed: map['onlyAllowed'] == true,
                foreground: map['foreground'] != false,
              )
              .then(
                (_) {},
                onError: (Object error) {
                  debugPrint(
                    'uiEngine: subscription.refreshAll failed: $error',
                  );
                },
              ),
        );
        return null;
      case 'subscription.awaitIdle':
        await runtime.awaitIdle();
        return null;
      case 'subscription.refreshMany':
        final gids = <int>{
          for (final raw in (map['gids'] as List? ?? const <Object?>[]))
            if (raw is num) raw.toInt(),
        };
        await runtime.refreshMany(gids, foreground: map['foreground'] == true);
        return <String, dynamic>{'ok': true, 'gids': gids.toList()};
      case 'subscription.create':
        return runtime.create(map);
      default:
        throw MissingPluginException(
          'unknown ui_subscriptions method: ${call.method}',
        );
    }
  });

  // The single document write surface. One handler per engine: installing it
  // here is what makes this engine the owner Kotlin can elect.
  profilesDocChannel.setMethodCallHandler((call) async {
    if (call.method != 'document') {
      throw MissingPluginException(
        'unknown profiles_doc method: ${call.method}',
      );
    }
    final envelope = normalizePlatformValue(call.arguments);
    if (envelope is! Map<String, dynamic>) {
      throw ArgumentError('missing document envelope');
    }
    final method = envelope['method'];
    if (method is! String) {
      throw const FormatException('document op has no method');
    }
    try {
      return await owner.perform(method, envelope['args']);
    } catch (error) {
      debugPrint('uiEngine: document op $method failed: $error');
      // Fail closed: Kotlin's ReplyGate turns this into a failed write, never
      // a silent no-op.
      rethrow;
    }
  });

  // UI-originated structural writes go to the local owner directly — no
  // `profiles.relay` round trip through Kotlin and back. The old relay arm on
  // the Kotlin side stays: it forwards to the same writer through
  // DartProfileWriter, so both entry points converge on one owner.
  controller.documentRelay = (method, args) async {
    final result = await owner.perform(method, args);
    controller.configurationStore.invalidate();
    return result;
  };

  return owner;
}

/// The subscription runtime this engine installed, if any. Kotlin's
/// `SubscriptionRouter` reaches it through the `io.flrone/ui_subscriptions`
/// channel; UI-originated operations can drive it directly through this
/// handle (no Kotlin round trip).
SubscriptionRuntime? _subscriptionRuntime;

/// The UI-local subscription queue handle: null before
/// [installDocumentOwner] or after [disposeSubscriptionRuntime]. The UI's
/// refresh/create entry points call the local runtime directly when this
/// engine owns the document — the same single-writer path a Kotlin-routed
/// command lands on.
SubscriptionRuntime? get subscriptionRuntime => _subscriptionRuntime;

/// The subscription runtime's own dispose: the queue and its client must not
/// outlive the engine that owns the document. Removes the Kotlin command
/// handler first, so a command arriving during teardown fails loudly instead
/// of racing the dead queue.
Future<void> disposeSubscriptionRuntime() async {
  final runtime = _subscriptionRuntime;
  _subscriptionRuntime = null;
  uiSubscriptionsChannel.setMethodCallHandler(null);
  // Also detach the controller handle: a late UI operation after dispose must
  // fall back to the Kotlin-routed path (or fail), never touch a dead queue.
  for (final detach in _controllerDetachers) {
    detach();
  }
  _controllerDetachers.clear();
  await runtime?.dispose();
}

final _controllerDetachers = <void Function()>[];
