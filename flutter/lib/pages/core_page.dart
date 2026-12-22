import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/log_level.dart';
import '../providers/box_providers.dart';
import '../widgets.dart';

class CorePage extends ConsumerWidget {
  const CorePage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (clashApi, boxApi) = ref.watch(
      settingsProvider.select(
        (settings) => (
          settings['clashApiEnabled'] == true,
          settings['boxApiEnabled'] == true,
        ),
      ),
    );
    final coreVersion = ref.watch(coreVersionProvider);
    final coreRef = ref.watch(coreRefShortProvider);
    return BoxPage(
      title: 'Core',
      actions: [
        restoreDefaultsAction(context, const [
          'skipCert',
          'useMozillaCerts',
          'clashApiEnabled',
          'clashApiPort',
          'clashApiListenAddr',
          'clashApiSecret',
          'boxApiEnabled',
          'boxApiPort',
          'boxApiSecret',
          'enableNtp',
          'ntpServerAddress',
          // The Logging section's own row; it was missing, so a restore left
          // the log level at whatever the user had picked.
          'logLevel',
        ]),
      ],
      children: [
        // The log level is owned by General → Logs now (the log page's own
        // recording-level picker is gone); the log buffer keeps the host default.
        // The categories and their order are otherwise Throne's settings_core.
        generateSection(
          title: context.tr('Logging'),
          items: [
            // Upstream keeps the recording level on Core (`settings_core.xml`).
            SettingChoice<String>(
              'Log level',
              'logLevel',
              options: coreLogLevels,
              text: (value) => value,
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Version'),
          items: [
            ListItem(
              title: Text(context.tr('Core version')),
              subtitle: Text(
                [
                  coreVersion,
                  coreRef,
                ].where((part) => part.isNotEmpty).join(' · '),
              ),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Clash API'),
          items: [
            SettingToggle(
              'Enable Clash API',
              'clashApiEnabled',
              autoRestart: true,
            ),
            if (clashApi) ...[
              SettingNumber(
                'Port',
                'clashApiPort',
                min: 1,
                max: 65535,
                autoRestart: true,
              ),
              SettingText('Listen address', 'clashApiListenAddr'),
              // The host generates and persists a secret when this is cleared while the API is on
              // (ControllerSecret: an open controller always has one). The save answers with the whole
              // settings wire, so the generated value appears here without a second read.
              SettingText(
                'Secret',
                'clashApiSecret',
                hint: 'Generated when empty',
              ),
            ],
          ],
        ),
        generateSection(
          title: context.tr('API dashboard'),
          items: [
            SettingToggle(
              'Enable core API',
              'boxApiEnabled',
              autoRestart: true,
            ),
            if (boxApi) ...[
              SettingNumber(
                'Port',
                'boxApiPort',
                min: 1,
                max: 65535,
                autoRestart: true,
              ),
              SettingText('Secret', 'boxApiSecret'),
            ],
          ],
        ),
        generateSection(
          title: context.tr('Security'),
          items: [
            SettingToggle('Skip certificate verification', 'skipCert'),
            SettingToggle('Use the Mozilla root store', 'useMozillaCerts'),
          ],
        ),
        generateSection(
          title: context.tr('NTP'),
          items: [
            SettingToggle('Enable NTP', 'enableNtp', autoRestart: true),
            SettingText('NTP server', 'ntpServerAddress'),
          ],
        ),
      ],
    );
  }
}
