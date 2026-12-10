import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets.dart';
import '../providers/box_providers.dart';
import '../components/tool_icon.dart';
import 'logs_page.dart';
import 'settings.dart';

/// Connections and logs are gated the same way the rest of the navigation is: the host advertises
/// what it answers ([BoxCapabilities] / `Capabilities.map()`), and an entry whose backend does not
/// exist is not drawn at all. The B-box-only screens this page used to list (request capture, the
/// terminal, remote sessions, crash/oom/power reports, tailscale/openvpn/openconnect/usbip
/// endpoints, taildrop) are gone rather than hidden: nothing behind them had a host implementation.
class ToolsPage extends ConsumerWidget {
  const ToolsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final caps = ref.watch(capabilitiesProvider);
    // The Logs entry is always reachable when the host answers the channel: it
    // carries the capture switch itself, so hiding it behind a preference the
    // user could no longer reach left logging with no way in.
    return BoxPage(
      title: 'Tools',
      children: [
        // Upstream's settings root, in its own order.
        _section(settingsEntries(context, caps), title: context.tr('Settings')),
        // One group for everything that is not a settings page. Upstream splits
        // these — `cag_misc` holds the destructive reset, the drawer holds Logs
        // and About — but both captions translate to 其他, so the split showed two
        // adjacent sections with the same name. The reset keeps its own confirm
        // dialog, so sitting beside a navigation row does not make it easy to fire.
        // It is a tool row like its neighbours — upstream draws it as a preference
        // with an icon and a chevron; only the tap runs an action, not a page.
        _section(<Widget>[
          ToolEntry.action(
            glyph: AppGlyphs.reset,
            color: ToolColors.burntOrange,
            title: context.tr('Reset settings'),
            onTap: () => _resetSettings(context, ref),
          ),
          if (caps.of('logs'))
            ToolEntry(
              glyph: AppGlyphs.logs,
              color: ToolColors.teal,
              title: context.tr('Logs'),
              page: const LogsPage(),
            ),
          ToolEntry(
            glyph: AppGlyphs.info,
            color: ToolColors.indigo,
            title: context.tr('About'),
            page: const AboutPage(),
          ),
        ], title: context.tr('Other')),
      ],
    );
  }
}

/// Upstream's `resetSettings`. Only the host-authoritative keys are reset: the
/// Dart-owned UI preferences (theme, language, layout) are the user's own and
/// must survive a service-settings reset.
Future<void> _resetSettings(BuildContext context, WidgetRef ref) async {
  if (!await confirm(
    context,
    'Reset every service setting to its default?',
    action: 'Reset',
  )) {
    return;
  }
  final box = ref.read(boxControllerProvider);
  // An empty list already means "every Throne setting": resetSettings splits the
  // Dart-owned overlay out itself, and the host resets keys the current map does
  // not happen to carry. Hand-picking from box.settings would miss those.
  final ok = await box.resetSettings(const []);
  if (!context.mounted) return;
  showAppBanner(context, context.tr(ok ? 'Done' : 'Reset failed'));
}

/// Sections whose every entry was pruned must not leave an empty card behind.
Widget _section(List<Widget> items, {String? title}) => items.isEmpty
    ? const SizedBox.shrink()
    : generateSection(title: title, items: items);
