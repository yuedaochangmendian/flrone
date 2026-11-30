import 'dart:async';
import 'dart:typed_data';

import '../box_types.dart'
    show bulkDecodeBytes, decodeBulkPayload, decodeBulkPayloadIsolated;

/// The encoded bulk-feed pipeline: one serial queue, inline decode below the
/// size threshold and an isolate above it, with malformed frames reported once
/// per type. Split out of [BoxController] as another state slice; the
/// controller supplies the apply switch and the failure sink.
class BulkDecoder {
  BulkDecoder({
    required this.isDisposed,
    required this.apply,
    required this.report,
    Future<Object?> Function(Uint8List bytes)? decode,
    this.inlineLimit = bulkDecodeBytes,
  }) : _decode = decode;

  final bool Function() isDisposed;
  final void Function(String type, Object? value) apply;
  final void Function(Object error) report;
  final Future<Object?> Function(Uint8List bytes)? _decode;
  final int inlineLimit;

  Future<void> _queue = Future<void>.value();

  /// Payload types whose malformed frames were already reported this run, so a persistent
  /// stream problem leaves one line instead of a banner per tick.
  final _failures = <String>{};

  /// Decodes one encoded bulk payload and applies it — inline below [inlineLimit], on a
  /// background isolate above it. From `FlronePlatformBridge.emitBulk`.
  void enqueue(String type, Uint8List bytes) {
    _queue = _queue
        .then((_) async {
          if (isDisposed()) return;
          Object? value;
          try {
            value = _decode != null
                ? await _decode(bytes)
                : bytes.length < inlineLimit
                ? decodeBulkPayload(bytes)
                : await decodeBulkPayloadIsolated(bytes);
          } catch (error) {
            // A frame that does not decode is dropped, not surfaced as a bare "Message corrupted":
            // the next tick sends the whole list again, so one bad frame costs one refresh. The try
            // covers the decode alone, so anything caught here is a malformed payload — a bad type
            // byte (FormatException) or a truncated one (RangeError). The diagnostic keeps the first
            // occurrence (and its size) visible in the log page.
            if (_failures.add(type)) {
              report(
                FormatException(
                  '$type payload dropped (${bytes.length} B): $error',
                ),
              );
            }
            return;
          }
          if (isDisposed() || value == null) return;
          apply(type, value);
        })
        .catchError(report);
  }
}
