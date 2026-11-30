import 'dart:async';

import '../box_types.dart' show Json, json, rows;
import '../common/fixed_list.dart' show FixedList;
import '../common/log_level.dart' show logLevelAllowed, logLevelName;
import '../core/log_batch.dart' show logBatchWindow, logRingLimit;

/// The log state that used to live directly on [BoxController]: two bounded
/// tails (the host channel's logs and logcat), the kernel's single-line
/// arrival buffer and its flush timer, and the shared arrival sequence.
///
/// The controller supplies the host's recording floor through [hostLogLevel]
/// and stays the owner of notification policy through the two callbacks; this
/// class owns only the rows and the id-space merge rules.
class BoxLogBuffer {
  BoxLogBuffer({
    required String? Function() hostLogLevel,
    required this.onLogsChanged,
    required this.onLogcatChanged,
    Duration kernelBatchWindow = logBatchWindow,
    int capacity = logRingLimit,
  }) : _hostLogLevel = hostLogLevel,
       _kernelBatchWindow = kernelBatchWindow,
       _capacity = capacity,
       _logs = FixedList<Json>(capacity: capacity),
       _logcat = FixedList<Json>(capacity: capacity);

  final String? Function() _hostLogLevel;
  final void Function() onLogsChanged;
  final void Function() onLogcatChanged;
  final Duration _kernelBatchWindow;
  final int _capacity;

  bool _disposed = false;

  // The three high-frequency feeds. A burst arrives as batches, and each batch
  // used to replace the field with a freshly built list (slice of the old tail
  // plus the new rows); a FixedList appends into one buffer and hands the pages
  // a snapshot whose identity is stable until the next mutation.
  final FixedList<Json> _logs;
  final FixedList<Json> _logcat;

  List<Json> get logs => _logs.list;
  List<Json> get logcat => _logcat.list;

  /// The recording floor reported by the channel's `logs` state, used by the
  /// host's visible-subscription filter when the settings have no override.
  String? defaultLogLevel;

  int _kernelLogId = 0;
  int _nextLogSeq = 1;

  /// Kernel lines arrive one IPC message at a time. Appending to the public
  /// list per line copied the whole 512-row window for every line and handed
  /// the UI a new identity mid-start; this buffer lets one short timer merge a
  /// burst (and its notification) into one list replacement.
  final _pendingKernelLogs = <Json>[];
  Timer? _kernelLogTimer;

  /// Kernel logs arriving through the FFI message port (dual path: only when
  /// the rebuilt core is present). Same entry shape the channel pushes.
  /// The id uses a high offset to stay clear of the channel's id space;
  /// receivedAt is milliseconds since epoch to match the channel wire format.
  static const _kernelLogIdBase = 0x10000000;

  /// True for a line that came through the FFI port rather than the channel. The two
  /// id spaces overlap unless they are told apart, and the delta merge must only ever
  /// compare channel ids with channel ids.
  static bool _isKernelLog(Json entry) =>
      ((entry['id'] as num?)?.toInt() ?? 0) >= _kernelLogIdBase;

  /// A process-local arrival order shared by the kernel and logcat tails.
  /// Their clocks and id spaces differ, so the merged screen cannot recover
  /// the true write order from either field alone.
  void _stampLogSeq(Iterable<Json> entries) {
    for (final entry in entries) {
      entry.putIfAbsent('seq', () => _nextLogSeq++);
    }
  }

  void onKernelLog(Json data) {
    if (_disposed) return;
    final level = logLevelName(data['level']);
    // The recording floor is the logLevel setting, shared by both tails.
    final floor = _hostLogLevel() ?? defaultLogLevel;
    // The FFI port does not go through CoreRuntime.appendCoreLog, so this is
    // the first place the recording level can be applied to that path.
    if (floor != null && !logLevelAllowed(level, floor)) return;
    _pendingKernelLogs.add({
      'id': _kernelLogIdBase + _kernelLogId++,
      // The FFI port carries sing-box's numeric log.Level; normalise it here so the row,
      // its badge and every level filter see the same word the channel path sends.
      'level': level,
      'message': data['message'],
      'receivedAt': DateTime.now().millisecondsSinceEpoch,
      'seq': _nextLogSeq++,
    });
    if (_pendingKernelLogs.length > _capacity) {
      _pendingKernelLogs.removeRange(0, _pendingKernelLogs.length - _capacity);
    }
    _kernelLogTimer ??= Timer(_kernelBatchWindow, _flushKernelLogs);
  }

  /// One encoded batch from the service engine: `receivedAt<tab>level<tab>message` lines.
  ///
  /// The service encodes once and sends one string, so a start's log burst costs one copy
  /// across the isolate boundary instead of a map per line. The decode is a single pass
  /// here; [reset] marks the ring snapshot the service replays when the log screen opens,
  /// which replaces the kernel rows and leaves the Android tail alone.
  void onKernelLogsPayload(String payload, {required bool reset}) {
    if (_disposed) return;
    final floor = _hostLogLevel() ?? defaultLogLevel;
    final rows = <Json>[];
    for (final line in payload.split('\n')) {
      if (line.isEmpty) continue;
      final first = line.indexOf('\t');
      final second = first < 0 ? -1 : line.indexOf('\t', first + 1);
      final at = first < 0 ? 0 : int.tryParse(line.substring(0, first)) ?? 0;
      final level = logLevelName(
        second < 0 ? '' : line.substring(first + 1, second),
      );
      if (floor != null && !logLevelAllowed(level, floor)) continue;
      rows.add({
        'id': _kernelLogIdBase + _kernelLogId++,
        'level': level,
        'message': second < 0 ? line : line.substring(second + 1),
        'receivedAt': at > 0 ? at : DateTime.now().millisecondsSinceEpoch,
        'seq': _nextLogSeq++,
      });
    }
    if (rows.isEmpty && !reset) return;
    // One pass over the existing window, then append into the result: the old shape filtered
    // the list into a temporary and spread both into a third, i.e. ~5 copies of up to 512 rows
    // per event — during a log burst that is the busiest list in the controller.
    final merged = <Json>[];
    for (final entry in logs) {
      if (reset && _isKernelLog(entry)) continue;
      merged.add(entry);
    }
    merged.addAll(rows);
    _logs.replaceAll(merged);
    onLogsChanged();
  }

  /// One batch of the host's own log tail (`core.log`), with the channel/kernel id-space rule.
  void applyLogs(Object? value) {
    if (_disposed) return;
    final logState = json(value);
    final entries = rows(logState['entries']);
    _stampLogSeq(entries);
    // Channel and kernel logs share this list but not an id space: the channel numbers from 1,
    // the kernel from _kernelLogIdBase. Reading "the newest id" off the tail therefore compared
    // the two: after a handover back to the channel every new channel entry looked older than
    // the kernel ids and was dropped, and a channel reset replaced the list wholesale, wiping
    // the kernel's lines. Keep the channel delta relative to the channel entries only and leave
    // the kernel ones in place.
    final channel = <Json>[];
    final kernel = <Json>[];
    for (final entry in logs) {
      if (_isKernelLog(entry)) {
        kernel.add(entry);
      } else {
        channel.add(entry);
      }
    }
    int? idOf(Json entry) => (entry['id'] as num?)?.toInt();
    final next = <Json>[];
    if (logState['reset'] == false) {
      final firstId = (logState['firstId'] as num?)?.toInt();
      if (firstId != null) {
        for (final entry in channel) {
          if ((idOf(entry) ?? -1) >= firstId) next.add(entry);
        }
      }
      final lastId = channel.isEmpty ? -1 : (idOf(channel.last) ?? -1);
      for (final entry in entries) {
        if ((idOf(entry) ?? -1) > lastId) next.add(entry);
      }
    } else {
      next.addAll(entries);
    }
    next.addAll(kernel);
    _logs.replaceAll(next);
    defaultLogLevel = logState['defaultLogLevel'] as String?;
    onLogsChanged();
  }

  /// One batch of the Android logcat ring.
  void applyLogcat(Object? value) {
    if (_disposed) return;
    final logState = json(value);
    final entries = rows(logState['entries']);
    _stampLogSeq(entries);
    if (logState['reset'] == false) {
      final firstId = (logState['firstId'] as num?)?.toInt();
      final window = logcat;
      final retained = firstId == null
          ? <Json>[]
          : window.where(
              (entry) => ((entry['id'] as num?)?.toInt() ?? -1) >= firstId,
            );
      final lastId = window.isEmpty
          ? -1
          : ((window.last['id'] as num?)?.toInt() ?? -1);
      _logcat.replaceAll([
        ...retained,
        ...entries.where(
          (entry) => ((entry['id'] as num?)?.toInt() ?? -1) > lastId,
        ),
      ]);
    } else {
      _logcat.replaceAll(entries);
    }
    onLogcatChanged();
  }

  /// Drops this process's FFI kernel rows and any pending kernel lines.
  ///
  /// A channel `logs` reset owns the channel id space and deliberately keeps the
  /// high-id kernel rows (a channel tail reconnecting must not wipe the FFI
  /// tail). `logs.clear` is different: the host clears the file both tails
  /// represent, so those kernel rows must go too. New lines that arrive after
  /// the clear are not removed.
  void clearKernelLogs() {
    if (_disposed) return;
    _pendingKernelLogs.clear();
    _kernelLogTimer?.cancel();
    _kernelLogTimer = null;
    _logs.replaceAll(logs.where((entry) => !_isKernelLog(entry)).toList());
    onLogsChanged();
  }

  void _flushKernelLogs() {
    _kernelLogTimer = null;
    if (_disposed) {
      _pendingKernelLogs.clear();
      return;
    }
    if (_pendingKernelLogs.isEmpty) return;
    final pending = List<Json>.of(_pendingKernelLogs);
    _pendingKernelLogs.clear();
    // The append-only path: the window's retained tail stays in the buffer and
    // only the rows leaving the front move, instead of a new list per batch.
    _logs.appendAll(pending);
    // The public list is current now; the UI notification keeps its existing
    // coalescing window and background gate.
    onLogsChanged();
  }

  /// Cancels the pending flush and makes every mutating entry point a no-op.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _kernelLogTimer?.cancel();
    _kernelLogTimer = null;
    _pendingKernelLogs.clear();
  }
}
