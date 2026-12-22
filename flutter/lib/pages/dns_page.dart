// The DNS screens, shaped like Throne's `settings_dns.xml` and
// `settings_dns_advanced.xml`: a preference list of the kernel DNS settings, with
// the cache and timing knobs on a third-level Advanced screen.
//
// The former DNS-document editor is gone. It kept a parallel server list and
// projected thirteen of its fields onto these same settings, so two sources
// described one DNS config. Throne has no such document: the settings are the
// truth. `use_dns_object` / `dns_object` are not offered either — the JSON-object
// escape hatch was removed with the other custom-JSON surfaces.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/dns_presets.dart';
import '../widgets.dart';

const dnsFinalOutChoices = ['remote', 'direct'];

String _dnsFinalOutName(String value) =>
    value == 'direct' ? 'Direct' : 'Remote';

Future<void> _applyDnsPreset(BuildContext context) async {
  final picked = await showOptionSheet<String>(
    context: context,
    title: context.tr('DNS presets'),
    note: context.tr(
      'Applies the structured DNS settings used by the bundled Yixuan route preset.',
    ),
    options: [for (final preset in dnsPresets) (preset.name, preset.name)],
  );
  if (picked == null || !context.mounted) return;
  final preset = dnsPresets.firstWhere((item) => item.name == picked);
  final message = context.tr('DNS preset applied');
  final box = context.box;
  final applied = await box.setSettings(
    Map<String, dynamic>.from(preset.values),
  );
  if (applied) box.showMessage(message);
}

class DnsPage extends ConsumerWidget {
  const DnsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => BoxPage(
    title: 'DNS',
    actions: [
      IconButtonData(
        glyph: AppGlyphs.rules,
        tooltip: context.tr('DNS presets'),
        onPressed: () => _applyDnsPreset(context),
      ),
      restoreDefaultsAction(context, const [
        'remoteDns',
        'remoteDnsDisableIpv6',
        'directDns',
        'directDnsDisableIpv6',
        'coreBoxUnderlyingDns',
        'dnsFinalOut',
        'enableDnsRouting',
        'fakeDns',
        'fakeipDisableIpv6',
        'dnsUseHosts',
        'dnsPredefinedEnable',
        'dnsPredefinedRules',
      ]),
    ],
    children: [
      generateSection(
        title: context.tr('DNS servers'),
        items: [
          SettingDnsServer('Remote DNS', 'remoteDns', kind: 'remote'),
          SettingToggle('Disable IPv6 for remote DNS', 'remoteDnsDisableIpv6'),
          SettingDnsServer('Direct DNS', 'directDns', kind: 'direct'),
          SettingToggle('Disable IPv6 for direct DNS', 'directDnsDisableIpv6'),
          SettingText('Underlying DNS', 'coreBoxUnderlyingDns'),
          SettingChoice<String>(
            'DNS final outbound',
            'dnsFinalOut',
            options: dnsFinalOutChoices,
            text: _dnsFinalOutName,
          ),
        ],
      ),
      generateSection(
        title: context.tr('Behaviour'),
        items: [
          SettingToggle('Enable DNS routing', 'enableDnsRouting'),
          SettingToggle('Enable FakeDNS', 'fakeDns'),
          SettingToggle('Disable FakeIP IPv6', 'fakeipDisableIpv6'),
          SettingToggle('Use hosts', 'dnsUseHosts'),
          SettingToggle('Enable predefined hosts', 'dnsPredefinedEnable'),
          SettingLines(
            'Predefined hosts',
            'dnsPredefinedRules',
            hint: 'One "address host" pair per line.',
          ),
        ],
      ),
      generateSection(
        title: context.tr('Advanced'),
        items: [
          ListItem(
            leading: const GlyphIcon(AppGlyphs.sliders),
            title: Text(context.tr('DNS advanced')),
            subtitle: Text(
              context.tr('Cache, optimistic answers and timeouts'),
            ),
            trailing: const GlyphIcon(AppGlyphs.chevronForward),
            onTap: () => openPage(context, const DnsAdvancedPage()),
          ),
        ],
      ),
    ],
  );
}

/// Throne's `DnsAdvancedSettingsFragment`: the cache group and the timing group.
class DnsAdvancedPage extends ConsumerWidget {
  const DnsAdvancedPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => BoxPage(
    title: 'DNS advanced',
    actions: [
      restoreDefaultsAction(context, const [
        'dnsCacheCapacity',
        'dnsDisableCache',
        'dnsDisableExpire',
        'dnsOptimistic',
        'dnsOptimisticTimeout',
        'dnsPersistCache',
        'dnsQueryTimeout',
        'dnsReverseMapping',
      ]),
    ],
    children: [
      generateSection(
        title: context.tr('Cache'),
        items: [
          SettingNumber(
            'Cache capacity',
            'dnsCacheCapacity',
            min: 0,
            max: 1048576,
          ),
          SettingToggle('Disable cache', 'dnsDisableCache'),
          SettingToggle('Disable expiration', 'dnsDisableExpire'),
          SettingToggle('Optimistic cache', 'dnsOptimistic'),
          SettingText('Optimistic cache timeout', 'dnsOptimisticTimeout'),
          SettingToggle('Persist cache', 'dnsPersistCache'),
        ],
      ),
      generateSection(
        title: context.tr('Advanced'),
        items: [
          SettingText('Query timeout', 'dnsQueryTimeout'),
          SettingToggle('Reverse mapping', 'dnsReverseMapping'),
        ],
      ),
    ],
  );
}
