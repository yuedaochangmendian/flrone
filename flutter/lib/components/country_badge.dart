// The status card's country badge: a round flag that turns like a globe when
// the exit country changes.
//
// FlClash's `_CountryBadge` (`current_outbound_exit.dart:279-608`), ported. The
// flag is `circle_flags`' round SVG; a change of country runs the globe shader
// between the two flag textures instead of swapping them.

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:vector_graphics/vector_graphics_compat.dart'
    show RenderingStrategy;

import '../widgets.dart';
import 'dashboard_editor.dart' show DashboardShadows;
import 'exit_flag_globe.dart';

// vector_graphics drops a mask's alpha, which leaves the round flag's rim
// jagged; every `circle_flags` SVG carries the same mask, so it is rewritten
// into an equivalent clip path.
const _flagMask =
    '<mask id="a"><circle cx="256" cy="256" r="256" fill="#fff"/></mask>'
    '<g mask="url(#a)">';
const _flagClip =
    '<clipPath id="a"><circle cx="256" cy="256" r="256"/></clipPath>'
    '<g clip-path="url(#a)">';

sealed class ExitFlag {
  const ExitFlag();
}

/// Nothing to show yet: the lookup has not answered.
class AwaitedFlag extends ExitFlag {
  const AwaitedFlag();
}

class CountryFlag extends ExitFlag {
  CountryFlag(String code) : code = code.toLowerCase();

  final String code;
}

/// A country the host named in something other than an ISO code, which no flag
/// stands for. The badge shows the text instead.
class NamedFlag extends ExitFlag {
  const NamedFlag(this.name);

  final String name;
}

class UnknownFlag extends ExitFlag {
  const UnknownFlag();
}

/// The flag a country answer asks for: a round flag for an ISO code, the text
/// for anything else, and the placeholder while there is no answer at all.
ExitFlag exitFlagOf(String? country) {
  final code = country?.trim() ?? '';
  if (code.isEmpty) return const UnknownFlag();
  // Two letters, both of them letters: an ISO 3166-1 alpha-2 code.
  final upper = code.toUpperCase();
  final isIso =
      upper.length == 2 &&
      upper.codeUnits.every((unit) => unit >= 0x41 && unit <= 0x5A);
  return isIso ? CountryFlag(upper) : NamedFlag(upper);
}

sealed class _Change {
  const _Change(this.to);

  final String to;
}

class _Drawing extends _Change {
  const _Drawing(super.to);
}

class _Preparing extends _Change {
  const _Preparing(super.to, this.globe);

  final Future<FlagGlobe?> globe;
}

class _Turning extends _Change {
  const _Turning(super.to, this.globe);

  final FlagGlobe globe;
}

class CountryBadge extends StatefulWidget {
  const CountryBadge({
    super.key,
    required this.flag,
    this.size = 48,
    required this.active,
    required this.checking,
    this.onRefresh,
  });

  final ExitFlag flag;
  final double size;
  final bool active, checking;
  final VoidCallback? onRefresh;
  @override
  State<CountryBadge> createState() => _CountryBadgeState();
}

class _CountryBadgeState extends State<CountryBadge>
    with SingleTickerProviderStateMixin {
  // Above zero, or the incoming flag is not painted and so not rasterized.
  static const _primed = AlwaysStoppedAnimation(1 / 255);

  var _hovered = false;
  var _focused = false;
  late final AnimationController _swap =
      AnimationController(vsync: this, duration: GlobeMotion.duration)
        ..addStatusListener((status) {
          if (status.isCompleted) {
            setState(_land);
          }
        });
  String? _shown;
  _Change? _change;
  var _drawn = false;

  @override
  void initState() {
    super.initState();
    if (widget.flag case CountryFlag(:final code)) {
      _shown = code;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.disableAnimations && _change is _Turning) {
      _land();
    }
  }

  @override
  void didUpdateWidget(CountryBadge oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A turn under way runs out first, or its half turned flag would jump.
    switch (widget.flag) {
      case AwaitedFlag():
        if (_change is! _Turning) {
          _change = null;
        }
      case UnknownFlag():
      case NamedFlag():
        _swap.reset();
        _dropChange();
        _shown = null;
        _drawn = false;
      case CountryFlag(:final code):
        if (_change is! _Turning) {
          _take(code);
        }
    }
  }

  void _take(String code) {
    if (code == _shown) {
      _change = null;
    } else if (_shown == null || !_drawn) {
      _shown = code;
      _change = null;
      _drawn = false;
    } else if (code != _change?.to) {
      _change = _Drawing(code);
    }
  }

  void _dropChange() {
    if (_change case _Turning(:final globe)) {
      globe.dispose();
    }
    _change = null;
  }

  void _land() {
    _shown = _change?.to;
    _dropChange();
    _swap.reset();
    if (widget.flag case CountryFlag(:final code)) {
      _take(code);
    }
  }

  @override
  void dispose() {
    _dropChange();
    _swap.dispose();
    super.dispose();
  }

  void _onReady(String code) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (code == _shown) {
        _drawn = true;
      } else if (_change case _Drawing(:final to) when to == code) {
        if (context.disableAnimations) {
          setState(_land);
        } else {
          unawaited(_turnTo(code));
        }
      }
    });
  }

  Future<void> _turnTo(String code) async {
    final preparing = _Preparing(
      code,
      FlagGlobe.load(
        bundle: DefaultAssetBundle.of(context),
        from: _shown!,
        to: code,
        pixels: (widget.size * MediaQuery.devicePixelRatioOf(context) * 2)
            .ceil(),
      ),
    );
    _change = preparing;
    final globe = await preparing.globe;
    if (!mounted || !identical(_change, preparing)) {
      globe?.dispose();
      return;
    }
    if (globe == null || context.disableAnimations) {
      globe?.dispose();
      setState(_land);
      return;
    }
    final turning = _Turning(code, globe);
    setState(() => _change = turning);
    // One still frame first: it compiles the pipeline and uploads the flags.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_change, turning)) {
        _swap.forward(from: 0);
      }
    });
  }

  Widget _buildFlag(String code, Widget fallback) {
    final incoming = code == _change?.to;
    final opacity = _change is _Turning
        ? kAlwaysDismissedAnimation
        : incoming
        ? _primed
        : kAlwaysCompleteAnimation;
    return ExcludeSemantics(
      key: ValueKey(code),
      excluding: incoming,
      child: FadeTransition(
        opacity: opacity,
        alwaysIncludeSemantics: !incoming,
        child: _CircleFlag(
          code: code,
          size: widget.size,
          fallback: fallback,
          placeholder: !incoming,
          onReady: () => _onReady(code),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = context.colorScheme;
    final foreground = widget.active
        ? colorScheme.onSurface
        : colorScheme.onSurfaceVariant;
    final enabled = widget.onRefresh != null;
    final size = widget.size;
    final flag = widget.flag;
    final skeleton = flag is AwaitedFlag && (_shown == null || !_drawn);
    final tooltip = context.tr('Retry');
    final unknown = _UnknownCountry(size: size, color: foreground);
    // ActivityIndicator's 4 wide ring fills 20/24 of it; the 2 clears the flag.
    final ringSize = (size / 2 + 2 + 4) * 2 * 24 / 20;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: enabled,
        label: tooltip,
        child: PressRegion(
          onTap: widget.onRefresh,
          onHover: (value) => setState(() => _hovered = value),
          onFocusChange: (value) => setState(() => _focused = value),
          child: ElasticPress(
            enabled: enabled,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: ShapeDecoration(
                color: foreground.withValues(
                  alpha: enabled && _hovered ? 0.08 : 0,
                ),
                shape: AppShape.circle.copyWith(
                  side: _focused ? focusRingSide(colorScheme) : BorderSide.none,
                ),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (flag is UnknownFlag)
                    _MarkShadow(child: unknown)
                  else if (flag case NamedFlag(:final name))
                    _MarkShadow(
                      child: _NamedCountry(
                        size: size,
                        name: name,
                        color: foreground,
                      ),
                    )
                  else if (skeleton)
                    SkeletonPill(width: size, height: size)
                  else
                    SizedBox.square(
                      dimension: size,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          if (_change?.to case final code?)
                            _buildFlag(code, unknown),
                          if (_shown case final code?)
                            _buildFlag(code, unknown),
                          if (_change case _Turning(:final globe))
                            Positioned.fill(
                              key: const ValueKey(FlagGlobe),
                              child: RepaintBoundary(
                                child: CustomPaint(
                                  painter: FlagGlobePainter(
                                    globe: globe,
                                    progress: _swap,
                                    shadows: DashboardShadows.mark(context),
                                    devicePixelRatio:
                                        MediaQuery.devicePixelRatioOf(context),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  Positioned.fill(
                    child: OverflowBox(
                      maxWidth: ringSize,
                      maxHeight: ringSize,
                      child: FadeBox(
                        // The indicator's ticker repeats whether or not
                        // animations are on, so a reduced-motion surface would
                        // never come to rest; there the badge simply holds.
                        child:
                            widget.checking &&
                                !skeleton &&
                                !context.disableAnimations
                            ? ActivityIndicator(size: ringSize)
                            : const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CircleFlag extends StatelessWidget {
  const _CircleFlag({
    required this.code,
    required this.size,
    required this.fallback,
    required this.placeholder,
    required this.onReady,
  });

  final String code;
  final double size;
  final Widget fallback;
  final bool placeholder;
  final VoidCallback onReady;

  @override
  Widget build(BuildContext context) {
    // Only the package's assets are used: its widget cannot rasterize, so the
    // SVG mask would cost two offscreen layers on every frame.
    return SvgPicture(
      _CircleFlagLoader(code),
      width: size,
      height: size,
      renderingStrategy: RenderingStrategy.raster,
      semanticsLabel: code.toUpperCase(),
      placeholderBuilder: (_) => placeholder
          ? SkeletonPill(width: size, height: size)
          : SizedBox.square(dimension: size),
      imageBuilder: (_, flag) {
        onReady();
        return _MarkShadow(child: flag);
      },
      errorBuilder: (_, _, _) {
        onReady();
        return _MarkShadow(child: fallback);
      },
    );
  }
}

class _MarkShadow extends StatelessWidget {
  const _MarkShadow({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: AppShape.circle,
        shadows: DashboardShadows.mark(context),
      ),
      child: child,
    );
  }
}

// vector_graphics drops a mask's alpha, which leaves the round flag's rim
// jagged.
class _CircleFlagLoader extends SvgAssetLoader {
  const _CircleFlagLoader(String code)
    : super('assets/svg/$code.svg', packageName: 'circle_flags');

  @override
  String provideSvg(ByteData? message) =>
      super.provideSvg(message).replaceFirst(_flagMask, _flagClip);
}

class _UnknownCountry extends StatelessWidget {
  const _UnknownCountry({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.inset.colorOf(context.colorScheme),
        shape: AppShape.circle,
      ),
      child: SizedBox.square(
        dimension: size,
        child: Center(
          child: GlyphIcon(AppGlyphs.proxies, size: size * 0.42, color: color),
        ),
      ),
    );
  }
}

/// A country the host named in full, which no flag stands for: the text in the
/// round badge the flag would have had.
class _NamedCountry extends StatelessWidget {
  const _NamedCountry({
    required this.size,
    required this.name,
    required this.color,
  });

  final double size;
  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: SurfaceLevel.inset.colorOf(context.colorScheme),
        shape: AppShape.circle,
      ),
      child: SizedBox.square(
        dimension: size,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                name,
                key: const Key('country-badge-name'),
                maxLines: 1,
                style: AppTextStyle.footnote
                    .of(context, emphasized: true)
                    .copyWith(color: color),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
