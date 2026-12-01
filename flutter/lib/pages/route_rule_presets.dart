import '../widgets.dart';
import 'route_texts.dart';

/// The preset rules the routing page's quick actions offer.
///
/// `yixuanSplit` mirrors `buildScript/routeprofiles/templates/Split_CN_Direct.json`
/// in Flrone's rule shape: private/CN traffic goes direct, AI/Telegram/foreign
/// sets go through the proxy selector, and ads and YouTube QUIC are rejected.
/// The template's two `clash_mode` rules are not carried over: the route store
/// has no clash-mode field and the app's outbound-mode switch owns that
/// decision. Keep the two files in sync when the routing policy moves.
///
/// The other seven mirror FlClash's `RulePreset` quick actions (v0.9.5,
/// `lib/features/form/rule_preset.dart`) as sing-box route rules. FlClash's
/// raw Clash clauses that sing-box has no field for are noted on the preset:
/// no `no-resolve` (sing-box route matching has no such flag) and no
/// `process-name-regex` (Flrone is Android-only; the tracker rule sets carry
/// the BitTorrent policy).
enum RouteRulePreset {
  yixuanSplit(AppGlyphs.rules),
  blockQuic(AppGlyphs.block),
  blockStun(AppGlyphs.eyeOff),
  blockDot(AppGlyphs.dns),
  blockLoopback(AppGlyphs.sync),
  lanDirect(AppGlyphs.wifi),
  systemServicesDirect(AppGlyphs.devices),
  bittorrentDirect(AppGlyphs.cloudDownload);

  const RouteRulePreset(this.glyph);

  final Glyph glyph;

  String get label => switch (this) {
    RouteRulePreset.yixuanSplit => 'Yixuan split',
    RouteRulePreset.blockQuic => 'Block QUIC',
    RouteRulePreset.blockStun => 'Block STUN',
    RouteRulePreset.blockDot => 'Block DNS over TLS',
    RouteRulePreset.blockLoopback => 'Prevent proxy loopback',
    RouteRulePreset.lanDirect => 'LAN direct',
    RouteRulePreset.systemServicesDirect => 'Apple and Microsoft direct',
    RouteRulePreset.bittorrentDirect => 'BitTorrent direct',
  };

  List<Json> rules() => switch (this) {
    RouteRulePreset.yixuanSplit => [
      _rule(name: 'DNS', action: 'hijack-dns', protocol: 'dns'),
      _rule(name: 'Private IPs', ipIsPrivate: true),
      _rule(name: 'Private domains', ruleSet: ['geosite-private']),
      _rule(
        name: 'Ads',
        action: 'reject',
        ruleSet: ['geosite-category-ads-all'],
      ),
      _rule(
        name: 'YouTube QUIC',
        action: 'reject',
        network: 'udp',
        port: ['443'],
        ruleSet: ['geosite-youtube'],
      ),
      _rule(name: 'Resolve', action: 'resolve'),
      _rule(name: 'AI', outboundId: -1, ruleSet: ['geosite-category-ai-!cn']),
      _rule(
        name: 'Telegram',
        outboundId: -1,
        ruleSet: ['geosite-telegram', 'geoip-telegram'],
      ),
      _rule(
        name: 'Foreign',
        outboundId: -1,
        ruleSet: [
          'geosite-github',
          'geosite-twitter',
          'geosite-youtube',
          'geosite-google',
          'geosite-gfw',
        ],
      ),
      _rule(
        name: 'China',
        ruleSet: ['geosite-cn', 'geosite-geolocation-cn', 'geoip-cn'],
      ),
    ],
    RouteRulePreset.blockQuic => [
      _rule(
        name: 'Block QUIC',
        action: 'reject',
        network: 'udp',
        port: ['443'],
        drop: true,
      ),
    ],
    RouteRulePreset.blockStun => [
      _rule(
        name: 'Block STUN',
        action: 'reject',
        network: 'udp',
        port: ['3478', '19302'],
        drop: true,
      ),
    ],
    RouteRulePreset.blockDot => [
      _rule(name: 'Block DoT', action: 'reject', port: ['853']),
    ],
    RouteRulePreset.blockLoopback => [
      // FlClash also adds a TUN-only DoT clause; blockDot is the global
      // version of that rule, so it is not duplicated here.
      _rule(
        name: 'Block loopback',
        action: 'reject',
        ipCidr: ['127.0.0.0/8', '0.0.0.0/32', '::1/128', '::/128'],
      ),
    ],
    RouteRulePreset.lanDirect => [
      _rule(name: 'Private domains', ruleSet: ['geosite-private']),
      _rule(name: 'Private IPs', ipIsPrivate: true),
    ],
    RouteRulePreset.systemServicesDirect => [
      _rule(name: 'Apple direct', ruleSet: ['geosite-apple']),
      _rule(name: 'Microsoft direct', ruleSet: ['geosite-microsoft']),
    ],
    RouteRulePreset.bittorrentDirect => [
      _rule(
        name: 'Public trackers',
        ruleSet: ['geosite-category-public-tracker'],
      ),
      _rule(name: 'Private trackers', ruleSet: ['geosite-category-pt']),
    ],
  };
}

Json _rule({
  String? name,
  String action = 'route',
  int outboundId = -2,
  String? protocol,
  String? network,
  List<String>? port,
  List<String>? ipCidr,
  List<String>? ruleSet,
  bool ipIsPrivate = false,
  bool drop = false,
}) {
  final rule = <String, dynamic>{
    'name': name ?? '',
    'type': 'custom',
    'disabled': false,
    'action': action,
  };
  if (action == 'route') rule['outbound_id'] = outboundId;
  if (protocol != null) rule['protocol'] = protocol;
  if (network != null) rule['network'] = network;
  if (port != null) rule['port'] = port;
  if (ipCidr != null) rule['ip_cidr'] = ipCidr;
  if (ruleSet != null) rule['rule_set'] = ruleSet;
  if (ipIsPrivate) rule['ip_is_private'] = true;
  if (drop) rule['reject_method'] = 'drop';
  return rule;
}

/// A one-line description of one preset rule: name, conditions and action.
/// The preset sheet shows this under the preset so the bundled routing is
/// readable before it is added.
String presetRuleDetail(Json rule) {
  final conditions = <String>[];
  final protocol = rule['protocol']?.toString() ?? '';
  if (protocol.isNotEmpty) conditions.add('protocol=$protocol');
  if (rule['ip_is_private'] == true) conditions.add('ip_is_private');
  final network = rule['network']?.toString() ?? '';
  if (network.isNotEmpty) conditions.add('network=$network');
  final ports = (rule['port'] as List?)?.cast<String>() ?? const <String>[];
  if (ports.isNotEmpty) conditions.add('port=${ports.join('/')}');
  final ruleSets =
      (rule['rule_set'] as List?)?.cast<String>() ?? const <String>[];
  if (ruleSets.isNotEmpty) conditions.add('rule_set=${ruleSets.join(',')}');
  final name = rule['name']?.toString() ?? '';
  return [
    if (name.isNotEmpty) name,
    if (conditions.isNotEmpty) conditions.join(', '),
    ruleActionText(rule),
  ].join(' · ');
}

/// The quick-action sheet: each preset shows every rule it would add, and the
/// app-bar confirmation only appears once something is selected. Selections
/// expand in [RouteRulePreset.values] order, so a multi-preset add is
/// deterministic (FlClash's sheet behaves the same way).
class RouteRulePresetSheet extends StatefulWidget {
  const RouteRulePresetSheet({super.key});

  @override
  State<RouteRulePresetSheet> createState() => _RouteRulePresetSheetState();
}

class _RouteRulePresetSheetState extends State<RouteRulePresetSheet> {
  final _selected = <RouteRulePreset>{};

  void _confirm() {
    final rules = [
      for (final preset in RouteRulePreset.values)
        if (_selected.contains(preset)) ...preset.rules(),
    ];
    Navigator.pop(context, rules);
  }

  @override
  Widget build(BuildContext context) {
    final detailStyle = AppTextStyle.caption1
        .of(context)
        .copyWith(
          fontFamily: 'JetBrainsMono',
          fontSize: 13,
          color: context.colorScheme.tertiary,
        );
    return BoxPage(
      title: 'Quick actions',
      confirmationAction: _selected.isEmpty
          ? null
          : IconButtonData(
              glyph: AppGlyphs.check,
              tooltip: context.tr('Add'),
              onPressed: _confirm,
            ),
      children: [
        generateSection(
          items: [
            for (final preset in RouteRulePreset.values)
              ListItem.checkbox(
                leading: GlyphIcon(preset.glyph),
                value: _selected.contains(preset),
                title: Text(context.tr(preset.label)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final rule in preset.rules())
                      Text(
                        presetRuleDetail(rule),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: detailStyle,
                      ),
                  ],
                ),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _selected.add(preset);
                  } else {
                    _selected.remove(preset);
                  }
                }),
              ),
          ],
          footer: context.tr(
            'Selected presets are applied ahead of the policy rules.',
          ),
        ),
      ],
    );
  }
}
