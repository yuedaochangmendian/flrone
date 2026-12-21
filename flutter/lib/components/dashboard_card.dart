/// The dashboard card skeleton FlClash's status card is built from
/// (`views/dashboard/widgets/card.dart`, `layout.dart`, `style.dart` at
/// v0.9.2), ported to flrone's Prism surface. The status card used to carry
/// its own copy of all three — a hand-written header row, a private shadow
/// list and hard-coded metrics — so a change to one of them had to be made
/// twice and drifted. The other dashboard cards can adopt the same skeleton.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;

import '../ui/shapes/shapes.dart';
import '../widgets.dart';
import 'dashboard_chip.dart';
import 'dashboard_editor.dart' show DashboardShadows;
import 'shape_badge.dart';

// ---------------------------------------------------------------------------------------------
// density
// ---------------------------------------------------------------------------------------------

/// The dashboard's three layouts: [standard] and [compact] are the desktop
/// widths (compact when the window is short or the four-column grid is narrow),
/// [mobile] is a phone. FlClash's `DashboardDensity` (`layout.dart:18-38`).
enum DashboardDensity {
  standard,
  compact,
  mobile;

  bool get isDesktop => this != mobile;

  bool get isCompact => this == compact;

  static DashboardDensity of(Size size) {
    if (size.width < _minDesktopWidth) return mobile;
    final narrowColumns =
        dashboardColumnsOf(size.width) == 4 &&
        size.width < _minStandardFourColumnWidth;
    return narrowColumns || size.height < _minStandardHeight
        ? compact
        : standard;
  }
}

const _minDesktopWidth = 640.0;
const _minFourColumnWidth = 860.0;
const _minStandardFourColumnWidth = 1040.0;
const _minStandardHeight = 824.0;

/// The dashboard grid's column count for a width (`layout.dart`).
int dashboardColumnsOf(double width) => width < _minFourColumnWidth ? 2 : 4;

/// The card corner for a density: 32 dp on desktop, 34 dp on a phone
/// (`style.dart` `DashboardRadii`).
double dashboardCardRadius(DashboardDensity density) =>
    density.isDesktop ? 32 : 34;

/// The card's own inset for a density (`style.dart` `dashboardCardPadding`).
EdgeInsetsGeometry dashboardCardPadding(DashboardDensity density) =>
    density.isDesktop
    ? const EdgeInsetsDirectional.fromSTEB(24, 20, 24, 20)
    : const EdgeInsetsDirectional.fromSTEB(20, 18, 16, 18);

/// Every fixed height on the dashboard grows by [scale] so its text fits.
/// Absent from the tree, the density is [DashboardDensity.mobile] and the
/// scale is 1 (`layout.dart:60-82`).
class DashboardDensityScope extends InheritedWidget {
  const DashboardDensityScope({
    super.key,
    required this.density,
    required this.scale,
    required super.child,
  });

  final DashboardDensity density;
  final double scale;

  static DashboardDensityScope? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DashboardDensityScope>();

  static DashboardDensity of(BuildContext context) =>
      _of(context)?.density ?? DashboardDensity.mobile;

  static double scaleOf(BuildContext context) => _of(context)?.scale ?? 1;

  @override
  bool updateShouldNotify(DashboardDensityScope oldWidget) =>
      density != oldWidget.density || scale != oldWidget.scale;
}

// ---------------------------------------------------------------------------------------------
// text styles
// ---------------------------------------------------------------------------------------------

/// The card text styles FlClash's `DashboardText` defines (`style.dart:146-178`).
/// They resolve against the app's [AppTextStyle] scale, so a card reads the
/// same at every density without a second type ramp.
abstract final class DashboardText {
  static TextStyle cardTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);

  static TextStyle mobileCardTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);

  static TextStyle rowTitle(BuildContext context) =>
      AppTextStyle.subheadline.of(context, emphasized: true);
}

// ---------------------------------------------------------------------------------------------
// style
// ---------------------------------------------------------------------------------------------

/// How the status card's backdrop and start button look: FlClash's
/// `StatusCardStyle` (`enum/enum.dart:476`). Its config default is [bloom]
/// (`models/config.dart:306`), so with no persisted preference the card is
/// drawn in bloom unless a caller passes [classic].
enum StatusCardStyle {
  classic,
  bloom;

  /// The compile-time default for a status card with no [style] given.
  static const defaultValue = bloom;
}

const _cookieMorphDuration = Duration(milliseconds: 450);

/// The classic style's twelve-lobed shape behind the start button, which turns
/// and takes the primary tint as the tunnel starts. FlClash's `CookieBackdrop`
/// (`status_backdrop.dart:18-69`).
class CookieBackdrop extends StatelessWidget {
  const CookieBackdrop({
    super.key,
    required this.running,
    required this.size,
    required this.end,
    required this.top,
  });

  final bool running;
  final double size;
  final double end;
  final double top;

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        PositionedDirectional(
          end: end,
          top: top,
          child: TweenAnimationBuilder<double>(
            tween: Tween(end: running ? 1 : 0),
            duration: context.motionDuration(_cookieMorphDuration),
            curve: Curves.easeOutBack,
            builder: (_, progress, _) => Transform.rotate(
              angle: math.pi / 6 * progress,
              child: Transform.scale(
                scale: 1 + .12 * progress,
                child: ShapeBadge(
                  shape: MaterialShapes.cookie12Sided,
                  color: Color.lerp(
                    SurfaceLevel.block.colorOf(colorScheme),
                    Color.alphaBlend(
                      colorScheme.primary.withValues(alpha: 0.1),
                      SurfaceLevel.card.colorOf(colorScheme),
                    ),
                    progress.clamp(0, 1),
                  )!,
                  size: size,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------
// card
// ---------------------------------------------------------------------------------------------

/// A dashboard card: the surface every dashboard tile sits on. The shadow is
/// painted through the border's interior by [DashboardCardShadowPainter]
/// rather than by `ShapeDecoration`, whose shadows double-darken under an
/// opaque superellipse.
class DashboardCard extends StatelessWidget {
  const DashboardCard({
    super.key,
    this.padding,
    this.onTap,
    this.semanticLabel,
    this.clipBehavior = Clip.none,
    required this.child,
  });

  final EdgeInsetsGeometry? padding;
  final VoidCallback? onTap;
  final String? semanticLabel;

  /// Off by default so a control swelling under an [ElasticPress] can paint
  /// past the card's edge; only a card whose own content bleeds clips.
  final Clip clipBehavior;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final density = DashboardDensityScope.of(context);
    final shape = AppShape.all(dashboardCardRadius(density));
    final content = Padding(
      padding: padding ?? dashboardCardPadding(density),
      child: child,
    );
    return Semantics(
      container: true,
      label: semanticLabel,
      child: CustomPaint(
        painter: DashboardCardShadowPainter(
          shape: shape,
          shadows: DashboardShadows.e1(context),
          textDirection: Directionality.of(context),
        ),
        child: Container(
          clipBehavior: clipBehavior,
          decoration: ShapeDecoration(
            color: SurfaceLevel.card.colorOf(context.colorScheme),
            shape: shape,
          ),
          child: onTap == null
              ? content
              : FocusRing(
                  shape: shape,
                  child: PressRegion(
                    onTap: onTap,
                    shape: shape,
                    child: content,
                  ),
                ),
        ),
      ),
    );
  }
}

/// Paints [shadows] through [shape]'s interior and leaves the centre to the
/// card's own fill. `ShapeDecoration` would draw them under an opaque
/// superellipse and darken the rim twice; FlClash's `_CardShadowPainter` does
/// the same and this is its port.
class DashboardCardShadowPainter extends CustomPainter {
  const DashboardCardShadowPainter({
    required this.shape,
    required this.shadows,
    required this.textDirection,
  });

  final RoundedSuperellipseBorder shape;
  final List<BoxShadow> shadows;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    for (final shadow in shadows) {
      shape.paintInterior(
        canvas,
        rect.shift(shadow.offset).inflate(shadow.spreadRadius),
        shadow.toPaint(),
        textDirection: textDirection,
      );
    }
  }

  @override
  bool shouldRepaint(DashboardCardShadowPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      !listEquals(oldDelegate.shadows, shadows) ||
      oldDelegate.textDirection != textDirection;
}

/// The card's title row: a glyph, the title, the [leading] widgets right after
/// it (the status card's state chip) and the [trailing] ones pushed to the end.
/// FlClash's `DashboardCardHeader` (`card.dart:183-272`).
class DashboardCardHeader extends StatelessWidget {
  const DashboardCardHeader({
    super.key,
    this.glyph,
    required this.title,
    this.leading = const [],
    this.trailing = const [],
    this.chevron = false,
    this.scalesDown = false,
  });

  static const height = 24.0;
  static const glyphSize = 18.0;

  final Glyph? glyph;
  final String title;

  /// Sits right after the title, before the space that pushes [trailing] out.
  final List<Widget> leading;
  final List<Widget> trailing;
  final bool chevron;

  /// A title and [leading] too wide for the row shrink together, where
  /// otherwise the title alone is cut short.
  final bool scalesDown;

  @override
  Widget build(BuildContext context) {
    final mobile = !DashboardDensityScope.of(context).isDesktop;
    final scale = DashboardDensityScope.scaleOf(context);
    final colorScheme = context.colorScheme;
    final iconColor = colorScheme.onSurfaceVariant;
    final style = mobile
        ? DashboardText.mobileCardTitle(context)
        : DashboardText.cardTitle(context);
    final end = [
      ...trailing,
      if (chevron)
        GlyphIcon(
          AppGlyphs.chevronForward,
          size: 18,
          color: colorScheme.onSurfaceVariant,
        ),
    ];
    final Widget start;
    if (scalesDown) {
      // Together the title and leading widgets shrink to fit rather than the
      // title alone eating the ellipsis (FlClash's `DashboardCardHeader`).
      start = FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerStart,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: 8,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            ...leading,
          ],
        ),
      );
    } else {
      // The title takes what it needs and ellipsizes; the leading widgets may use
      // the rest but never more, and shrink rather than overflow the row. Without
      // the cap a long title plus a chip overflows by a few pixels at large text
      // scales — the status card's own header used to carry this constraint.
      start = LayoutBuilder(
        builder: (context, constraints) => Row(
          spacing: 8,
          children: [
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            if (leading.isNotEmpty)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: math.max(0, constraints.maxWidth - 8),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Row(mainAxisSize: MainAxisSize.min, children: leading),
                ),
              ),
          ],
        ),
      );
    }
    return SizedBox(
      height: (mobile ? 26 : height) * scale,
      child: Row(
        spacing: 8,
        children: [
          if (glyph case final glyph?)
            GlyphIcon(glyph, size: glyphSize, color: iconColor),
          Expanded(
            child: end.isEmpty
                ? start
                : DashboardCappedRow(
                    start: start,
                    end: Row(children: end),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Lays [end] out first at its own width, up to [share] of the row and scaled
/// down past that, so long translations or large text never overflow; [start]
/// takes what is left. FlClash's `DashboardCappedRow` (`card.dart:313-353`).
class DashboardCappedRow extends StatelessWidget {
  const DashboardCappedRow({
    super.key,
    required this.start,
    required this.end,
    this.share = 0.5,
    this.spacing = 8,
  });

  final Widget start;
  final Widget end;
  final double share;
  final double spacing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Row(
      spacing: spacing,
      children: [
        Expanded(child: start),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: math.max(0, constraints.maxWidth - spacing) * share,
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerEnd,
            child: SizedBox(
              height: constraints.hasBoundedHeight
                  ? constraints.maxHeight
                  : null,
              child: end,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Text that scales itself down to fit its box, down to [_minScale]; past that
/// it ellipsizes and carries a tooltip, so an over-long value stays readable
/// instead of shrinking to nothing. FlClash's `DashboardFitText`
/// (`card.dart:275-308`).
class DashboardFitText extends StatelessWidget {
  const DashboardFitText(this.text, {super.key, required this.style});

  static const _minScale = 0.75;

  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = MeasureScope.of(context)
          .computeTextSize(Text(text, style: style))
          .width;
      if (width * _minScale <= constraints.maxWidth) {
        return FittedBox(
          fit: BoxFit.scaleDown,
          alignment: AlignmentDirectional.centerStart,
          child: Text(text, maxLines: 1, style: style),
        );
      }
      return TooltipText(
        text: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
      );
    },
  );
}

/// The status card's fixed geometry per density — FlClash's `_OutboundMetrics`
/// (`status_card.dart`), which the card reads instead of scattering literals.
class StatusCardMetrics {
  const StatusCardMetrics({
    required this.padding,
    required this.gap,
    required this.ipTop,
    required this.cellGap,
    required this.badgeSize,
    required this.ip,
    required this.buttonSize,
    required this.buttonSlot,
    required this.decorationSize,
    required this.decorationEnd,
    required this.decorationTop,
  });

  factory StatusCardMetrics.of(DashboardDensity density) => switch (density) {
    DashboardDensity.standard => StatusCardMetrics(
      padding: dashboardCardPadding(density),
      gap: 16,
      ipTop: 10,
      cellGap: 28,
      badgeSize: 48,
      ip: AppTextStyle.title1,
      buttonSize: 104,
      buttonSlot: 120,
      decorationSize: 290,
      decorationEnd: -64,
      decorationTop: -87,
    ),
    DashboardDensity.compact => StatusCardMetrics(
      padding: dashboardCardPadding(density),
      gap: 16,
      ipTop: 8,
      cellGap: 22,
      badgeSize: 40,
      ip: AppTextStyle.title2,
      buttonSize: 84,
      buttonSlot: 100,
      decorationSize: 250,
      decorationEnd: -64,
      decorationTop: -75,
    ),
    DashboardDensity.mobile => const StatusCardMetrics(
      padding: EdgeInsetsDirectional.fromSTEB(20, 18, 16, 18),
      gap: 10,
      ipTop: 12,
      cellGap: 24,
      badgeSize: 48,
      ip: AppTextStyle.title2,
      buttonSize: 88,
      buttonSlot: 88,
      decorationSize: 240,
      decorationEnd: -60,
      decorationTop: -66,
    ),
  };

  final EdgeInsetsGeometry padding;
  final double gap;
  final double ipTop;
  final double cellGap;
  final double badgeSize;
  final AppTextStyle ip;
  final double buttonSize;
  final double buttonSlot;
  final double decorationSize;
  final double decorationEnd;
  final double decorationTop;

  /// The distance from the card's end edge to the start button's center: the
  /// card's end inset plus half the button slot. FlClash centers the bloom
  /// glow at `button.end + button.slot / 2`; this derives the same point from
  /// the existing metrics.
  double buttonCenterFromEnd(TextDirection textDirection) {
    final resolved = padding.resolve(textDirection);
    final end = textDirection == TextDirection.rtl
        ? resolved.left
        : resolved.right;
    return end + buttonSlot / 2;
  }

  /// The density the status card lays out at: the viewport's, so the metrics
  /// come from one place. The narrow / large-text exception for the cell gap is
  /// the card's own, because it is about that one row's width, not the layout.
  static DashboardDensity densityOf(BuildContext context) =>
      DashboardDensity.of(MediaQuery.sizeOf(context));
}

/// The card's status chip label and tone for a run state — FlClash's
/// `StatusCardHeader` (`status_card.dart:155-180`), minus the suspended state
/// this app has no source for.
({String label, DashboardChipTone tone}) statusChipOf({
  required bool running,
  required String Function(String) translate,
}) => running
    ? (label: translate('Running'), tone: DashboardChipTone.ok)
    : (label: translate('Not running'), tone: DashboardChipTone.idle);

/// `math.max` without importing `dart:math` at every call site.
double maxOf(double a, double b) => math.max(a, b);
