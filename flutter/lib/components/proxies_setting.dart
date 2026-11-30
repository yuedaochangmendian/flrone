// FlClash's ProxiesSetting sheet: every display choice in one place.
//
// The exclusive choices are the navigation dock itself in label-only mode: the
// floating surface, lens, springs, drag/fling and haptics are the bottom bar's,
// while the destinations carry text instead of glyph + label. The behaviour
// switches are Prism list toggles.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

/// One exclusive choice: a label and the dock bar under it.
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
    final index = options.indexOf(value);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: context.listCaptionStyle),
          const SizedBox(height: 8),
          SizedBox(
            height: 62,
            child: FloatingNavigationBar(
              labelOnly: true,
              destinations: [
                for (final option in options)
                  NavigationDockDestination(label: context.tr(option)),
              ],
              selectedIndex: index < 0 ? 0 : index,
              onSelected: (selected) => onChanged(options[selected]),
            ),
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
