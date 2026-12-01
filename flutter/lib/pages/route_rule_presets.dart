import '../widgets.dart';

/// The quick-action rules FlClash's rule screen offers. Each preset expands to
/// one or more rules in the editor's flat map shape; the conditions and targets
/// use Flrone's route-rule fields, and every rule-set tag is bett-rules.
enum RouteRulePreset {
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
    RouteRulePreset.blockQuic => 'Block QUIC',
    RouteRulePreset.blockStun => 'Block STUN',
    RouteRulePreset.blockDot => 'Block DoT',
    RouteRulePreset.blockLoopback => 'Block loopback',
    RouteRulePreset.lanDirect => 'LAN direct',
    RouteRulePreset.systemServicesDirect => 'Apple/Microsoft direct',
    RouteRulePreset.bittorrentDirect => 'BitTorrent direct',
  };

  String get detail => switch (this) {
    RouteRulePreset.blockQuic => 'UDP 443 → reject (drop)',
    RouteRulePreset.blockStun => 'UDP 3478 and 19302 → reject (drop)',
    RouteRulePreset.blockDot => 'Port 853 → reject',
    RouteRulePreset.blockLoopback => 'Loopback addresses → reject',
    RouteRulePreset.lanDirect => 'Private domains and IPs → direct',
    RouteRulePreset.systemServicesDirect =>
      'Apple and Microsoft services → direct',
    RouteRulePreset.bittorrentDirect => 'Public trackers and PT → direct',
  };

  List<Json> rules() => switch (this) {
    RouteRulePreset.blockQuic => [
      _rule(action: 'reject', network: 'udp', port: ['443'], drop: true),
    ],
    RouteRulePreset.blockStun => [
      _rule(
        action: 'reject',
        network: 'udp',
        port: ['3478', '19302'],
        drop: true,
      ),
    ],
    RouteRulePreset.blockDot => [
      _rule(action: 'reject', port: ['853']),
    ],
    RouteRulePreset.blockLoopback => [
      _rule(
        action: 'reject',
        ipCidr: ['127.0.0.0/8', '0.0.0.0/32', '::1/128', '::/128'],
      ),
    ],
    RouteRulePreset.lanDirect => [
      _rule(ruleSet: ['geosite-private']),
      _rule(ipIsPrivate: true),
    ],
    RouteRulePreset.systemServicesDirect => [
      _rule(ruleSet: ['geosite-apple', 'geosite-microsoft']),
    ],
    RouteRulePreset.bittorrentDirect => [
      _rule(
        ruleSet: ['geosite-category-public-tracker', 'geosite-category-pt'],
      ),
    ],
  };
}

Json _rule({
  String action = 'route',
  int outboundId = -2,
  String? network,
  List<String>? port,
  List<String>? ipCidr,
  List<String>? ruleSet,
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
  if (network != null) rule['network'] = network;
  if (port != null) rule['port'] = port;
  if (ipCidr != null) rule['ip_cidr'] = ipCidr;
  if (ruleSet != null) rule['rule_set'] = ruleSet;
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
