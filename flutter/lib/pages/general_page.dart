import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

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
                  settings['batteryRestricted'] == true
                      ? 'Restricted by system'
                      : settings['batteryExempt'] == true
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
              onTap: () => box.openAutostartSettings(),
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
