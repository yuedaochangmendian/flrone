import 'dart:isolate';

import 'package:flutter/services.dart'
    show ByteData, StandardMessageCodec, Uint8List;

import 'core/platform_value.dart' show normalizePlatformValue;

typedef Json = Map<String, dynamic>;

/// StandardMessageCodec yields `_Map<Object?, Object?>` for native maps, and nested maps keep
/// that shape, so the two boundaries (`call` and the event stream) normalize the whole tree.
/// Everything downstream is already normalized, which is why [json] and [rows] only cast: doing
/// it again here copied the entire startup payload a second time.
Json json(Object? value) {
  if (value is Json) return value;
  // A map from somewhere that did not go through the boundary (a test, a raw channel reply):
  // normalize rather than drop it.
  if (value is Map) {
    final normalized = normalizePlatformValue(value);
    if (normalized is Json) return normalized;
  }
  return <String, dynamic>{};
}

/// Bulk feeds (`logs`, `logcat`, `connections`, `groups`) arrive as one codec payload instead
/// of a map per row — see `FlronePlatformBridge.emitBulk` / `BulkWire`.
///
/// Above this size the decode moves to a background isolate (FlClash's
/// `coreIsolateDecodeBytes`): it is work proportional to the payload, and the UI isolate is
/// where frames are built. The isolate runs in this engine's group, so a pause it provokes is
/// the same group GC any allocation here would risk — the win is that the CPU work is not on
/// the frame thread.
///
/// `groups` is on this list only while the Proxies screen is open (the host sends counts as a
/// plain map otherwise): node rows are ~134 B each, the largest payload the bridge carries, and
/// they are why no further spill exists — above this threshold they already leave the frame
/// thread, and no other UI payload is bigger.
const bulkDecodeBytes = 50 * 1024;

/// The bulk feeds [BoxController] decodes off the channel's map path.
const bulkEventTypes = {'logs', 'logcat', 'connections', 'groups'};

/// Decodes one bulk payload. Top level and primitive-in/out so `Isolate.run` can carry it.
Object? decodeBulkPayload(Uint8List bytes) =>
    const StandardMessageCodec().decodeMessage(ByteData.sublistView(bytes));

/// [decodeBulkPayload] on a background isolate.
///
/// The wrapper is top level on purpose: a closure written inside a method or a test body drags
/// its enclosing scope context along, and `Isolate.run` rejects the message when that context
/// holds anything unsendable (a controller, a Future) — the isolate-offload lesson from the
/// config-build work, now enforced by the shape of this call.
Future<Object?> decodeBulkPayloadIsolated(Uint8List bytes) =>
    Isolate.run(() => decodeBulkPayload(bytes));

/// The rows of a channel list, with the same one-copy rule as [json].
List<Json> rows(Object? value) {
  if (value is! List) return <Json>[];
  final out = <Json>[];
  for (final item in value) {
    if (item is Json) {
      out.add(item);
    } else if (item is Map) {
      final normalized = normalizePlatformValue(item);
      if (normalized is Json) out.add(normalized);
    }
  }
  return out;
}

enum BoxAspect {
  state,
  appearance,
  traffic,
  memory,
  connections,
  logs,
  logcat,
  testSession,
  ruleSetsStatus,
}

enum BoxData { memory, logs, logcat, testSession }
