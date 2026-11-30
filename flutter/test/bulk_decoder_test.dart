import 'dart:typed_data';

import 'package:flrone/data/bulk_decoder.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('payloads decode and apply in arrival order', () async {
    final order = <String>[];
    final decoder = BulkDecoder(
      isDisposed: () => false,
      apply: (type, value) => order.add('$type:$value'),
      report: (_) {},
      decode: (bytes) async {
        final name = String.fromCharCodes(bytes);
        await Future<void>.delayed(Duration.zero);
        return name;
      },
    );

    decoder.enqueue('logs', Uint8List.fromList('a'.codeUnits));
    decoder.enqueue('connections', Uint8List.fromList('b'.codeUnits));
    decoder.enqueue('groups', Uint8List.fromList('c'.codeUnits));
    // Let the serial chain drain.
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(order, ['logs:a', 'connections:b', 'groups:c']);
  });

  test('a malformed frame is reported once per type', () async {
    final reports = <Object>[];
    final decoder = BulkDecoder(
      isDisposed: () => false,
      apply: (_, _) {},
      report: reports.add,
      decode: (_) async => throw const FormatException('bad frame'),
    );

    decoder.enqueue('logs', Uint8List.fromList([1]));
    decoder.enqueue('logs', Uint8List.fromList([2]));
    decoder.enqueue('groups', Uint8List.fromList([3]));
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(reports, hasLength(2));
    expect('${reports.first}', contains('logs payload dropped'));
    expect('${reports.last}', contains('groups payload dropped'));
  });

  test('a null decode result is dropped', () async {
    var applied = 0;
    final decoder = BulkDecoder(
      isDisposed: () => false,
      apply: (_, _) => applied++,
      report: (_) {},
      decode: (_) async => null,
    );
    decoder.enqueue('logs', Uint8List.fromList([1]));
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(applied, 0);
  });

  test('a disposed decoder skips queued work', () async {
    var disposed = false;
    var applied = 0;
    final decoder = BulkDecoder(
      isDisposed: () => disposed,
      apply: (_, _) => applied++,
      report: (_) {},
      decode: (_) async => 'value',
    );
    decoder.enqueue('logs', Uint8List.fromList([1]));
    disposed = true;
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(applied, 0);
  });
}
