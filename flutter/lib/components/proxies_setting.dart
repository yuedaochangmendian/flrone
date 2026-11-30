// FlClash's ProxiesSetting sheet: every display choice in one place.
//
// The exclusive choices are dock-style sliders: one continuous pill rides the
// track under the finger, the labels warm toward the on-primary colour as the
// pill arrives, and both a tap and a drag select an option. The behaviour
// switches are Prism list toggles.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// One exclusive choice drawn like the navigation dock's lens: a track, a
/// sliding pill, and labels whose colour and scale follow the pill.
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
    with SingleTickerProviderStateMixin {
  static const _inset = 4.0;
  static const _height = 44.0;
  static const _slide = Duration(milliseconds: 220);

  late final _controller = AnimationController(vsync: this, duration: _slide)
    ..addListener(() => setState(() {}))
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed) {
        _value = _target ?? _value;
        _target = null;
      }
    });

  late double _value;
  double? _target;
  double _from = 0;
  bool _dragging = false;

  int get _index {
    final index = widget.options.indexOf(widget.value);
    return index < 0 ? 0 : index;
  }

  double get _shown => _target == null
      ? _value
      : _from +
            (_target! - _from) *
                Curves.easeOutCubic.transform(_controller.value);

  @override
  void initState() {
    super.initState();
    _value = _index.toDouble();
  }

  @override
  void didUpdateWidget(_DockSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.value != oldWidget.value) {
      _animateTo(_index.toDouble());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _animateTo(double target) {
    _from = _shown;
    _target = target;
    _controller.forward(from: 0);
  }

  void _select(double position, {required int count}) {
    final index = position.round().clamp(0, count - 1);
    _animateTo(index.toDouble());
    if (index != _index) widget.onChanged(widget.options[index]);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = context.colorScheme;
    final count = widget.options.length;
    return SizedBox(
      height: _height,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inner = constraints.maxWidth - _inset * 2;
          final segment = inner / count;
          final shown = _shown.clamp(0.0, (count - 1).toDouble());
          void dragTo(Offset local) {
            final x = (local.dx - _inset).clamp(0.0, inner);
            setState(() => _value = x / segment);
          }

          void beginDrag() {
            _value = _shown;
            _controller.stop();
            _target = null;
            _dragging = true;
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              beginDrag();
              dragTo(details.localPosition);
              _dragging = false;
              _select(_value, count: count);
            },
            onHorizontalDragStart: (_) => beginDrag(),
            onHorizontalDragUpdate: (details) => dragTo(details.localPosition),
            onHorizontalDragEnd: (_) {
              _dragging = false;
              _select(_value, count: count);
            },
            onHorizontalDragCancel: () {
              _dragging = false;
              _animateTo(_index.toDouble());
            },
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: context.raisedSurfaceLevel.colorOf(scheme),
                shape: AppShape.full,
              ),
              child: Stack(
                children: [
                  Positioned(
                    left: _inset + segment * shown,
                    top: _inset,
                    width: segment,
                    height: _height - _inset * 2,
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: scheme.primary,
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
                                  scale: 1 + 0.06 * weight,
                                  child: Text(
                                    context.tr(widget.options[index]),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTextStyle.subheadline
                                        .of(context)
                                        .copyWith(
                                          color: Color.lerp(
                                            scheme.onSurfaceVariant,
                                            scheme.onPrimary,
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

/// One exclusive choice: a label, the current value, and the dock-style slider.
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
          Row(
            children: [
              Expanded(child: Text(title, style: context.listCaptionStyle)),
              Text(context.tr(value), style: context.listCaptionStyle),
            ],
          ),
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
