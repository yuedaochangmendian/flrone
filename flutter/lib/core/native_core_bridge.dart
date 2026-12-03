// The UI-side door to the process-scoped native core owner (io.flrone/native_core).
//
// This bridge is deliberately narrow: it only reads typed status/handle facts
// and starts or stops the owner. The config is an opaque, secret-bearing string
// supplied by the caller (an already-built Go configBuild result); it is never
// logged, never echoed in an error, and never stored here. Kotlin owns the
// handle and the snapshot; destroying this engine must not close the core.
//
// No main.dart or BoxController default is changed by this file: adoption is
// opt-in through [NativeCoreBridge].

import 'dart:async';

import 'package:flutter/services.dart';

import 'kernel_service.dart';
import 'platform_value.dart';

/// Typed status of the natively started core, as Kotlin reports it.
class NativeCoreStatus {
  const NativeCoreStatus({
    required this.handle,
    required this.alive,
    required this.running,
    required this.snapshot,
  });

  final int handle;
  final bool alive;
  final bool running;

  /// Aggregate kernel JSON (memory/connections/traffic), or empty if unreadable.
  final String snapshot;

  factory NativeCoreStatus.fromMap(Map<String, dynamic> map) =>
      NativeCoreStatus(
        handle: (map['handle'] as num?)?.toInt() ?? 0,
        alive: map['alive'] == true,
        running: map['running'] == true,
        snapshot: map['snapshot'] is String ? map['snapshot'] as String : '',
      );
}

/// A refused native start. [reason] is the owner's typed reason name; [detail]
/// is native error text (never the config).
class NativeCoreException implements Exception {
  const NativeCoreException(this.code, this.reason, [this.detail = '']);

  final String code;
  final String reason;
  final String detail;

  @override
  String toString() => 'NativeCoreException($code: $reason)';
}

/// The `io.flrone/native_core` method channel.
class NativeCoreBridge {
  NativeCoreBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('io.flrone/native_core');

  final MethodChannel _channel;

  Future<dynamic> _call(String method, [Map<String, dynamic>? args]) =>
      _channel.invokeMethod<dynamic>(method, args);

  /// Starts the process-owned core from an already-built config. Returns the
  /// stable handle Dart may adopt, and whether a start was already running.
  Future<({int handle, bool alreadyRunning})> nativeStart({
    required String coreConfig,
    required String identity,
  }) async {
    if (coreConfig.isEmpty || identity.isEmpty) {
      throw ArgumentError.value(
        coreConfig.isEmpty ? coreConfig : identity,
        'coreConfig/identity',
        'must not be empty',
      );
    }
    final raw = await _call('core.nativeStart', <String, dynamic>{
      'coreConfig': coreConfig,
      'identity': identity,
    });
    final map = asStringKeyedMap(raw, context: 'nativeStart reply');
    final handle = (map['handle'] as num?)?.toInt() ?? 0;
    if (handle <= 0) {
      throw const NativeCoreException('core_start_failed', 'NoHandle');
    }
    return (handle: handle, alreadyRunning: map['alreadyRunning'] == true);
  }

  /// Typed status of the owned core (handle 0 when nothing is running).
  Future<NativeCoreStatus> nativeStatus() async {
    final raw = await _call('core.nativeStatus');
    return NativeCoreStatus.fromMap(
      asStringKeyedMap(raw, context: 'nativeStatus reply'),
    );
  }

  /// The stable handle, or 0 when no core is owned.
  Future<int> nativeHandle() async {
    final raw = await _call('core.nativeHandle');
    final map = asStringKeyedMap(raw, context: 'nativeHandle reply');
    return (map['handle'] as num?)?.toInt() ?? 0;
  }

  /// Which owner currently holds the kernel: `native` or `none` (KB-12).
  /// The runtime is single-engine: the service engine was deleted, so there is
  /// no `service` answer any more. `native` means the process-scoped
  /// `NativeCoreOwner` already owns an adoptable core; `none` means this UI
  /// engine starts one through that same owner.
  Future<String> ownerKind() async {
    final raw = await _call('core.ownerKind');
    return raw is String ? raw : 'none';
  }

  /// Declares that this UI engine drives the kernel through [NativeCoreOwner].
  /// Set before the first native start so the service engine is suppressed.
  Future<bool> setUiMode(bool active) async {
    final raw = await _call('core.uiMode', <String, dynamic>{'active': active});
    final map = asStringKeyedMap(raw, context: 'uiMode reply');
    return map['active'] == true;
  }

  /// Explicit service stop. Calls outside a service stop are a no-op unless a
  /// core is owned; the UI engine must never call this on dispose.
  ///
  /// [handle] names the instance this engine means, as handed out by
  /// [nativeStart] or [nativeHandle] (T7-01/t9). The owner refuses a handle that
  /// is not the core it currently owns, so a *stale* UI stop — one that was
  /// issued before a newer run took over — can no longer close that newer core
  /// or cancel its in-flight start (CORE-02). A 0 (an engine that never saw a
  /// handle) keeps the tokenless "close what is current" answer.
  Future<bool> nativeClose({int handle = 0}) async {
    final raw = await _call(
      'core.nativeClose',
      handle > 0 ? <String, dynamic>{'handle': handle} : null,
    );
    final map = asStringKeyedMap(raw, context: 'nativeClose reply');
    return map['closed'] == true;
  }
}

/// The [KernelService.nativeStart] seam backed by [NativeCoreBridge].
///
/// This is the adapter the W5b2 wiring will hand to a `KernelService`
/// constructor; nothing in `main.dart` or the engines wires it yet. [identity]
/// is the caller's canonical description of the build inputs — the A15
/// fingerprint when the host produced one; [KernelService._startIdentity]
/// derives a stable stand-in from the built config when it did not, so a null
/// identity never reaches the channel.
Future<NativeStartOutcome> Function(String coreConfig, String identity)
nativeStartViaBridge(NativeCoreBridge bridge) {
  return (coreConfig, identity) async {
    if (coreConfig.isEmpty) {
      throw const NativeStartFailure(
        'InvalidArgument',
        'the built config is empty',
      );
    }
    if (identity.isEmpty) {
      throw const NativeStartFailure(
        'InvalidArgument',
        'no identity could be derived for this build',
      );
    }
    try {
      final started = await bridge.nativeStart(
        coreConfig: coreConfig,
        identity: identity,
      );
      return NativeStartOutcome(
        handle: started.handle,
        alreadyRunning: started.alreadyRunning,
      );
    } on NativeCoreException catch (error) {
      // detail is native error text from the owner (never the config).
      throw NativeStartFailure(error.reason, error.detail);
    } on PlatformException catch (error) {
      // The channel's own envelope: code names the failure class, message is
      // the owner's typed reason name, details its native error text (never
      // the config). A transport-level failure (MissingPluginException) keeps
      // its own code so a missing handler is diagnosable.
      throw NativeStartFailure(
        error.message?.isNotEmpty == true ? error.message! : error.code,
        error.details is String ? error.details as String : '',
      );
    }
  };
}
