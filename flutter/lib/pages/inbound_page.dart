import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

class InboundPage extends ConsumerWidget {
  const InboundPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The capability manifest only knows the API level; whether the system proxy can be
    // written also depends on the service mode, which the dashboard tracks live.
    // Narrow reads: the controls watch their own keys, so the page only needs
    // these two scalars instead of a rebuild on every state event.
    final systemProxyAvailable = ref.watch(
      dashboardLayoutProvider.select((d) => d.systemProxy),
    );
    return BoxPage(
      title: 'Inbound',
      actions: [
        restoreDefaultsAction(context, const [
          'inboundSocksPort',
          'randomInboundPort',
          'allowLan',
          'coreDnsInPort',
          'disableMixedInbound',
          'inboundAuth',
          'inboundUser',
          'inboundPass',
          'appendHttpProxy',
          'httpProxyBypass',
        ]),
      ],
      children: [
        generateSection(
          items: [
            SettingNumber(
              'Mixed port',
              'inboundSocksPort',
              min: 1,
              max: 65535,
              autoRestart: true,
            ),
            SettingToggle('Random inbound port', 'randomInboundPort'),
            SettingToggle('Allow LAN access', 'allowLan', autoRestart: true),
            SettingNumber(
              'DNS inbound port',
              'coreDnsInPort',
              min: 1,
              max: 65535,
              autoRestart: true,
            ),
            SettingToggle(
              'Disable the mixed inbound',
              'disableMixedInbound',
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Inbound authentication'),
          items: [
            SettingToggle(
              'Enable authentication',
              'inboundAuth',
              autoRestart: true,
            ),
            SettingText('Username', 'inboundUser'),
            SettingText('Password', 'inboundPass'),
          ],
        ),
        if (systemProxyAvailable)
          generateSection(
            title: context.tr('System proxy'),
            items: [
              SettingToggle(
                'Append the HTTP proxy',
                'appendHttpProxy',
                autoRestart: true,
              ),
              SettingLines(
                'Proxy bypass',
                'httpProxyBypass',
                hint: 'One host or CIDR per line. Empty means the proxy is applied to every connection.',
              ),
            ],
          ),
      ],
    );
  }
}
