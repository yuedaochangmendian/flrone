// The host-side record of the config the core last accepted (A15).
//
// Kept apart from the lifecycle driver so the persisted record has one owner:
// fingerprint, read/validate/clear/write are all host calls with the same
// best-effort rule — a failure is a breadcrumb, never a failed start.

import 'kernel_control.dart';
import 'platform_value.dart';

/// Whether a persisted built map carries everything `createInstance` reads (A15).
///
/// A record written by an older build — or one truncated by a crash — must never be handed to
/// the core: the start would fail on a missing key with a config nobody can inspect.
/// `coreConfig` is essential, and the profile ids are what `state.markRunning` reports after the
/// start. `routeId` is deliberately not required: the retired per-route identity is gone, the
/// build reply never includes it, and demanding it disabled the whole A15 reuse path.
bool isCompleteAppliedOptions(Map<String, dynamic> options) {
  final coreConfig = options['coreConfig'];
  return coreConfig is String &&
      coreConfig.isNotEmpty &&
      options['involvedProfileIds'] is List;
}

/// Reads and writes the accepted build record through [KernelHost].
///
/// [note] is the lifecycle log sink (`KernelService.note`): every swallowed
/// host failure leaves one line there instead of failing the caller.
class AppliedConfigRecord {
  AppliedConfigRecord({
    required this.host,
    required this.note,
    this.timeout = const Duration(seconds: 15),
  });

  final KernelHost host;
  final void Function(String) note;
  final Duration timeout;

  /// The stamp of everything the config build reads, from the host: the profile/settings/route
  /// documents' sizes and mtimes plus the selected profile and route. Null when the host cannot
  /// answer (an older bridge, a test host) — which just means "build as before".
  Future<String?> fingerprint() async {
    try {
      final value = await host.call('config.fingerprint').timeout(timeout);
      return value is String && value.isNotEmpty ? value : null;
    } catch (error) {
      note('applied config: no fingerprint: $error');
      return null;
    }
  }

  /// The build recorded under [fingerprint], or null when there is none, it belongs to other
  /// inputs, or it is too incomplete to hand to `createInstance`.
  Future<Map<String, dynamic>?> accepted(String fingerprint) async {
    try {
      final raw = await host.call('config.appliedGet').timeout(timeout);
      if (raw == null) return null;
      final record = asStringKeyedMap(raw, context: 'config.appliedGet');
      if (record['fingerprint'] != fingerprint) return null;
      final options = asStringKeyedMap(
        record['options'],
        context: 'config.appliedOptions',
      );
      if (!isCompleteAppliedOptions(options)) {
        note('applied config: the stored options are incomplete; rebuilding');
        return null;
      }
      note(
        'applied config: the inputs are unchanged; reusing the accepted build',
      );
      return options;
    } catch (error) {
      note('applied config: no record: $error');
      return null;
    }
  }

  /// Clears the persisted record before a new config is pushed (FlClash's rule: a start that
  /// dies half way must not leave a record claiming a config it never applied).
  Future<void> clear() async {
    try {
      await host.call('config.appliedClear').timeout(timeout);
    } catch (error) {
      note('applied config: the record was not cleared: $error');
    }
  }

  /// Writes the record — only ever called after `worker.start()` succeeded.
  Future<void> store(String fingerprint, Map<String, dynamic> options) async {
    try {
      await host
          .call('config.appliedSet', {
            'fingerprint': fingerprint,
            'options': options,
          })
          .timeout(timeout);
    } catch (error) {
      note('applied config: the record was not written: $error');
    }
  }
}
