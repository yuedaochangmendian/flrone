import '../box_types.dart' show Json;

/// The speed card's rate window: the latest rates plus the two sparkline
/// histories, sampled at most once per [gap]. Split out of [BoxController] as
/// another state slice; the controller keeps the event dispatch and reads the
/// same public fields through getters.
class TrafficHistory {
  TrafficHistory({
    this.window = defaultWindow,
    this.gap = defaultGap,
    this.lowRamGap = defaultLowRamGap,
  });

  /// Bettbox keeps a 30 point window sampled once a second, so the chart spans half a minute.
  static const defaultWindow = 30;
  static const defaultGap = Duration(milliseconds: 700);

  /// The low-memory cadence: one point every two seconds instead of roughly
  /// one a second. The chart is decoration and both appends and their
  /// blur/bezier repaint are per-point work, while the day/hour totals come
  /// from the cumulative dashboard counters (the traffic ledger), so a slower
  /// window loses no traffic count. `ready.lowRam` (Android's own
  /// `isLowRamDevice`) picks this gap.
  static const defaultLowRamGap = Duration(seconds: 2);

  final int window;
  final Duration gap;
  final Duration lowRamGap;

  /// Whether the host reported a low-RAM device; widens the sample gap.
  bool lowRam = false;

  /// The effective minimum spacing between appended points.
  Duration get sampleGap => lowRam ? lowRamGap : gap;

  final List<double> upload = [];
  final List<double> download = [];
  Json rates = {};

  /// The revision tracks the append, so the chart's own delta stays one value
  /// per increment.
  int revision = 0;

  DateTime? _lastSample;

  void setLowRam(bool value) => lowRam = value;

  /// Records [value] as the current rates and appends one point when the
  /// effective [sampleGap] has passed since the last one. The channel's tick
  /// and the FFI status feed can both report the same second, and a doubled
  /// sample would halve the window's span, so this is the one gate both paths
  /// go through.
  ///
  /// [append] false keeps the live rate (so the first frame after the UI
  /// becomes visible is not stale) without growing the window: a hidden app has
  /// no frame to draw, and the next visible tick fills the window again.
  bool sample(Json value, {DateTime? now, bool append = true}) {
    rates = value;
    if (!append) return false;
    final at = now ?? DateTime.now();
    if (_lastSample != null && at.difference(_lastSample!) < sampleGap) {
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
