import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities.dart';
import '../providers/box_providers.dart';
import '../components/tool_icon.dart';
import '../widgets.dart';
import 'access_page.dart';
import 'appearance.dart';
import 'backup_page.dart';
import 'diagnostics_page.dart';
import 'routing_page.dart';
import 'settings_pages.dart';
import 'testing_page.dart';

export 'appearance.dart';
export 'notification_rows.dart';
export 'access_page.dart';
export 'about_page.dart';
export 'backup_page.dart';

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
    ToolEntry(
      glyph: AppGlyphs.wrench,
      color: ToolColors.orchid,
      title: context.tr('Diagnostics'),
      page: const DiagnosticsPage(),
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

/// Throne's General page: connection, behaviour, and the update entry upstream keeps here.
///
/// Removed here, because Throne has no equivalent: auto redirect, dynamic notification, deprecation
/// warnings, the core memory killer and its limit, and power reports.
/// Riverpod pilot: the settings rows read the merged map through
/// [settingsProvider], which rebuilds on the one-way `stateChanges` bridge.
/// Writes still go through `context.box.setSetting()` — Riverpod is never a
/// second writer. Capabilities and transient flags stay on [context.box].
class GeneralPage extends ConsumerWidget {
  const GeneralPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The rows read the settings map; the controller is only used in callbacks.
    // Watching it for the whole state aspect rebuilt this page on every state
    // event just to read the restart flag.
    final box = ref.read(boxControllerProvider);
    final settings = ref.watch(settingsProvider);
    final changing = ref.watch(serviceSettingsChangingProvider);
    return BoxPage(
      title: 'General',
      loading: changing,
      children: [
        generateSection(
          items: [
            ListItem<String>.options(
              title: Text(context.tr('Service mode')),
              options: const ['vpn', 'proxy'],
              value: settings['serviceMode'] == 'proxy' ? 'proxy' : 'vpn',
              textBuilder: (value) =>
                  context.tr(value == 'vpn' ? 'VPN' : 'Proxy only'),
              onChanged: (value) =>
                  box.setSetting('serviceMode', value, autoRestart: true),
            ),
            // "Allow bypass" lives on the Access screen as the per-app mode; the private-range switch is
            // under TUN, because upstream keeps them in two different stores.
            // "Always show the address" is gone: nothing in this fork renders a node
            // address from it (the status card always shows the egress IP), so the
            // switch promised a change that could never happen.
            // The notification rows are a page of their own on the settings list.
          ],
        ),
        generateSection(
          title: context.tr('Connections'),
          items: [
            const SettingToggle(
              'Reset connections on network change',
              'networkChangeResetConnections',
              restart: false,
            ),
            const SettingToggle(
              'Reset connections when waking up',
              'wakeResetConnections',
              restart: false,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Behaviour'),
          items: [
            const SettingToggle(
              'Connect after reboot',
              'rememberEnable',
              restart: false,
            ),
            const SettingToggle(
              'Hide from recent apps',
              'hideFromRecentApps',
              restart: false,
            ),
            const SettingToggle(
              'Treat the VPN as metered',
              'meteredNetwork',
              autoRestart: true,
            ),
            const SettingToggle(
              'Skip delete confirmation',
              'skipDeleteConfirmation',
              restart: false,
            ),
            // `allowBypass` is TUN's "Bypass private ranges" row: this host has one
            // key for it (upstream splits it in two), so a second row here would
            // silently hide TUN's private-range list.
            ListItem(
              title: Text(context.tr('Battery optimization')),
              subtitle: Text(
                context.tr(
                  settings['batteryExempt'] == true
                      ? 'Unrestricted'
                      : 'Allow background operation',
                ),
              ),
              onTap: () => box.batteryOpen(),
            ),
            // No upstream counterpart, but it is the only self-rescue when a
            // rule-set download fails and blocks the start.
            const SettingToggle(
              'Start without rule sets',
              'startWithoutRuleSets',
              restart: false,
            ),
            ListItem(
              title: Text(context.tr('Background restrictions')),
              subtitle: Text(context.tr('Open the vendor autostart settings')),
              onTap: () => box.appsChina(),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Updates'),
          items: [
            const SettingToggle(
              'Allow beta updates',
              'allowBetaUpdate',
              restart: false,
            ),
            const SettingToggle(
              'Check for updates automatically',
              'updateCheckAuto',
              restart: false,
            ),
          ],
        ),
      ],
    );
  }
}
