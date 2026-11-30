// FlClash's ProxiesSetting sheet: every display choice in one place.
//
// The exclusive choices are Prism sliders with one stop per option, and the
// behaviour switches are Prism list rows. This keeps the sheet on the same
// surface/shape/typography language as the rest of the Prism UI instead of the
// FlClash segmented buttons it was ported from.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// One exclusive choice: a label, the current value, and a discrete Prism
/// slider. The write happens on release so a drag does not spam preferences.
class _SliderRow extends StatefulWidget {
  const _SliderRow({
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
  State<_SliderRow> createState() => _SliderRowState();
}

class _SliderRowState extends State<_SliderRow> {
  double? _draft;

  int get _index {
    final index = widget.options.indexOf(widget.value);
    return index < 0 ? 0 : index;
  }

  @override
  Widget build(BuildContext context) {
    final selected = _draft?.round() ?? _index;
    final max = (widget.options.length - 1).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(widget.title, style: context.listCaptionStyle),
              ),
              Text(
                context.tr(widget.options[selected]),
                style: context.listCaptionStyle,
              ),
            ],
          ),
          Slider(
            value: selected.toDouble(),
            min: 0,
            max: max <= 0 ? 1 : max,
            divisions: max <= 0 ? 1 : max.toInt(),
            label: context.tr(widget.options[selected]),
            onChanged: (value) => setState(() => _draft = value),
            onChangeEnd: (value) {
              final option = widget
                  .options[value.round().clamp(0, widget.options.length - 1)];
              setState(() => _draft = null);
              if (option != widget.value) widget.onChanged(option);
            },
          ),
          Row(
            children: [
              for (final option in widget.options)
                Expanded(
                  child: Text(
                    context.tr(option),
                    textAlign: option == widget.options.first
                        ? TextAlign.left
                        : option == widget.options.last
                        ? TextAlign.right
                        : TextAlign.center,
                    style: context.listCaptionStyle,
                  ),
                ),
            ],
          ),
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
            _SliderRow(
              title: context.tr('Style'),
              value: read('proxyLayout', 'Tabs'),
              options: const ['Tabs', 'List'],
              onChanged: (value) => write('proxyLayout', value),
            ),
            _SliderRow(
              title: context.tr('Sort'),
              value: read('proxySort', 'Default'),
              options: const ['Default', 'Latency', 'Name'],
              onChanged: (value) => write('proxySort', value),
            ),
            _SliderRow(
              title: context.tr('Layout'),
              value: read('proxyDensity', 'Standard'),
              options: const ['Tight', 'Standard', 'Loose'],
              onChanged: (value) => write('proxyDensity', value),
            ),
            _SliderRow(
              title: context.tr('Size'),
              value: read('proxyCardSize', 'Standard'),
              options: const ['Compact', 'Standard', 'Loose'],
              onChanged: (value) => write('proxyCardSize', value),
            ),
            if (list)
              _SliderRow(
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
