import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../box.dart';
import 'ip_probe.dart';

/// The native session uses the device network while stopped and sing-box while
/// running, sharing cancellation between IP and quality requests.
class RoutedIpProbe implements IpProbeTransport {
  RoutedIpProbe(this.box)
    : id = '${DateTime.now().microsecondsSinceEpoch}:${_serial++}';
  static int _serial = 0;
  final BoxController box;
  final String id;
  bool _cancelled = false, _closed = false;
  Future<void>? _opening;
  Future<void>? _closing;
  @override
  bool get cancelled => _cancelled;

  Future<void> open() async {
    if (cancelled || _closed) throw const IpProbeCancelled();
    try {
      await (_opening ??= _open());
    } catch (error) {
      // A transient open failure must not be cached forever; allow retry.
      _opening = null;
      rethrow;
    }
    if (cancelled || _closed) throw const IpProbeCancelled();
  }

  Future<void> _open() async {
    await box.dashboardProbeOpen(id);
  }

  Future<Json> egress({bool force = false}) async {
    if (cancelled || _closed) throw const IpProbeCancelled();
    final result = json(await box.dashboardEgress(id, force: force));
    if (cancelled || _closed) throw const IpProbeCancelled();
    return result;
  }

  @override
  Future<IpProbeResponse> get(String url, Duration timeout) async {
    if (cancelled || _closed) throw const IpProbeCancelled();
    // Share one native session across the parallel quality sources.
    await open();
    if (cancelled || _closed) throw const IpProbeCancelled();
    try {
      final result = json(
        await box.dashboardProbeGet(id, url, timeout.inMilliseconds),
      );
      if (cancelled || _closed) throw const IpProbeCancelled();
      return IpProbeResponse(
        status: (result['status'] as num?)?.toInt() ?? 503,
        body: result['body'] as String? ?? '',
      );
    } on PlatformException {
      // Timeouts surface through the Dart-side .timeout() in ip_quality.dart; the
      // bridge reports failures as code "failed" and cancellations as "cancelled".
      if (cancelled || _closed) throw const IpProbeCancelled();
      rethrow;
    }
  }

  void cancel() {
    _cancelled = true;
    unawaited(close());
  }

  @override
  Future<void> close() {
    _closed = true;
    return _closing ??= _close();
  }

  Future<void> _close() async {
    // A delayed open must finish before close, or it could leave a session behind.
    try {
      await _opening;
    } catch (_) {
      /* The opener reports its own failure. */
    }
    try {
      await box.dashboardProbeClose(id);
    } catch (error) {
      debugPrint('Unable to close IP probe: ${BoxController.describe(error)}');
    }
  }
}
