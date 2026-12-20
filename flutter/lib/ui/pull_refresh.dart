import 'dart:math' as math;

import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flrone/ui/context.dart';
import 'package:flrone/ui/loading.dart';

/// Where a pull leaves its indicator, and how far a pull may stretch.
abstract final class PullRefreshMetrics {
  /// The pull, in dp, from which letting go starts a refresh.
  static const threshold = 88.0;

  /// The farthest a pull can show, however far the finger goes.
  static const maxPull = 136.0;

  static const indicatorSize = 64.0;

  /// How far the page stays pushed down while the refresh runs.
  static const dock = indicatorSize + 8;

  static const settle = Duration(milliseconds: 280);
  static const collapse = Duration(milliseconds: 280);
  static const _pop = Duration(milliseconds: 200);
}

/// Pulls a scroll view down from its top edge to refresh what it lists.
///
/// The page shows the page-load indicator in the gap the pull opens, growing
/// with the distance, and holds the gap open while [refreshing] is true; the
/// page stays usable beneath it. Reads the scroll view below through its
/// notifications, so that view must bounce at its top and scroll even when it
/// is short: give it `AlwaysScrollableScrollPhysics(parent:
/// BouncingScrollPhysics())`.
class PullRefresh extends StatefulWidget {
  const PullRefresh({
    super.key,
    required this.onRefresh,
    required this.refreshing,
    this.semanticLabel,
    this.enabled = true,
    required this.child,
  });

  /// Called when a pull is let go past the threshold, or the screen reader
  /// asks, with nothing refreshing. The refresh must show in [refreshing] by
  /// the next frame, or the gap closes as if it had ended.
  final VoidCallback onRefresh;

  /// Whether the refresh is under way, as the page's own state has it. One
  /// begun without a pull opens the gap as a pull would, as iOS's
  /// `beginRefreshing` does, and the indicator leaves once this turns false.
  final bool refreshing;

  /// Names the refresh for a screen reader, as a custom action of the page and
  /// as the indicator's label while it shows.
  final String? semanticLabel;

  /// Whether pulling refreshes. Turned off, the view still sits in the same
  /// place in the tree, so that a page which only sometimes pulls keeps the
  /// scroll position it has when that changes.
  final bool enabled;

  final Widget child;

  @override
  State<PullRefresh> createState() => _PullRefreshState();
}

class _PullRefreshState extends State<PullRefresh>
    with TickerProviderStateMixin {
  late final _hold = AnimationController(
    vsync: this,
    upperBound: PullRefreshMetrics.maxPull,
  );
  late final _pop = AnimationController(
    vsync: this,
    duration: PullRefreshMetrics._pop,
  );
  final _scrolled = ValueNotifier(0);
  late final Listenable _motion = Listenable.merge([_hold, _pop, _scrolled]);

  var _overscroll = 0.0;
  var _lastDrag = 0.0;
  var _dragging = false;
  var _followsPull = false;
  var _crossed = false;

  bool get _holding => _hold.status.isForwardOrCompleted;

  double get _gap => math.max(
    _hold.value,
    _followsPull ? math.min(_overscroll, PullRefreshMetrics.maxPull) : 0,
  );

  double get _shift => _gap == 0 ? 0 : _gap - _overscroll;

  @override
  void initState() {
    super.initState();
    if (widget.enabled && widget.refreshing) {
      _hold.value = PullRefreshMetrics.dock;
    }
  }

  @override
  void didUpdateWidget(PullRefresh oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled && !widget.enabled) {
      _hold.value = 0;
      _followsPull = _dragging = _crossed = false;
    } else if (oldWidget.refreshing && !widget.refreshing) {
      _close();
    } else if (widget.enabled &&
        widget.refreshing &&
        !(oldWidget.enabled && oldWidget.refreshing)) {
      _open();
    }
  }

  @override
  void dispose() {
    _hold.dispose();
    _pop.dispose();
    _scrolled.dispose();
    super.dispose();
  }

  bool _onNotification(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (!widget.enabled ||
        notification.depth != 0 ||
        metrics.axis != Axis.vertical) {
      return false;
    }
    final was = _overscroll;
    _overscroll = math.max(0, metrics.minScrollExtent - metrics.pixels);
    final dragging = switch (notification) {
      ScrollUpdateNotification(:final dragDetails) => dragDetails != null,
      ScrollEndNotification() => false,
      _ => _dragging,
    };
    if (dragging) {
      _drag();
    } else if (_dragging) {
      _release();
    }
    _dragging = dragging;
    if (_overscroll == 0 || notification is ScrollEndNotification) {
      _followsPull = _crossed = false;
    }
    if (_overscroll > 0 || was > 0 || _hold.value > 0) {
      _scrolled.value++;
    }
    return false;
  }

  void _drag() {
    _lastDrag = _overscroll;
    // Joining the gap only where it already reaches keeps the page in place
    // when a finger catches the list mid-bounce above a held gap.
    if (_overscroll > 0 && (_hold.value == 0 || _overscroll <= _hold.value)) {
      _followsPull = true;
    }
    if (_holding || !_followsPull) {
      return;
    }
    final gap = _gap;
    final crossed =
        gap >= PullRefreshMetrics.threshold ||
        (_crossed && gap >= PullRefreshMetrics.threshold * 0.92);
    if (crossed && !_crossed && !context.disableAnimations) {
      _pop.forward(from: 0);
    }
    _crossed = crossed;
  }

  void _release() {
    final held = math.min(_lastDrag, PullRefreshMetrics.maxPull);
    if (_holding || !_followsPull || held < PullRefreshMetrics.threshold) {
      return;
    }
    _followsPull = false;
    _hold.value = held;
    _hold.animateTo(
      PullRefreshMetrics.dock,
      duration: context.motionDuration(PullRefreshMetrics.settle),
      curve: Curves.easeOutCubic,
    );
    _refresh();
  }

  void _open() {
    if (!_holding) {
      _hold.animateTo(
        PullRefreshMetrics.dock,
        duration: context.motionDuration(PullRefreshMetrics.settle),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _refresh() {
    if (widget.refreshing) {
      return;
    }
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted && !widget.refreshing) {
          _close();
        }
      })
      ..ensureVisualUpdate();
    widget.onRefresh();
  }

  void _close() {
    if (_holding) {
      _hold.animateBack(
        0,
        duration: context.motionDuration(PullRefreshMetrics.collapse),
        curve: Curves.easeInCubic,
      );
    }
  }

  Widget _indicator(BuildContext context) {
    final gap = _gap;
    if (gap <= 0) {
      return const SizedBox.shrink();
    }
    const size = PullRefreshMetrics.indicatorSize;
    final still = context.disableAnimations;
    final closing = _hold.status == AnimationStatus.reverse
        ? math.min(1.0, _hold.value / PullRefreshMetrics.dock)
        : 1.0;
    final grown = (gap / PullRefreshMetrics.threshold).clamp(0.0, 1.0);
    final faded = (gap / (PullRefreshMetrics.threshold * 0.4)).clamp(0.0, 1.0);
    final top = context.contentTopPadding - 10 + gap / 2 - size / 2;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.only(top: math.max(0, top)),
        child: Semantics(
          label: widget.semanticLabel,
          liveRegion: true,
          child: Opacity(
            opacity: still ? 1 : faded * closing,
            child: Transform.scale(
              scale: still ? 1 : 1 + 0.14 * math.sin(math.pi * _pop.value),
              child: ActivityPresence(
                animation: AlwaysStoppedAnimation(
                  still ? 1 : Curves.easeOutCubic.transform(grown) * closing,
                ),
                child: const SizedBox.square(
                  dimension: size,
                  child: FittedBox(child: ActivityIndicator.page()),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.enabled ? widget.semanticLabel : null;
    return NotificationListener<ScrollNotification>(
      onNotification: _onNotification,
      child: Semantics(
        customSemanticsActions: label == null
            ? null
            : {CustomSemanticsAction(label: label): _refresh},
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedBuilder(
              animation: _motion,
              child: RepaintBoundary(child: widget.child),
              builder: (_, child) =>
                  Transform.translate(offset: Offset(0, _shift), child: child),
            ),
            IgnorePointer(
              child: AnimatedBuilder(
                animation: _motion,
                builder: (context, _) => _indicator(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
