// FlClash's ProxiesSetting sheet: every display choice in one place.
//
// The exclusive choices are dock-style sliders: a floating track, a lens that
// springs between labels and lifts while pressed, and labels that take the
// primary tint and magnify as the lens arrives. Tap or drag selects an option.
// The behaviour switches are Prism list toggles.

import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// One exclusive choice drawn like the navigation dock's lens: a floating
/// track, a lens that springs between the labels, and content that takes the
/// primary tint and grows while the lens is lifted.
class _DockSlider extends StatefulWidget {
  const _DockSlider({
    required this.options,
    required this.value,
    required this.onChanged,
  });

  final List<String> options;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  State<_DockSlider> createState() => _DockSliderState();
}

class _DockSliderState extends State<_DockSlider>
    with TickerProviderStateMixin {
  static const _inset = 4.0;
  static const _height = 52.0;
  static const _lensGrowth = 5.0;
  static final _travel = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 400),
    bounce: 0.15,
  );

  late final _lens = AnimationController.unbounded(vsync: this)
    ..addListener(() => setState(() {}));
  late final _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  )..addListener(() => setState(() {}));

  bool _dragging = false;

  int get _index {
    final index = widget.options.indexOf(widget.value);
    return index < 0 ? 0 : index;
  }

  double get _last => (widget.options.length - 1).toDouble();

  double get _shown => _lens.value.clamp(0.0, _last);

  double get _lifted => Curves.easeOutCubic.transform(_lift.value);

  @override
  void initState() {
    super.initState();
    _lens.value = _index.toDouble();
  }

  @override
  void didUpdateWidget(_DockSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.value != oldWidget.value) {
      _springTo(_index.toDouble());
    }
  }

  @override
  void dispose() {
    _lens.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _springTo(double target, {double velocity = 0}) {
    _lens.stop();
    _lens.animateWith(SpringSimulation(_travel, _lens.value, target, velocity));
  }

  void _pulseLift() {
    _lift.forward(from: 0).whenComplete(() {
      if (mounted) _lift.reverse();
    });
  }

  void _select(double position, {required int count}) {
    final index = position.round().clamp(0, count - 1);
    _springTo(index.toDouble());
    if (index != _index) widget.onChanged(widget.options[index]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final count = widget.options.length;
    final level = SurfaceLevel.floatingOf(scheme);
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inner = constraints.maxWidth - _inset * 2;
          final segment = inner / count;
          final shown = _shown;
          final lift = _lifted;
          final growth = _lensGrowth * 2 * lift;
          final lensHeight = _height - _inset * 2 + growth;
          final lensTop = (_height - lensHeight) / 2;

          void place(Offset local) {
            final x = (local.dx - _inset).clamp(0.0, inner);
            _lens.value = count <= 1 ? 0 : x / segment;
          }

          void beginDrag() {
            _lens.stop();
            _lift.forward();
            _dragging = true;
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              beginDrag();
              place(details.localPosition);
              _dragging = false;
              _pulseLift();
              _select(_lens.value, count: count);
            },
            onHorizontalDragStart: (_) => beginDrag(),
            onHorizontalDragUpdate: (details) => place(details.localPosition),
            onHorizontalDragEnd: (details) {
              _dragging = false;
              _lift.reverse();
              final velocity =
                  (details.primaryVelocity ?? 0) / (segment * 1000);
              _select(_lens.value + velocity * 0.12, count: count);
            },
            onHorizontalDragCancel: () {
              _dragging = false;
              _lift.reverse();
              _springTo(_index.toDouble());
            },
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: level.colorOf(scheme),
                shape: AppShape.full,
                shadows: dockShadows(scheme),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: _inset + segment * shown - growth / 2,
                    top: lensTop,
                    width: segment + growth,
                    height: lensHeight,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: level.next.colorOf(scheme),
                        shape: AppShape.full,
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (var index = 0; index < count; index++)
                        Expanded(
                          child: Center(
                            child: Builder(
                              builder: (context) {
                                final weight = (1 - (shown - index).abs())
                                    .clamp(0.0, 1.0);
                                return Transform.scale(
                                  scale: 1 + 0.16 * lift * weight,
                                  child: Text(
                                    context.tr(widget.options[index]),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.subheadline
                                        .of(context)
                                        .copyWith(
                                          color: Color.lerp(
                                            scheme.onSurfaceVariant,
                                            scheme.primary,
                                            weight,
                                          ),
                                        ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One exclusive choice: a label and the dock-style slider under it.
class _DockSliderRow extends StatelessWidget {
  const _DockSliderRow({
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final String title;
  final String value;
  final List<String> options;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.listCaptionStyle),
          const SizedBox(height: 8),
          _DockSlider(options: options, value: value, onChanged: onChanged),
        ],
      ),
    );
  }
}

/// Shows the display settings; every tap writes through `box.setPreference` so
/// the page behind re-renders live, which is how FlClash's sheet behaves.
Future<void> showProxiesSetting(BuildContext context) =>
    openForm<void>(context, const ProxiesSettingSheet());

class ProxiesSettingSheet extends ConsumerWidget {
  const ProxiesSettingSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final box = ref.read(boxControllerProvider);
    final prefs = ref.watch(preferencesProvider);
    String read(String key, String fallback) =>
        (prefs[key] ?? fallback).toString();
    void write(String key, String value) => box.setPreference(key, value);

    final list = read('proxyLayout', 'Tabs') == 'List';

    return BoxPage(
      title: 'Proxies settings',
      children: [
        generateSection(
          title: context.tr('Appearance'),
          items: [
            _DockSliderRow(
              title: context.tr('Style'),
              value: read('proxyLayout', 'Tabs'),
              options: const ['Tabs', 'List'],
              onChanged: (value) => write('proxyLayout', value),
            ),
            _DockSliderRow(
              title: context.tr('Sort'),
              value: read('proxySort', 'Default'),
              options: const ['Default', 'Latency', 'Name'],
              onChanged: (value) => write('proxySort', value),
            ),
            _DockSliderRow(
              title: context.tr('Layout'),
              value: read('proxyDensity', 'Standard'),
              options: const ['Tight', 'Standard', 'Loose'],
              onChanged: (value) => write('proxyDensity', value),
            ),
            _DockSliderRow(
              title: context.tr('Size'),
              value: read('proxyCardSize', 'Standard'),
              options: const ['Compact', 'Standard', 'Loose'],
              onChanged: (value) => write('proxyCardSize', value),
            ),
            if (list)
              _DockSliderRow(
                title: context.tr('Icon style'),
                value: read('proxyIconStyle', 'Filled'),
                options: const ['Filled', 'Plain', 'Hidden'],
                onChanged: (value) => write('proxyIconStyle', value),
              ),
          ],
        ),
        generateSection(
          title: context.tr('Behaviour'),
          items: [
            ListItem.toggle(
              title: Text(context.tr('Hide timeout proxies')),
              value: prefs['hideTimeoutProxies'] == true,
              onChanged: (value) =>
                  box.setPreference('hideTimeoutProxies', value),
            ),
            ListItem.toggle(
              title: Text(context.tr('Close connections after switching')),
              value: prefs['closeConnectionsOnSelect'] == true,
              onChanged: (value) =>
                  box.setPreference('closeConnectionsOnSelect', value),
            ),
          ],
        ),
      ],
    );
  }
}
