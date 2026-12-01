import '../widgets.dart';
import 'route_texts.dart';

/// The preset rules bundled from the converted Yixuan sing-box template.
///
/// This mirrors `buildScript/routeprofiles/templates/Split_CN_Direct.json` in
/// Flrone's rule shape: private/CN traffic goes direct, AI/Telegram/foreign
/// sets go through the proxy selector, and ads and YouTube QUIC are rejected.
/// The template's two `clash_mode` rules are not carried over: the route store
/// has no clash-mode field and the app's outbound-mode switch owns that
/// decision. Keep the two files in sync when the routing policy moves.
enum RouteRulePreset {
  yixuanSplit(AppGlyphs.rules);

  const RouteRulePreset(this.glyph);

  final Glyph glyph;

  String get label => switch (this) {
    RouteRulePreset.yixuanSplit => 'Yixuan split',
  };

  String get detail => switch (this) {
    RouteRulePreset.yixuanSplit => 'Private/CN direct; AI/Telegram/foreign proxy; ads and YouTube QUIC rejected',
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

/// The preset picker: the preset row selects it, and the full rule list is
/// shown below so the policy is inspectable before it is appended.
class RouteRulePresetDialog extends StatefulWidget {
  const RouteRulePresetDialog({super.key});

  @override
  State<RouteRulePresetDialog> createState() => _RouteRulePresetDialogState();
}

class _RouteRulePresetDialogState extends State<RouteRulePresetDialog> {
  final _selected = <RouteRulePreset>{};

  @override
  Widget build(BuildContext context) {
    final rules = [
      for (final preset in RouteRulePreset.values)
        if (_selected.contains(preset)) ...preset.rules(),
    ];
    final preview = RouteRulePreset.yixuanSplit.rules();
    return AlertDialog(
      hasFields: true,
      title: context.tr('Preset rules'),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(context.tr('Cancel')),
        ),
        TextButton(
          onPressed: _selected.isEmpty
              ? null
              : () => Navigator.pop(context, rules),
          child: Text(context.tr('Add')),
        ),
      ],
      child: SizedBox(
        width: double.maxFinite,
        height: MediaQuery.sizeOf(context).height * 0.55,
        child: ListView(
          children: [
            for (final preset in RouteRulePreset.values)
              ListItem.checkbox(
                leading: GlyphIcon(preset.glyph),
                value: _selected.contains(preset),
                title: Text(context.tr(preset.label)),
                subtitle: Text(
                  context.tr(preset.detail),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTextStyle.caption1
                      .of(context)
                      .copyWith(fontFamily: 'JetBrainsMono', fontSize: 13),
                ),
                onChanged: (value) => setState(() {
                  if (value == true) {
                    _selected.add(preset);
                  } else {
                    _selected.remove(preset);
                  }
                }),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                '${context.tr('Rules')} (${preview.length})',
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            for (final (index, rule) in preview.indexed)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 5,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 24,
                      child: Text(
                        '${index + 1}.',
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 13,
                            ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        presetRuleDetail(rule),
                        style: AppTextStyle.caption1
                            .of(context)
                            .copyWith(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 13,
                            ),
                      ),
                    ),
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: Text(
                context.tr('Selected presets append their rules to the list.'),
                style: AppTextStyle.caption1.of(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
