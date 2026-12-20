// FlClash's ProxiesSetting sheet: every display choice in one place.
//
// The exclusive choices are Prism option rows, as FlClash's own proxies menu
// offers them: the row names the choice, its end shows the current value, and a
// tap opens the value's menu. The behaviour switches are Prism list toggles.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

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
    // A stored value the options no longer list shows as the first one rather
    // than as a value no menu entry is checked for.
    ListItem<String> choice(
      String title,
      String key,
      String fallback,
      List<String> options,
    ) {
      final stored = read(key, fallback);
      final value = options.contains(stored) ? stored : options.first;
      return ListItem<String>.options(
        title: Text(context.tr(title)),
        options: options,
        value: value,
        textBuilder: (option) => context.tr(option),
        onChanged: (option) => write(key, option),
      );
    }

    return BoxPage(
      title: 'Proxies settings',
      children: [
        generateSection(
          title: context.tr('Appearance'),
          items: [
            choice('Sort', 'proxySort', 'Default', const [
              'Default',
              'Latency',
              'Name',
            ]),
            choice('Layout', 'proxyDensity', 'Standard', const [
              'Tight',
              'Standard',
              'Loose',
            ]),
            choice('Size', 'proxyCardSize', 'Standard', const [
              'Compact',
              'Standard',
              'Loose',
            ]),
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
