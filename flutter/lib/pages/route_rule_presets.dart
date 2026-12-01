import '../widgets.dart';

/// The preset rules bundled from the converted Yixuan sing-box template.
///
/// This mirrors `buildScript/routeprofiles/templates/Split_CN_Direct.json` in
/// Flrone's rule shape: private/CN traffic goes direct, AI/Telegram/foreign
/// sets go through the proxy selector, and ads and YouTube QUIC are rejected.
/// Keep the two in sync when the routing policy moves.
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
      _rule(action: 'hijack-dns', protocol: 'dns'),
      _rule(ipIsPrivate: true),
      _rule(ruleSet: ['geosite-private']),
      _rule(outboundId: -1, clashMode: 'Global'),
      _rule(outboundId: -2, clashMode: 'Direct'),
      _rule(action: 'reject', ruleSet: ['geosite-category-ads-all']),
      _rule(
        action: 'reject',
        network: 'udp',
        port: ['443'],
        ruleSet: ['geosite-youtube'],
      ),
      _rule(outboundId: -1, ruleSet: ['geosite-category-ai-!cn']),
      _rule(outboundId: -1, ruleSet: ['geosite-telegram', 'geoip-telegram']),
      _rule(
        outboundId: -1,
        ruleSet: [
          'geosite-github',
          'geosite-twitter',
          'geosite-youtube',
          'geosite-google',
          'geosite-gfw',
        ],
      ),
      _rule(ruleSet: ['geosite-cn', 'geosite-geolocation-cn', 'geoip-cn']),
    ],
  };
}

Json _rule({
  String action = 'route',
  int outboundId = -2,
  String? protocol,
  String? network,
  List<String>? port,
  List<String>? ipCidr,
  List<String>? ruleSet,
  String? clashMode,
  bool ipIsPrivate = false,
  bool drop = false,
}) {
  final rule = <String, dynamic>{
    'name': '',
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
  if (clashMode != null) rule['clash_mode'] = clashMode;
  if (ipIsPrivate) rule['ip_is_private'] = true;
  if (drop) rule['reject_method'] = 'drop';
  return rule;
}

/// FlClash's rule-preset sheet: tick any number of presets, confirm, and the
/// caller appends every selected preset's rules in the enum's order.
class RouteRulePresetSheet extends StatefulWidget {
  const RouteRulePresetSheet({super.key});

  @override
  State<RouteRulePresetSheet> createState() => _RouteRulePresetSheetState();
}

class _RouteRulePresetSheetState extends State<RouteRulePresetSheet> {
  final _selected = <RouteRulePreset>{};

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Preset rules',
    confirmationAction: IconButtonData(
      glyph: AppGlyphs.check,
      tooltip: context.tr('Add'),
      onPressed: _selected.isEmpty
          ? null
          : () => Navigator.pop(context, [
              for (final preset in RouteRulePreset.values)
                if (_selected.contains(preset)) ...preset.rules(),
            ]),
    ),
    children: [
      generateSection(
        items: [
          for (final preset in RouteRulePreset.values)
            ListItem(
              leading: GlyphIcon(preset.glyph),
              title: Text(context.tr(preset.label)),
              subtitle: Text(
                context.tr(preset.detail),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTextStyle.caption1
                    .of(context)
                    .copyWith(fontFamily: 'JetBrainsMono', fontSize: 12),
              ),
              trailing: _selected.contains(preset)
                  ? const SelectionCheck()
                  : null,
              onTap: () => setState(() {
                if (!_selected.add(preset)) _selected.remove(preset);
              }),
            ),
        ],
        footer: context.tr('Selected presets append their rules to the list.'),
      ),
    ],
  );
}
