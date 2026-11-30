import '../box_types.dart' show Json;

/// The speed card's rate window: the latest rates plus the two sparkline
/// histories, sampled at most once per [gap]. Split out of [BoxController] as
/// another state slice; the controller keeps the event dispatch and reads the
/// same public fields through getters.
class TrafficHistory {
  TrafficHistory({this.window = defaultWindow, this.gap = defaultGap});

  /// Bettbox keeps a 30 point window sampled once a second, so the chart spans half a minute.
  static const defaultWindow = 30;
  static const defaultGap = Duration(milliseconds: 700);

  final int window;
  final Duration gap;

  final List<double> upload = [];
  final List<double> download = [];
  Json rates = {};

  /// The revision tracks the append, so the chart's own delta stays one value
  /// per increment.
  int revision = 0;

  DateTime? _lastSample;

  /// Records [value] as the current rates and appends one point when [gap] has
  /// passed since the last one. The channel's tick and the FFI status feed can
  /// both report the same second, and a doubled sample would halve the window's
  /// span, so this is the one gate both paths go through.
  bool sample(Json value, {DateTime? now}) {
    rates = value;
    final at = now ?? DateTime.now();
    if (_lastSample != null && at.difference(_lastSample!) < gap) {
      return false;
    }
    _lastSample = at;
    upload.add((rates['upload'] as num? ?? 0).toDouble());
    download.add((rates['download'] as num? ?? 0).toDouble());
    if (upload.length > window) upload.removeAt(0);
    if (download.length > window) download.removeAt(0);
    revision++;
    return true;
  }

  /// A stop clears the session's window and totals so the next start draws a
  /// curve of its own instead of continuing the one the previous session left.
  void reset() {
    upload.clear();
    download.clear();
    rates = {};
    revision++;
    _lastSample = null;
  }
}
