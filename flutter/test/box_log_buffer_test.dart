import 'package:flrone/box_types.dart' show Json;
import 'package:flrone/data/box_log_buffer.dart';
import 'package:flutter_test/flutter_test.dart';

/// These tests drive the buffer directly: no BoxController, no method channel.
/// The callback counters stand in for the controller's `_dispatch`, so a flush
/// that forgets to notify (or notifies twice) is visible without a widget tree.
void main() {
  String? hostLevel;
  var logsChanged = 0;
  var logcatChanged = 0;
  late BoxLogBuffer buffer;

  BoxLogBuffer build({
    Duration window = const Duration(milliseconds: 10),
    int capacity = 5000,
  }) {
    hostLevel = null;
    logsChanged = 0;
    logcatChanged = 0;
    return BoxLogBuffer(
      hostLogLevel: () => hostLevel,
      onLogsChanged: () => logsChanged++,
      onLogcatChanged: () => logcatChanged++,
      kernelBatchWindow: window,
      capacity: capacity,
    );
  }

  setUp(() {
    buffer = build();
  });

  tearDown(() {
    buffer.dispose();
  });

  Json channelRow(int id) => {
    'id': id,
    'level': 'info',
    'message': 'channel $id',
    'receivedAt': id,
  };

  Json kernelRow(int id) => {
    'id': 0x10000000 + id,
    'level': 'info',
    'message': 'kernel $id',
    'receivedAt': id,
  };

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 40));

  test('channel delta keeps rows at or after firstId and leaves kernel rows at the tail', () {
    buffer.applyLogs({
      'reset': true,
      'firstId': 1,
      'entries': [channelRow(1), channelRow(2), channelRow(3), kernelRow(1)],
    });
    expect(logsChanged, 1);
    expect(buffer.logs.map((e) => e['message']), [
      'channel 1',
      'channel 2',
      'channel 3',
      'kernel 1',
    ]);

    // firstId=3 drops channel 1/2; kernel rows are never considered channel rows,
    // so the high id cannot make the new channel entry look older than the tail.
    buffer.applyLogs({
      'reset': false,
      'firstId': 3,
      'entries': [channelRow(4)],
    });
    expect(buffer.logs.map((e) => e['message']), [
      'channel 3',
      'channel 4',
      'kernel 1',
    ]);
    expect(logsChanged, 2);
  });

  test('channel reset replaces channel rows but preserves kernel rows', () {
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1), kernelRow(1), kernelRow(2)],
    });
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(9)],
    });
    expect(buffer.logs.map((e) => e['message']), [
      'channel 9',
      'kernel 1',
      'kernel 2',
    ]);
  });

  test('logcat delta and reset follow the same id rules', () {
    buffer.applyLogcat({
      'reset': true,
      'entries': [channelRow(1), channelRow(2), channelRow(3)],
    });
    expect(logcatChanged, 1);
    buffer.applyLogcat({
      'reset': false,
      'firstId': 3,
      'entries': [channelRow(4), channelRow(5)],
    });
    expect(buffer.logcat.map((e) => e['id']), [3, 4, 5]);
    expect(logcatChanged, 2);

    buffer.applyLogcat({
      'reset': true,
      'entries': [channelRow(7)],
    });
    expect(buffer.logcat.map((e) => e['id']), [7]);
    expect(logcatChanged, 3);
  });

  test('single kernel lines flush after the window and notify once', () async {
    buffer.onKernelLog({'level': 2, 'message': 'error one'});
    buffer.onKernelLog({'level': 3, 'message': 'warn two'});
    expect(buffer.logs, isEmpty);
    expect(logsChanged, 0);

    await settle();
    expect(buffer.logs.map((e) => e['message']), ['error one', 'warn two']);
    expect(buffer.logs.map((e) => e['level']), ['error', 'warn']);
    expect(logsChanged, 1);
  });

  test('kernel line buffer is capped at capacity', () async {
    buffer.dispose();
    buffer = build(capacity: 4);
    for (var i = 0; i < 10; i++) {
      buffer.onKernelLog({'level': 2, 'message': 'line $i'});
    }
    await settle();
    expect(buffer.logs, hasLength(4));
    expect(buffer.logs.map((e) => e['message']), [
      'line 6',
      'line 7',
      'line 8',
      'line 9',
    ]);
  });

  test('kernel payload reset removes kernel rows but keeps channel rows', () {
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1), kernelRow(1), kernelRow(2)],
    });
    buffer.onKernelLogsPayload('1000\tinfo\tfresh kernel\n', reset: true);
    expect(buffer.logs.map((e) => e['message']), ['channel 1', 'fresh kernel']);
  });

  test('kernel payload append keeps old rows and applies the level floor', () {
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1)],
    });
    hostLevel = 'warn';
    buffer.onKernelLogsPayload(
      '1000\tdebug\tskipped\n1001\terror\tkept\n',
      reset: false,
    );
    expect(buffer.logs.map((e) => e['message']), ['channel 1', 'kept']);
  });

  test('kernel payload uses the channel default floor when no host override exists', () {
    hostLevel = null;
    buffer.applyLogs({
      'reset': true,
      'defaultLogLevel': 'Warn',
      'entries': [
        {'id': 1, 'level': 'info', 'message': 'channel 1'},
      ],
    });
    expect(buffer.defaultLogLevel, 'Warn');
    buffer.onKernelLogsPayload(
      '1002\tinfo\tskipped by default\n1003\terror\tkept by default\n',
      reset: false,
    );
    expect(buffer.logs.map((e) => e['message']), [
      'channel 1',
      'kept by default',
    ]);
  });

  test('clearKernelLogs drops kernel rows, pending lines and timer', () async {
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1), kernelRow(1)],
    });
    buffer.onKernelLog({'level': 2, 'message': 'pending dropped'});
    buffer.clearKernelLogs();
    expect(logsChanged, 2);
    await settle();
    expect(buffer.logs.map((e) => e['message']), ['channel 1']);
    expect(logsChanged, 2, reason: 'the cancelled timer must not flush later');
  });

  test('seq is monotone and shared by both tails', () async {
    buffer.applyLogcat({
      'reset': true,
      'entries': [channelRow(1), channelRow(2)],
    });
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1), channelRow(2)],
    });
    buffer.onKernelLog({'level': 2, 'message': 'pending'});
    await settle();
    buffer.onKernelLogsPayload('1000\terror\tpayload\n', reset: false);

    expect(buffer.logcat.map((e) => (e['seq'] as num).toInt()), [1, 2]);
    expect(buffer.logs.map((e) => (e['seq'] as num).toInt()), [3, 4, 5, 6]);
  });

  test('mutations after dispose are no-ops', () async {
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(1)],
    });
    buffer.dispose();
    buffer.onKernelLog({'level': 2, 'message': 'ignored'});
    buffer.onKernelLogsPayload('1000\terror\tignored\n', reset: true);
    buffer.applyLogs({
      'reset': true,
      'entries': [channelRow(2)],
    });
    buffer.applyLogcat({
      'reset': true,
      'entries': [channelRow(3)],
    });
    buffer.clearKernelLogs();
    await settle();
    expect(buffer.logs.map((e) => e['message']), ['channel 1']);
    expect(buffer.logcat, isEmpty);
    expect(logsChanged, 1);
  });
}
