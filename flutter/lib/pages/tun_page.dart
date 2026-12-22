import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

class TunPage extends ConsumerWidget {
  const TunPage({super.key});
  // The conditional "Private ranges" row must rebuild when the toggle flips;
  // `ref.read` left it stale until the page was reopened.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowBypass = ref.watch(
      settingsProvider.select((s) => s['allowBypass'] == true),
    );
    return BoxPage(
      title: 'TUN',
      actions: [
        // One key per row this page renders: a row the list omits keeps its
        // value through a "Restore defaults", which reads as the button being
        // broken (the TUN address rows were added back without their keys).
        restoreDefaultsAction(context, const [
          'vpnMtu',
          'vpnIpv6',
          'allowBypass',
          'vpnPrivateRanges',
          'enableTunRouting',
          'vpnAllowBypass',
          'vpnTunIpv4Cidr',
          'vpnTunIpv6Cidr',
        ]),
      ],
      children: [
        generateSection(
          items: [
            SettingNumber(
              'MTU',
              'vpnMtu',
              min: 1000,
              max: 10000,
              autoRestart: true,
            ),
            SettingToggle('TUN IPv6', 'vpnIpv6', autoRestart: true),
          ],
        ),
        generateSection(
          title: context.tr('Routing'),
          items: [
            SettingToggle(
              'Bypass private ranges',
              'allowBypass',
              autoRestart: true,
            ),
            if (allowBypass)
              SettingLines(
                'Private ranges',
                'vpnPrivateRanges',
                hint: 'One CIDR per line. These are reached directly instead of through the tunnel.',
              ),
            SettingToggle('Route through TUN', 'enableTunRouting'),
            SettingToggle(
              'Allow VPN bypass',
              'vpnAllowBypass',
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('TUN address'),
          items: [
            SettingText('TUN IPv4 CIDR', 'vpnTunIpv4Cidr'),
            SettingText('TUN IPv6 CIDR', 'vpnTunIpv6Cidr'),
          ],
        ),
      ],
    );
  }
}
