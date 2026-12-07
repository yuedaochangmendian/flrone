import '../widgets.dart';
import 'route_texts.dart';

/// The preset rules the routing page's quick actions offer.
///
/// `yixuanSplit` mirrors `buildScript/routeprofiles/templates/Split_CN_Direct.json`
/// in Flrone's rule shape: private/CN traffic (including the CN branches of Apple,
/// Microsoft, Nvidia, Synology and Steam) goes direct, foreign and AI sets go
/// through the proxy selector, and the rest falls to the route final. The policy
/// is the minimal domestic/foreign split analysed from AIsouler/MyClash's
/// `Script/Script.js`; the template's `clash_mode` rules are not carried over
/// because the route store has no clash-mode field and the app's outbound-mode
/// switch owns that decision. Keep the two files in sync when the policy moves.
///
/// The other three mirror the FlClash `RulePreset` quick actions that need no
/// field sing-box lacks: FlClash's STUN/DoT/Apple/Microsoft/BitTorrent entries
/// were removed. FlClash's `no-resolve` and `process-name-regex` clauses also
/// have no sing-box equivalent here.
enum RouteRulePreset {
  yixuanSplit(AppGlyphs.rules),
  blockQuic(AppGlyphs.block),
  blockLoopback(AppGlyphs.sync),
  lanDirect(AppGlyphs.wifi);

  const RouteRulePreset(this.glyph);

  final Glyph glyph;

  String get label => switch (this) {
    RouteRulePreset.yixuanSplit => 'Private/CN split',
    RouteRulePreset.blockQuic => 'Block QUIC',
    RouteRulePreset.blockLoopback => 'Prevent proxy loopback',
    RouteRulePreset.lanDirect => 'LAN direct',
  };

  List<Json> rules() => switch (this) {
    RouteRulePreset.yixuanSplit => [
      _rule(name: 'DNS', action: 'hijack-dns', protocol: 'dns'),
      // QUIC over UDP/443 stalls many exits (and Play downloads) while TCP works;
      // dropping it up front is what made latency tests reliable again.
      _rule(
        name: 'Block QUIC',
        action: 'reject',
        network: 'udp',
        port: ['443'],
        drop: true,
      ),
      _rule(name: 'Private IPs', ipIsPrivate: true),
      _rule(name: 'Private domains', ruleSet: ['geosite-private']),
      _rule(name: 'Resolve', action: 'resolve'),
      _rule(
        name: 'China',
        ruleSet: [
          'geosite-cn',
          'geosite-geolocation-cn',
          'geosite-apple-cn',
          'geosite-microsoft@cn',
          'geosite-nvidia@cn',
          'geosite-synology@cn',
          'geosite-steam@cn',
          'geoip-cn',
        ],
      ),
      _rule(
        name: 'Foreign',
        outboundId: -1,
        ruleSet: ['geosite-geolocation-!cn'],
      ),
      _rule(name: 'AI', outboundId: -1, ruleSet: ['geosite-category-ai-!cn']),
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
    RouteRulePreset.blockLoopback => [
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
