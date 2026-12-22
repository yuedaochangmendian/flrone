import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

class SubscriptionPage extends ConsumerWidget {
  const SubscriptionPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autoUpdate = ref.watch(
      settingsProvider.select((s) => s['subAutoUpdateEnabled'] == true),
    );
    return BoxPage(
      title: 'Subscriptions',
      actions: [
        restoreDefaultsAction(context, const [
          'userAgent',
          'netUseProxy',
          'netInsecure',
          'subSendHwid',
          'subAutoUpdateEnabled',
          'subAutoUpdateMinutes',
          'subRespectServerInterval',
          'allowStoppingActiveProfile',
        ]),
      ],
      children: [
        generateSection(
          title: context.tr('Request'),
          items: [
            SettingText(
              'User agent',
              'userAgent',
              hint: 'empty means the built-in user agent',
            ),
            SettingToggle('Fetch through the proxy', 'netUseProxy'),
            SettingToggle('Allow insecure TLS', 'netInsecure'),
            SettingToggle('Send device identifier', 'subSendHwid'),
          ],
        ),
        generateSection(
          title: context.tr('Automatic updates'),
          items: [
            SettingToggle('Update subscriptions', 'subAutoUpdateEnabled'),
            if (autoUpdate)
              SettingNumber(
                'Update interval',
                'subAutoUpdateMinutes',
                min: 30,
                unit: 'min',
              ),
            SettingToggle(
              'Respect the server interval',
              'subRespectServerInterval',
            ),
          ],
        ),
        generateSection(
          title: context.tr('Updating'),
          items: [
            SettingToggle(
              'Allow stopping the running profile',
              'allowStoppingActiveProfile',
            ),
          ],
        ),
      ],
    );
  }
}

// Update settings moved to the About page (pages/about_page.dart), beside the
// version badge; there is no longer a separate Updates settings page.
