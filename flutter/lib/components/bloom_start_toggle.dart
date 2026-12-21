import 'dart:math' as math;
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flrone/ui/shapes/shapes.dart' hide Cubic;

import '../widgets.dart';
import 'shape_badge.dart';

const _bloomSpan = Duration(milliseconds: 500);
const _discDelay = Duration(milliseconds: 40);
const _closeDuration = Duration(milliseconds: 420);
const _stateDuration = Duration(milliseconds: 150);
const _bloomCurve = Cubic(0.3, 1.25, 0.5, 1);

final _bloomDuration = _bloomSpan + _discDelay;

// How far through its own opening a layer that waits [delay] is at [time].
double _layerAt(double time, [Duration delay = Duration.zero]) {
  final elapsed = time * _bloomDuration.inMicroseconds - delay.inMicroseconds;
  return _bloomCurve.transform(
    clampDouble(elapsed / _bloomSpan.inMicroseconds, 0, 1),
  );
}

final _startMorph = Morph(MaterialShapes.circle, MaterialShapes.cookie9Sided);

Path _morphPath(double progress) => _startMorph.toPath(progress: progress);

double _morphTurn(double progress) => progress * 2 * math.pi / 9;

/// The bloom style's start button: a cookie-9 that opens onto a primary disc
/// with a smaller card-coloured disc and a power glyph inside.
///
/// The paint is FlClash's `BloomStartToggle` / `_BloomPainter`
/// (`current_outbound_toggle.dart:259-424`): one controller drives the cookie
/// and, 40 ms behind it, the inner disc, while the glyph colour lerps from the
/// ink to the accent once the disc has grown past it. The interaction is
/// flrone's own [StartToggle] contract — [PressRegion], [ElasticPress],
/// [Tooltip] and [Semantics], the focus ring, and the turn callback — so it is
/// a drop-in alternative to classic on the status card.
class BloomStartToggle extends StatefulWidget {
  const BloomStartToggle({
    super.key,
    required this.size,
    required this.enabled,
    required this.running,
    required this.suspended,
    required this.onTap,
    this.onTurnChanged,
  });

  /// How far the open cookie-9 stands past the button's square, per side.
  static const overhang = (_BloomPainter.cookieSize - 1) / 2;

  /// The cookie's rest extent relative to the button's square.
  static const closedShare = 0.92;

  final VoidCallback onTap;
  final double size;
  final bool enabled;

  /// True from the frame a morph starts until its controller settles: the card
  /// holds back probes, skeletons and the country flag's spin for the turn
  /// (see `_flushRefresh` in status_panel.dart).
  final ValueChanged<bool>? onTurnChanged;

  /// The shape target: the running (cookie/power) form. The card passes the
  /// user's intent — `Started` *or* `Starting` — so the button springs toward
  /// its target on the tap that asked for it instead of waiting for the core.
  final bool running;
  final bool suspended;

  @override
  State<BloomStartToggle> createState() => _BloomStartToggleState();
}

class _BloomStartToggleState extends State<BloomStartToggle>
    with SingleTickerProviderStateMixin {
  static const _glyphShare = 0.26;

  // The disc has grown past the glyph by here, so the glyph takes the color
  // that reads on it.
  static const _glyphOnDisc = 0.6;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.running ? 1 : 0,
  );
  var _hovered = false;
  var _pressed = false;
  var _focused = false;

  /// The M3 state layer, painted inside the shape: the card's decoration
  /// covers the button, so ink on the card's Material would never show.
  double get _overlay => !widget.enabled
      ? 0
      : _focused
      ? 0.1
      : _hovered
      ? 0.08
      : 0;

  @override
  void initState() {
    super.initState();
    _controller.addStatusListener((status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        widget.onTurnChanged?.call(false);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controller
      ..duration = context.motionDuration(_bloomDuration)
      ..reverseDuration = context.motionDuration(_closeDuration);
  }

  @override
  void didUpdateWidget(BloomStartToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running != widget.running) {
      widget.onTurnChanged?.call(true);
      widget.running ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final glass = LiquidGlassScope.of(context);
    final enabled = widget.enabled;
    final size = widget.size;
    final fill = enabled
        ? colorScheme.primary
        : SurfaceLevel.inset.colorOf(colorScheme);
    final ink = enabled ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;
    final card = SurfaceLevel.card.colorOf(colorScheme);
    final glyph = widget.suspended ? AppGlyphs.wifiOff : AppGlyphs.power;
    final tooltip = widget.suspended
        ? context.tr('Remote')
        : widget.running
        ? context.tr('Stop')
        : context.tr('Start');
    return Tooltip(
      message: tooltip,
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: tooltip,
        // Prism's press region keeps its press state to itself, so the glass
        // pane's own press glow follows the pointer from here.
        child: Listener(
          onPointerDown: (_) => setState(() => _pressed = true),
          onPointerUp: (_) => setState(() => _pressed = false),
          onPointerCancel: (_) => setState(() => _pressed = false),
          child: PressRegion(
            onTap: enabled ? widget.onTap : null,
            onHover: (value) => setState(() => _hovered = value),
            onFocusChange: (value) => setState(() => _focused = value),
            child: ElasticPress(
              enabled: enabled,
              child: TweenAnimationBuilder<double>(
                tween: Tween(end: _overlay),
                duration: context.motionDuration(_stateDuration),
                builder: (_, overlay, _) => AnimatedBuilder(
                  animation: _controller,
                  builder: (_, _) {
                    final time = _controller.value;
                    final cookie = _layerAt(time);
                    final disc = _layerAt(time, _discDelay);
                    final cookieColor = Color.alphaBlend(
                      ink.withValues(alpha: overlay),
                      fill,
                    );
                    final button = SizedBox.square(
                      dimension: size,
                      child: Center(
                        child: GlyphIcon(
                          glyph,
                          size: size * _glyphShare,
                          color: Color.lerp(
                            ink,
                            colorScheme.primary,
                            clampDouble(disc / _glyphOnDisc, 0, 1),
                          ),
                          fill: 1,
                        ),
                      ),
                    );
                    return CustomPaint(
                      painter: _BloomPainter(
                        cookie: cookie,
                        disc: disc,
                        color: glass ? null : cookieColor,
                        discColor: card,
                        ring: _focused
                            ? focusRingSide(colorScheme, standsOff: true)
                            : null,
                      ),
                      child: glass
                          ? ClipPath(
                              clipper: _BloomClipper(cookie),
                              child: LiquidGlass(
                                style: LiquidGlassStyle.tinted(
                                  colorScheme,
                                  cookieColor,
                                ),
                                pressed: _pressed,
                                child: button,
                              ),
                            )
                          : button,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BloomPainter extends CustomPainter {
  const _BloomPainter({
    required this.cookie,
    required this.disc,
    required this.color,
    required this.discColor,
    required this.ring,
  });

  static const cookieSize = 1.1;
  static const _discSize = 0.66;

  static const _discShadow = Color(0x29000000);
  static const _discShadowOffset = Offset(0, 2);
  static const _discShadowSigma = 3.0;

  final double cookie;
  final double disc;
  final Color? color;
  final Color discColor;
  final BorderSide? ring;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final path = _morphPath(cookie);
    final extent =
        size.width *
        lerpDouble(BloomStartToggle.closedShare, cookieSize, cookie)!;
    canvas
      ..save()
      ..translate(center.dx, center.dy)
      ..rotate(_morphTurn(cookie))
      ..scale(extent)
      ..translate(-0.5, -0.5);
    if (color case final color?) {
      canvas.drawPath(path, Paint()..color = color);
    }
    if (ring case final ring?) {
      strokeUnitShape(canvas, path, extent, ring);
    }
    canvas.restore();
    if (disc > 0) {
      final radius = size.width * _discSize / 2 * disc;
      canvas
        ..drawCircle(
          center + _discShadowOffset * disc,
          radius,
          Paint()
            ..color = _discShadow
            ..maskFilter = const MaskFilter.blur(
              BlurStyle.normal,
              _discShadowSigma,
            ),
        )
        ..drawCircle(center, radius, Paint()..color = discColor);
    }
  }

  @override
  bool shouldRepaint(_BloomPainter oldDelegate) =>
      oldDelegate.cookie != cookie ||
      oldDelegate.disc != disc ||
      oldDelegate.color != color ||
      oldDelegate.discColor != discColor ||
      oldDelegate.ring != ring;
}

class _BloomClipper extends CustomClipper<Path> {
  const _BloomClipper(this.cookie);

  final double cookie;

  @override
  Path getClip(Size size) {
    final extent =
        size.width *
        lerpDouble(
          BloomStartToggle.closedShare,
          _BloomPainter.cookieSize,
          cookie,
        )!;
    final transform =
        Matrix4.translationValues(size.width / 2, size.height / 2, 0)
          ..rotateZ(_morphTurn(cookie))
          ..scaleByDouble(extent, extent, 1, 1)
          ..translateByDouble(-0.5, -0.5, 0, 1);
    return _morphPath(cookie).transform(transform.storage);
  }

  @override
  bool shouldReclip(_BloomClipper oldClipper) => oldClipper.cookie != cookie;
}
