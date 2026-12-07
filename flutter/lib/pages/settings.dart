import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../capabilities.dart';
import '../providers/box_providers.dart';
import '../components/tool_icon.dart';
import '../common/log_level.dart';
import '../widgets.dart';
import 'access_page.dart';
import 'appearance.dart';
import 'backup_page.dart';
import 'routing_page.dart';
import 'settings_pages.dart';

export 'appearance.dart';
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
      glyph: AppGlyphs.settings,
      color: ToolColors.blue,
      title: context.tr('General'),
      page: const GeneralPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.status,
      color: ToolColors.orange,
      title: context.tr('Notification'),
      page: const NotificationPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.paintbrush,
      color: ToolColors.pink,
      title: context.tr('Appearance'),
      page: const AppearancePage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.split,
      color: ToolColors.purple,
      title: context.tr('TUN'),
      page: const TunPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.rules,
      color: ToolColors.teal,
      title: context.tr('Routing'),
      page: const RoutingPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.dns,
      color: ToolColors.green,
      title: context.tr('DNS'),
      page: const DnsPage(),
    ),
    ToolEntry(
      glyph: AppGlyphs.cpu,
      color: ToolColors.burntOrange,
      title: context.tr('Core'),
      page: const CorePage(),
    ),
    if (caps.of('perApp'))
      ToolEntry(
        glyph: AppGlyphs.appsList,
        color: ToolColors.indigo,
        title: context.tr('Access control'),
        page: const AccessPage(),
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

/// The service notification's rows, one tap from the settings list. They used to
/// live on the General page, where they outgrew the section they were squeezed into.
/// Riverpod pilot: watches [settingsProvider] so the page rebuilds through the
/// one-way bridge when notification settings change. The shared controls still
/// write through `context.box.setSetting()`; Riverpod is never a second writer.
class NotificationPage extends ConsumerWidget {
  const NotificationPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(settingsProvider);
    return BoxPage(
      title: 'Notification',
      children: [
        generateSection(
          items: [
            const NotificationPermissionRow(),
            // Both are read by the host on its next update, so they need no core restart.
            const SettingToggle(
              'Show group name in the notification',
              'showGroupInNotification',
              restart: false,
            ),
            const SettingToggle(
              'Show proxy speed',
              'showProxySpeed',
              restart: false,
            ),
            const SettingToggle(
              'Show direct speed',
              'showDirectSpeed',
              restart: false,
            ),
            const SettingToggle(
              'Show traffic total',
              'showTrafficTotal',
              restart: false,
            ),
            const SettingText(
              'Notification title template',
              'notificationTitleTemplate',
              hint: 'Use {title} for the profile name, for example 🚀 {title}',
              restart: false,
            ),
            const SettingText(
              'Notification content template',
              'notificationContentTemplate',
              hint: 'Leave empty for the built-in speed line; {up} {down} {totalUp} {totalDown}',
              restart: false,
            ),
            const NotificationActionsSetting(),
          ],
        ),
      ],
    );
  }
}

/// A permission-aware row: shows whether the OS allows notifications and opens the
/// system notification settings when the user needs to re-enable them.
class NotificationPermissionRow extends ConsumerStatefulWidget {
  const NotificationPermissionRow({super.key});
  @override
  ConsumerState<NotificationPermissionRow> createState() =>
      _NotificationPermissionRowState();
}

class _NotificationPermissionRowState
    extends ConsumerState<NotificationPermissionRow> {
  bool? _allowed;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final state = await ref
          .read(boxControllerProvider)
          .notificationPermissionState();
      if (!mounted) return;
      setState(
        () => _allowed = state['granted'] == true && state['enabled'] == true,
      );
    } catch (_) {
      if (mounted) setState(() => _allowed = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed;
    final subtitle = allowed == null
        ? context.tr('Unavailable')
        : allowed
        ? context.tr('Allowed')
        : context.tr('Blocked — turn on in system settings');
    return ListItem(
      leading: const GlyphIcon(AppGlyphs.status),
      title: Text(context.tr('Notification permission')),
      subtitle: Text(subtitle),
      trailing: IconButton(
        icon: const GlyphIcon(AppGlyphs.openExternal),
        tooltip: context.tr('Open system settings'),
        onPressed: () async {
          await ref.read(boxControllerProvider).openNotificationSettings();
          await _load();
        },
      ),
    );
  }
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
            // A failed rule-set download normally blocks a start; this lets the core come up anyway.
            const SettingToggle(
              'Start without rule sets',
              'startWithoutRuleSets',
              restart: false,
            ),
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
          ],
        ),
        generateSection(
          title: context.tr('Logs'),
          items: [
            const _LogCaptureToggle(),
            // One recording level for both tails: the core's log level is also
            // logcat's filter spec, applied the next time the log screen opens.
            SettingChoice<String>(
              'Log level',
              'logLevel',
              options: coreLogLevels,
              text: (value) => value,
              autoRestart: true,
            ),
          ],
        ),
        // Update preferences moved to the About page, beside the version badge
        // that runs the check. No duplicate entry here.
      ],
    );
  }
}

/// FlClash's "Logcat" switch: off by default, it hides the Logs entry. Sources
/// are only sampled while a log screen is open, so this also means nothing is
/// recorded while the entry is hidden.
class _LogCaptureToggle extends ConsumerWidget {
  const _LogCaptureToggle();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(preferencesProvider)['openLogs'] == true;
    // The page disables its switches while a service restart is in flight; this
    // preference does not touch the service, but staying consistent avoids a
    // write racing the restart's preference document.
    final changing = ref.watch(serviceSettingsChangingProvider);
    final box = ref.read(boxControllerProvider);
    return ListItem.toggle(
      title: Text(context.tr('Log capture')),
      subtitle: Text(
        context.tr('Record kernel and app logs; off hides the Logs entry'),
      ),
      value: enabled,
      onChanged: changing
          ? null
          : (value) => box.setPreference('openLogs', value),
    );
  }
}

/// The service notification's buttons. The host keeps a fixed order (stop, previous, next,
/// switch, reset) and shows the first three enabled ones, so the picker is a checkbox list
/// and whatever it saves is re-ordered and truncated by `ServiceNotification` itself.
///
/// An empty selection is valid and means "no buttons"; a missing key (older host) renders as
/// the built-in default set.
class NotificationActionsSetting extends ConsumerWidget {
  const NotificationActionsSetting({super.key});

  /// The host's button ids in its `ACTION_ORDER`, with the label the dialog shows.
  static const actions = <(String, String)>[
    ('stop', 'Stop'),
    ('previous', 'Previous'),
    ('next', 'Next'),
    ('switch', 'Switch…'),
    ('reset', 'Reset connections'),
  ];

  static const defaults = <String>['stop', 'next', 'switch'];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The box is only used inside the tap callback; `read` is enough there, and
    // watching the whole state bridge rebuilt this row on unrelated changes.
    final box = ref.read(boxControllerProvider);
    final raw = ref.watch(
      settingsProvider.select((s) => s['notificationActions']),
    );
    final selected = raw is List ? raw.whereType<String>().toList() : defaults;
    return ListItem(
      title: Text(context.tr('Notification buttons')),
      subtitle: Text(
        _summary(context, selected),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () async {
        final saved = await showAppDialog<List<String>>(
          context,
          child: _NotificationActionsEditor(initial: selected),
        );
        if (saved != null) {
          await box.setSetting('notificationActions', saved, restart: false);
        }
      },
    );
  }

  String _summary(BuildContext context, List<String> selected) {
    if (selected.isEmpty) return context.tr('None');
    final names = selected.map((id) => _label(context, id));
    return names.join(', ');
  }

  String _label(BuildContext context, String id) => context.tr(
    actions.firstWhere((action) => action.$1 == id, orElse: () => (id, id)).$2,
  );
}

class _NotificationActionsEditor extends StatefulWidget {
  const _NotificationActionsEditor({required this.initial});

  final List<String> initial;

  @override
  State<_NotificationActionsEditor> createState() =>
      _NotificationActionsEditorState();
}

class _NotificationActionsEditorState
    extends State<_NotificationActionsEditor> {
  late final Set<String> _selected = {...widget.initial};

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: context.tr('Notification buttons'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        // Keep the host's order, not the dialog's: the save is what the service reads.
        onPressed: () => Navigator.pop(
          context,
          NotificationActionsSetting.actions
              .map((a) => a.$1)
              .where(_selected.contains)
              .toList(),
        ),
        child: Text(context.tr('Save')),
      ),
    ],
    // Prism's own checkbox row, consistent with the app's ListItem primitives.
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            context.tr(
              'The first three of the enabled ones show, in a fixed order',
            ),
            style: AppTextStyle.caption1.of(context),
          ),
        ),
        for (final (id, label) in NotificationActionsSetting.actions)
          ListItem.checkbox(
            value: _selected.contains(id),
            title: Text(context.tr(label)),
            onChanged: (value) => setState(() {
              if (value == true) {
                _selected.add(id);
              } else {
                _selected.remove(id);
              }
            }),
          ),
      ],
    ),
  );
}
