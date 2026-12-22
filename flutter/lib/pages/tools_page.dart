import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities.dart';
import '../widgets.dart';
import '../providers/box_providers.dart';
import '../components/tool_icon.dart';
import 'about_page.dart';
import 'access_page.dart';
import 'appearance_page.dart';
import 'backup_page.dart';
import 'core_page.dart';
import 'dns_page.dart';
import 'general_page.dart';
import 'inbound_page.dart';
import 'logs_page.dart';
import 'notification_page.dart';
import 'presets_page.dart';
import 'routing_page.dart';
import 'subscription_page.dart';
import 'testing_page.dart';
import 'tun_page.dart';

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

/// The settings entries in Throne's `global_preferences.xml` order. The Tools page lists them
/// directly, so every setting is one tap from the drawer and there is no Settings page in between.
///
/// Inbound, TUN, routing, DNS and the rest are pages of their own rather than items behind a
/// "General" container; General is the connection/behaviour page upstream calls General.
///
/// Inbound, Node presets and Subscriptions used to sit here, then behind an
/// "Advanced settings" shell page. They now live as a section on Core, so this
/// list is only the pages the user opens often. Backup and Access control follow
/// the host capability manifest.
List<Widget> settingsEntries(BuildContext context, BoxCapabilities caps) {
  return [
    ToolEntry(
      glyph: AppGlyphs.status,
      color: ToolColors.orange,
      title: context.tr('General'),
      page: const GeneralPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.paintbrush,
      color: ToolColors.pink,
      title: context.tr('Appearance'),
      page: const AppearancePage(),
    ),
    // The notification rows used to sit inside Appearance, and the per-app list
    // inside TUN. Both configure something other than the page that held them, so
    // they are entries here rather than a section two taps down.
    ToolEntry(
      glyph: AppGlyphs.dataUsage,
      color: ToolColors.pink,
      title: context.tr('Notification'),
      page: const NotificationPage(),
    ),
    if (caps.of('perApp'))
      ToolEntry(
        glyph: AppGlyphs.appsList,
        color: ToolColors.teal,
        title: context.tr('Proxied apps'),
        page: const AccessPage(),
      ),
    ToolEntry(
      glyph: AppGlyphs.swap,
      color: ToolColors.cyan,
      title: context.tr('Inbound'),
      page: const InboundPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.vpn,
      color: ToolColors.teal,
      title: context.tr('TUN'),
      page: const TunPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.rules,
      color: ToolColors.indigo,
      title: context.tr('Routing'),
      page: const RoutingPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.dns,
      color: ToolColors.blue,
      title: context.tr('DNS'),
      page: const DnsPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.rulePresets,
      color: ToolColors.purple,
      title: context.tr('Presets'),
      page: const PresetsPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.speed,
      color: ToolColors.green,
      title: context.tr('Testing'),
      page: const TestingPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.cloudDownload,
      color: ToolColors.blueDeep,
      title: context.tr('Subscriptions'),
      page: const SubscriptionPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.cpu,
      color: ToolColors.burntOrange,
      title: context.tr('Core'),
      page: const CorePage(),
    ),
    if (caps.of('backup'))
      ToolEntry(
        glyph: AppGlyphs.cloudSync,
        color: ToolColors.blueDeep,
        title: context.tr('Backup and restore'),
        page: const BackupPage(),
      ),
  ];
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
