import 'ip_probe.dart';
import 'ip_quality.dart';

// FlClash providers/ip_quality.dart: successful records live for three days;
// failures stay in memory for five minutes and manual retry bypasses them.
class IpQualityCache {
  IpQualityCache({
    required this.read,
    required this.write,
    DateTime Function()? now,
    this.onCacheError,
  }) : now = now ?? DateTime.now;
  static const maxAge = Duration(days: 3);
  static const failureCooldown = Duration(minutes: 5);
  final Future<Object?> Function(String ip) read;
  final Future<void> Function(String ip, Map<String, Object?> record) write;
  final DateTime Function() now;
  final void Function(Object)? onCacheError;
  final _records = <String, IpQualityRecord>{};
  final _failures =
      <String, ({DateTime checkedAt, IpQualityLookupException error})>{};
  final _pending =
      <
        String,
        ({IpProbeTransport transport, Future<IpQualityRecord> result})
      >{};

  /// Last request issued per ip. A refresh deliberately does not join an in-flight lookup
  /// (see [lookup]), so two lookups for one ip can be in flight together and finish out of
  /// order. Without this, the older one — started before the refresh, carrying the value the
  /// refresh exists to replace — could land last and be served as fresh for three days.
  final _serial = <String, int>{};

  bool _fresh(IpQualityRecord record, String ip) {
    final age = now().difference(record.checkedAt);
    return record.quality.ip == ip && !age.isNegative && age < maxAge;
  }

  Future<IpQualityRecord> lookup(
    IpProbeTransport transport,
    String ip, {
    bool refresh = false,
    void Function(IpQuality quality)? onAnswer,
  }) async {
    if (transport.cancelled) throw const IpProbeCancelled();
    _records.removeWhere((key, record) => !_fresh(record, key));
    _failures.removeWhere((_, failure) {
      final age = now().difference(failure.checkedAt);
      return age.isNegative || age >= failureCooldown;
    });
    if (refresh) {
      _records.remove(ip);
      _failures.remove(ip);
    }
    if (!refresh) {
      final memory = _records[ip];
      if (memory != null) return memory;
      final failure = _failures[ip];
      if (failure != null) throw failure.error;
      Object? raw;
      try {
        raw = await read(ip);
      } catch (error) {
        onCacheError?.call(error);
      }
      if (transport.cancelled) throw const IpProbeCancelled();
      try {
        if (raw is Map) {
          final record = IpQualityRecord.fromJson(
            Map<String, dynamic>.from(raw),
          );
          if (_fresh(record, ip)) {
            _records[ip] = record;
            return record;
          }
        }
      } catch (error) {
        onCacheError?.call(error);
      }
    }
    if (transport.cancelled) throw const IpProbeCancelled();
    final pending = _pending[ip];
    // A refresh must not ride an in-flight request: that request was started before the
    // caller asked for a fresh answer and would hand back the value being replaced. Only
    // a non-refresh lookup joins the pending one.
    if (!refresh && pending != null && !pending.transport.cancelled) {
      final record = await pending.result;
      if (transport.cancelled) throw const IpProbeCancelled();
      return record;
    }
    final result = _lookup(
      transport,
      ip,
      onAnswer,
      _serial[ip] = (_serial[ip] ?? 0) + 1,
    );
    _pending[ip] = (transport: transport, result: result);
    try {
      return await result;
    } finally {
      if (identical(_pending[ip]?.result, result)) _pending.remove(ip);
    }
  }

  Future<IpQualityRecord> _lookup(
    IpProbeTransport transport,
    String ip,
    void Function(IpQuality quality)? onAnswer,
    int serial,
  ) async {
    try {
      final quality = await lookupIpQuality(transport, ip, onAnswer: onAnswer);
      if (transport.cancelled) throw const IpProbeCancelled();
      final record = IpQualityRecord(quality, now());
      // Only the newest request for this ip may publish — in memory, and on the
      // disk copy the next process reads as fresh for three days. A superseded one
      // still answers its own caller, it just does not overwrite the cache entry
      // the refresh just replaced (or resurrect it there by landing last).
      if (_serial[ip] == serial) {
        _records[ip] = record;
        _failures.remove(ip);
        try {
          await write(ip, record.toJson());
        } catch (error) {
          onCacheError?.call(error);
        }
      }
      return record;
    } on IpQualityLookupException catch (error) {
      if (!transport.cancelled && _serial[ip] == serial) {
        _failures[ip] = (checkedAt: now(), error: error);
      }
      rethrow;
    } finally {
      await transport.close();
    }
  }
}
