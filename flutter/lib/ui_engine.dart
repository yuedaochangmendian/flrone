// The single-engine composition (phase 2 of the engine split).
//
// The UI engine now owns everything itself: the FFI kernel driver
// ([KernelService] over the in-process worker) and the single writer of
// `documents/profiles.json` ([ProfileDocumentOwner]). There is no second
// Flutter engine: `ServiceEngineManager`/`serviceMain` remain in the tree as a
// dormant fallback, but nothing in this composition touches them.
//
// Responsibilities, all installed once from `main.dart` before `runApp`:
//
//   * `io.flrone/profiles_doc` — Kotlin's write bridge (DartProfileWriter)
//     delivers its envelope here; the owner runs the document op and replies.
//     Kotlin elects this engine as the primary owner (`attachUi`).
//   * The kernel attach: `KernelService(this)` is BoxController's default
//     `kernelControl`, so nothing extra is wired for it. Its host calls
//     (`document.path`, `data.refresh`, `sort.reposition`, ...) are the same
//     `io.flrone/box` bridge methods FlronePlatformBridge already serves.
//   * The controller's `documentRelay` routes structural writes to the local
//     owner instead of the cross-engine `profiles.relay` hop.
//
// Failure contract: an initialization failure is never silent — the kernel
// attach error is reported through the controller's error banner and the
// document handler answers the failure to Kotlin (fail closed).

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';

import 'box.dart';
import 'core/action.dart';
import 'core/kernel_service.dart';
import 'core/platform_value.dart';
import 'data/legacy_xray_migration.dart' show LegacyXrayMigrationReply;
import 'data/profile_document_owner.dart';

/// The channel Kotlin's [DartProfileWriter] writes through. The name must stay
/// identical to the constant in `DartProfileWriter.kt`.
const profilesDocChannel = MethodChannel('io.flrone/profiles_doc');

/// Installs the single-engine wiring on [controller].
///
/// Returns the document owner so tests (and future phases) can drive or
/// detach it explicitly.
ProfileDocumentOwner installSingleEngine(BoxController controller) {
  final service = controller.kernel is KernelService
      ? controller.kernel as KernelService
      : null;
  final owner = ProfileDocumentOwner(
    // The host fact the store path comes from: the same `document.path`
    // answer ServiceBridge serves for the (retired) service engine. The UI
    // engine has no document directory of its own either.
    () async {
      final reply = await controller.call('document.path');
      return reply is Map
          ? Map<String, dynamic>.from(reply)
          : <String, dynamic>{};
    },
    // A lazy scan before the driver attaches fails fast (no marker); the
    // owner retries it once initialize() completes.
    migrateLegacyXrayRow: service == null
        ? null
        : (type, json) async {
            if (!service.driverReady) {
              throw StateError('the kernel action bus is not attached yet');
            }
            final reply = await service.invoke<Object?>(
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
  // `profiles.relay` round trip through Kotlin and (no longer) back.
  controller.documentRelay = (method, args) async {
    final result = await owner.perform(method, args);
    controller.configurationStore.invalidate();
    return result;
  };

  // Initialize the FFI driver now; a failure is reported, not swallowed.
  unawaited(() async {
    try {
      await service?.initialize();
    } catch (error) {
      debugPrint('uiEngine: kernel driver failed to attach: $error');
      controller.report(error);
    }
  }());

  return owner;
}
