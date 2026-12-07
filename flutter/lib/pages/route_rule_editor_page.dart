// One route rule, Throne for Android's RouteRuleActivity: the well-known fields
// on top, everything else in a collapsed "Advanced" group, and the action-driven
// visibility the native form applies (a reject rule has a reject method, a route
// rule has an outbound, a sniff rule has sniffers).
//
// The field set is RouteRule.kt's: 45 members. `type` and `disabled` are row
// metadata (the simple-address family decides some fixed actions), the rest are
// conditions and options.
//
// Wire spelling
// -------------
// The kernel echoes a rule with both its column names (`domain_json`) and, for
// five conditions, the short name (`domain`). A save that sent both could land
// either spelling depending on map iteration, so this page canonicalises: reads
// take the column name first and the short name second, writes emit the column
// names only. Every other key the wire carried is preserved untouched, which is
// what keeps a rule the editor cannot represent alive across an edit of its
// neighbour.

import 'dart:async';

import '../widgets.dart';
import 'route_texts.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// One rule from the wire (`routeRules`) into the editor's flat map.
Json ruleFromWire(Json wire) {
  final rule = <String, dynamic>{
    'name': wire['name']?.toString() ?? '',
    'type': wire['type']?.toString() ?? 'custom',
    'disabled': wire['disabled'] == true,
    'action': wire['action']?.toString() ?? 'route',
    'outbound_id': (wire['outbound_id'] as num?)?.toInt() ?? -2,
  };
  for (final key in ruleStringFields) {
    rule[key] = wire[key]?.toString() ?? '';
  }
  for (final key in ruleListFields) {
    final values = key == 'sniffers'
        ? wire['sniffers_json'] ?? wire['sniffers'] ?? wire['sniffer']
        : wire['${key}_json'] ?? wire[key];
    rule[key] = _strings(values);
  }
  for (final key in ruleBoolFields) {
    rule[key] = wire[key] == true;
  }
  // Keys this build has no editor for survive the round trip.
  for (final entry in wire.entries) {
    if (rule.containsKey(entry.key) ||
        entry.key.endsWith('_json') ||
        entry.key == 'sniffer') {
      continue;
    }
    rule[entry.key] = entry.value;
  }
  return rule;
}

/// The editor's flat map back to the kernel's rule shape: the column names the
/// store marshals, plus the metadata fields.
///
/// Every field the editor owns is spelled out, empty included. The kernel's
/// `ruleRowFromWire` copies each column the payload does *not* send from the row
/// already stored (`preserve`), so an omitted key means "keep what is there":
/// leaving a cleared condition out would make it unclearable — the editor shows
/// nothing, the store keeps the value, and the next load brings it back. `[]`,
/// `''` and `false` are what a cleared field sends.
Json ruleToWire(Json rule) {
  final wire = <String, dynamic>{
    'name': rule['name']?.toString() ?? '',
    'type': rule['type']?.toString() ?? 'custom',
    'disabled': rule['disabled'] == true,
    'action': rule['action']?.toString() ?? 'route',
    'outbound_id': (rule['outbound_id'] as num?)?.toInt() ?? -2,
  };
  for (final key in ruleStringFields) {
    wire[key] = rule[key]?.toString().trim() ?? '';
  }
  for (final key in ruleListFields) {
    wire['${key}_json'] = _strings(rule[key]);
  }
  // The kernel's emitted name for the sniff action's list is `sniffer`; keep it
  // beside the stored `sniffers_json` column so a save carries both spellings.
  wire['sniffer'] = ruleSniffers(rule);
  for (final key in ruleBoolFields) {
    wire[key] = rule[key] == true;
  }
  for (final entry in rule.entries) {
    if (wire.containsKey(entry.key) ||
        ruleStringFields.contains(entry.key) ||
        ruleListFields.contains(entry.key) ||
        ruleBoolFields.contains(entry.key)) {
      continue;
    }
    wire[entry.key] = entry.value;
  }
  return wire;
}

/// `RouteRule.STRING_FIELDS`.
const ruleStringFields = [
  'ip_version',
  'network',
  'protocol',
  'reject_method',
  'override_address',
  'override_port',
  'tls_fragment_fallback_delay',
  'tls_spoof',
  'tls_spoof_method',
  'strategy',
];

/// `RouteRule.LIST_FIELDS`.
const ruleListFields = [
  'inbound',
  'domain',
  'domain_suffix',
  'domain_keyword',
  'domain_regex',
  'source_ip_cidr',
  'ip_cidr',
  'source_port',
  'source_port_range',
  'port',
  'port_range',
  'process_name',
  'process_path',
  'process_path_regex',
  'package_name',
  'package_name_regex',
  'network_type',
  'wifi_ssid',
  'wifi_bssid',
  'rule_set',
  'sniffers',
];

/// `RouteRule.BOOL_FIELDS`.
const ruleBoolFields = [
  'source_ip_is_private',
  'ip_is_private',
  'tls_fragment',
  'tls_record_fragment',
  'invert',
  'no_drop',
  'sniff_override_dest',
  'network_is_expensive',
];

List<String> _strings(Object? value) {
  if (value is List) {
    return [for (final item in value) item.toString().trim()]
        .where((item) => item.isNotEmpty)
        .toList();
  }
  final text = value?.toString().trim() ?? '';
  if (text.isEmpty) return <String>[];
  // A hand-typed value may carry one per line or a comma-separated list.
  return text
      .split(RegExp(r'[\n,]'))
      .map((item) => item.trim())
      .where((item) => item.isNotEmpty)
      .toList();
}

/// The fixed match targets (`OutboundIds`): proxy, direct, block, WARP bypass.
const routeRuleTargets = [
  (-1, 'Proxy'),
  (-2, 'Direct'),
  (-3, 'Block'),
  (-5, 'WARP bypass'),
];

/// The rule's own page. [initial] is the editor-shaped rule (see [ruleFromWire]);
/// the page answers the edited rule, or `null` on dismissal. Delete answers
/// [RouteRuleEditorResult.deleted] through the same result.
class RouteRuleEditorPage extends ConsumerStatefulWidget {
  const RouteRuleEditorPage({
    super.key,
    required this.initial,
    this.isNew = false,
  });

  final Json initial;
  final bool isNew;

  @override
  ConsumerState<RouteRuleEditorPage> createState() =>
      _RouteRuleEditorPageState();
}

/// What the rule page answers: an edited rule, or the request to delete it.
class RouteRuleEditorResult {
  const RouteRuleEditorResult.rule(this.rule) : deleted = false;
  const RouteRuleEditorResult.deleted() : rule = null, deleted = true;

  final Json? rule;
  final bool deleted;
}

class _RouteRuleEditorPageState extends ConsumerState<RouteRuleEditorPage> {
  late Json _rule = {...widget.initial};
  late final Json _initialWire;
  bool _advanced = false;
  RuleFieldIssue? _fieldIssue;
  final _listControllers = <String, TextEditingController>{};

  @override
  void initState() {
    super.initState();
    _initialWire = ruleToWire(widget.initial);
    _advanced = _hasAdvancedValues;
  }

  @override
  void dispose() {
    for (final controller in _listControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  /// A rule that already fills an advanced field opens with the group expanded:
  /// hiding the value of a rule that carries it would read as a lost edit.
  bool get _hasAdvancedValues =>
      const [
        'domain_keyword',
        'domain_regex',
        'ip_is_private',
        'source_ip_cidr',
        'source_ip_is_private',
        'port',
        'port_range',
        'source_port',
        'source_port_range',
        'invert',
        'override_address',
        'override_port',
        'tls_fragment',
        'tls_record_fragment',
        'no_drop',
        'package_name_regex',
        'process_name',
        'process_path',
        'process_path_regex',
        'network_is_expensive',
        'wifi_ssid',
        'wifi_bssid',
        'tls_spoof',
        'tls_spoof_method',
        'sniffers',
      ].any((key) {
        final value = _rule[key];
        return value is List
            ? value.isNotEmpty
            : value != null && value != false && '$value'.isNotEmpty;
      });

  String get _action => _rule['action']?.toString() ?? 'route';

  bool get _routes =>
      _action == 'route' || _action == 'bypass' || _action == 'route-options';

  /// Whether the draft differs from the rule the page opened with.
  bool get _dirty => !_sameJson(_initialWire, ruleToWire(_rule));

  /// Structural equality: a field set back to its original value is not a
  /// pending edit, and a rebuilt map/list order must not masquerade as one.
  static bool _sameJson(Object? a, Object? b) {
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final entry in a.entries) {
        if (!b.containsKey(entry.key) ||
            !_sameJson(entry.value, b[entry.key])) {
          return false;
        }
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_sameJson(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }

  void _set(String key, Object? value) {
    setState(() {
      if (value == null) {
        _rule.remove(key);
      } else {
        _rule[key] = value;
      }
      // Clear a stale error once the offending field is edited; the next save
      // recomputes it from scratch either way.
      if (_fieldIssue?.field == key) _fieldIssue = null;
    });
  }

  Future<void> _pickEnum(String key, String title) async {
    final current = _rule[key]?.toString() ?? '';
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr(title),
      options: [
        for (final option in ruleEnumOptions(key, current))
          (option.value, context.tr(option.label)),
      ],
      selected: current,
    );
    if (picked == null || !mounted) return;
    setState(() => _rule = ruleEnumApply(_rule, key, picked));
  }

  Future<void> _pickOutbound() async {
    final current = (_rule['outbound_id'] as num?)?.toInt() ?? -2;
    final options = <(int, String)>[
      for (final (id, label) in routeRuleTargets) (id, context.tr(label)),
    ];
    // The server profiles are a real target too: their tags resolve through the
    // group catalog, and the kernel stores the id.
    try {
      for (final node in await ref.read(boxControllerProvider).groupNodes()) {
        final id = (node['id'] as num?)?.toInt() ?? 0;
        final tag = node['tag']?.toString() ?? '';
        if (id > 0 && tag.isNotEmpty) options.add((id, tag));
      }
    } catch (_) {
      // No catalog (the API is off): the four fixed targets still stand.
    }
    if (!mounted) return;
    final picked = await showOptionSheet<int>(
      context: context,
      title: context.tr('Outbound'),
      options: options,
      selected: current,
    );
    if (picked != null && mounted) _set('outbound_id', picked);
  }

  Future<void> _editLines(String key, String title) async {
    final hint = ruleFieldHint(context, key);
    final initial = _strings(_rule[key]).join('\n');
    final text = await showAppDialog<String>(
      context,
      child: _LinesDialog(
        title: context.tr(title),
        hint: hint,
        initial: initial,
      ),
    );
    if (text == null || !mounted) return;
    final values = text
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    _set(key, values.isEmpty ? null : values);
  }

  /// The rule-set picker: a search over the installed catalog, with the sets
  /// already on this rule in their own section and the catalog paged below. It
  /// lists what the catalog answers; whether a URL is safe to download is the
  /// core's call.
  Future<void> _pickRuleSets() async {
    final picked = await openForm<List<String>>(
      context,
      _RuleSetPickerPage(initial: _strings(_rule['rule_set'])),
    );
    if (picked == null || !mounted) return;
    _set('rule_set', picked.isEmpty ? null : picked);
  }

  Future<void> _pickSniffers() async {
    final picked = await openForm<List<String>>(
      context,
      _SnifferPickerPage(initial: ruleSniffers(_rule)),
    );
    if (picked == null || !mounted) return;
    _set('sniffers', picked.isEmpty ? null : picked);
  }

  void _toggleTLSSpoof(bool enabled) {
    final value = ruleTLSSpoofApply(_rule, enabled)['tls_spoof'];
    _set('tls_spoof', value);
  }

  Future<void> _pickTLSSpoofMethod() async {
    const custom = '__custom_tls_spoof_method__';
    final current = _rule['tls_spoof_method']?.toString().trim() ?? '';
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('TLS spoof method'),
      options: [
        for (final method in ruleTLSSpoofMethodChoices(current))
          (method, method),
        (custom, context.tr('Custom')),
      ],
      selected: current,
    );
    if (picked == null || !mounted) return;
    if (picked == custom) {
      final entered = await showAppDialog<String>(
        context,
        child: InputDialog(
          title: context.tr('TLS spoof method'),
          value: current,
        ),
      );
      if (entered == null || !mounted) return;
      final method = entered.trim();
      _set('tls_spoof_method', method.isEmpty ? null : method);
      return;
    }
    _set('tls_spoof_method', picked);
  }

  void _save() {
    // Validate the fields as typed, before any mutation or navigation. On
    // failure the rule map is left untouched and the offending field is named
    // in the inline error line below the toolbar.
    final issue = validateRuleFields(_rule);
    if (issue != null) {
      setState(() => _fieldIssue = issue);
      return;
    }
    // The Name row writes the edit straight into `_rule['name']`; a stale
    // `_name.text` here (captured on entry) used to overwrite the rename on
    // save, silently dropping it.
    final rule = <String, dynamic>{..._rule};
    if ((rule['action']?.toString() ?? 'route') != 'reject') {
      rule.remove('reject_method');
      rule.remove('no_drop');
    } else {
      rule.remove('outbound_id');
    }
    Navigator.pop(context, RouteRuleEditorResult.rule(rule));
  }

  @override
  Widget build(BuildContext context) {
    return BoxEditGuard(
      dirty: _dirty,
      child: Scaffold(
      title: context.tr(widget.isNew ? 'Add rule' : 'Edit rule'),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: _save,
      ),
      iconActions: [
        if (!widget.isNew)
          IconButtonData(
            glyph: AppGlyphs.delete,
            tooltip: context.tr('Delete'),
            onPressed: () =>
                Navigator.pop(context, const RouteRuleEditorResult.deleted()),
          ),
      ],
      body: ListView(
        // The first child is a titled section, whose header carries its own
        // top gap; sectionsTopPadding keeps that from doubling the page inset.
        padding: boxPagePadding(context)
            .copyWith(top: context.sectionsTopPadding),
        children: [
          // Kept at a stable index so failing validation never changes the
          // identity of the sections below it (and their scroll position).
          if (_fieldIssue != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _fieldIssue!.describe(context.tr),
                  key: const Key('route-rule-field-error'),
                  style: context.listCaptionStyle.copyWith(
                    color: context.colorScheme.error,
                  ),
                ),
              ),
            ),
          generateSection(
            title: context.tr('Rule'),
            items: [
              ListItem.toggle(
                title: Text(context.tr('Enabled')),
                subtitle: Text(
                  context.tr(
                    'A disabled rule stays in the list but does not match.',
                  ),
                ),
                value: _rule['disabled'] != true,
                onChanged: (value) => _set('disabled', value ? null : true),
              ),
              ListItem(
                title: Text(
                  context.tr('Name'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: MediaQuery.sizeOf(context).width * .45,
                  ),
                  child: TooltipText(
                    text: Text(
                      _rule['name']?.toString() ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.end,
                      style: context.listValueStyle,
                    ),
                  ),
                ),
                onTap: () async {
                  final edited = await showAppDialog<String>(
                    context,
                    child: InputDialog(
                      title: context.tr('Name'),
                      value: _rule['name']?.toString() ?? '',
                    ),
                  );
                  if (edited != null) _set('name', edited);
                },
              ),
              ListItem(
                title: Text(context.tr('Action')),
                trailing: Text(
                  context.tr(ruleEnumLabel('action', _action)),
                  style: context.listValueStyle,
                ),
                onTap: () => _pickEnum('action', 'Action'),
              ),
              if (_routes)
                ListItem(
                  title: Text(context.tr('Outbound')),
                  trailing: Text(
                    _outboundLabel(context),
                    style: context.listValueStyle,
                  ),
                  onTap: _pickOutbound,
                ),
              if (_action == 'reject')
                ListItem(
                  title: Text(context.tr('Reject method')),
                  trailing: Text(
                    context.tr(
                      ruleEnumLabel(
                        'reject_method',
                        _rule['reject_method']?.toString() ?? '',
                      ),
                    ),
                    style: context.listValueStyle,
                  ),
                  onTap: () => _pickEnum('reject_method', 'Reject method'),
                ),
              if (_action == 'reject')
                ListItem.toggle(
                  title: Text(context.tr('Keep the connection open')),
                  value: _rule['no_drop'] == true,
                  onChanged: (value) => _set('no_drop', value),
                ),
              if (_action == 'resolve')
                ListItem(
                  title: Text(context.tr('Strategy')),
                  trailing: Text(
                    context.tr(
                      ruleEnumLabel(
                        'strategy',
                        _rule['strategy']?.toString() ?? '',
                      ),
                    ),
                    style: context.listValueStyle,
                  ),
                  onTap: () => _pickEnum('strategy', 'Strategy'),
                ),
              if (_action == 'sniff')
                ListItem(
                  key: const Key('route-rule-sniffers'),
                  title: Text(context.tr('Sniffers')),
                  subtitle: Text(ruleSniffers(_rule).join(', ')),
                  onTap: _pickSniffers,
                ),
              ListItem.toggle(
                title: Text(context.tr('Override the destination')),
                subtitle: Text(
                  context.tr(
                    'Use the sniffed host instead of the dialled one.',
                  ),
                ),
                value: _rule['sniff_override_dest'] == true,
                onChanged: (value) => _set('sniff_override_dest', value),
              ),
            ],
          ),
          generateSection(
            title: context.tr('Match'),
            items: [
              _linesRow('domain_suffix', 'Domain suffix'),
              _linesRow('domain', 'Domain'),
              _linesRow('ip_cidr', 'IP CIDR'),
              ListItem(
                title: Text(context.tr('Rule set')),
                subtitle: Text(_strings(_rule['rule_set']).join(', ')),
                onTap: _pickRuleSets,
              ),
              _linesRow('package_name', 'Apps'),
              ListItem(
                title: Text(context.tr('Network type')),
                subtitle: Text(_strings(_rule['network_type']).join(', ')),
                onTap: () => _pickNetworkTypes(),
              ),
            ],
          ),
          const SizedBox(height: 8),
          generateSection(
            items: [
              ListItem(
                leading: GlyphIcon(
                  _advanced ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
                ),
                title: Text(context.tr('Advanced')),
                subtitle: Text(
                  context.tr(
                    'Keywords, ports, protocols, TLS options and the WiFi conditions.',
                  ),
                ),
                onTap: () => setState(() => _advanced = !_advanced),
              ),
            ],
          ),
          if (_advanced) ...[
            generateSection(
              items: [
                _linesRow('domain_keyword', 'Domain keyword'),
                _linesRow('domain_regex', 'Domain regex'),
                ListItem.toggle(
                  title: Text(context.tr('Private IP')),
                  value: _rule['ip_is_private'] == true,
                  onChanged: (value) => _set('ip_is_private', value),
                ),
                _linesRow('source_ip_cidr', 'Source IP CIDR'),
                ListItem.toggle(
                  title: Text(context.tr('Private source IP')),
                  value: _rule['source_ip_is_private'] == true,
                  onChanged: (value) => _set('source_ip_is_private', value),
                ),
                _linesRow('port', 'Port'),
                _linesRow('port_range', 'Port range'),
                _linesRow('source_port', 'Source port'),
                _linesRow('source_port_range', 'Source port range'),
                ListItem(
                  title: Text(context.tr('Network')),
                  trailing: Text(
                    context.tr(
                      ruleEnumLabel(
                        'network',
                        _rule['network']?.toString() ?? '',
                      ),
                    ),
                    style: context.listValueStyle,
                  ),
                  onTap: () => _pickEnum('network', 'Network'),
                ),
                ListItem(
                  title: Text(context.tr('Protocol')),
                  trailing: Text(
                    context.tr(
                      ruleEnumLabel(
                        'protocol',
                        _rule['protocol']?.toString() ?? '',
                      ),
                    ),
                    style: context.listValueStyle,
                  ),
                  onTap: () => _pickEnum('protocol', 'Protocol'),
                ),
                ListItem(
                  title: Text(context.tr('IP version')),
                  trailing: Text(
                    context.tr(
                      ruleEnumLabel(
                        'ip_version',
                        _rule['ip_version']?.toString() ?? '',
                      ),
                    ),
                    style: context.listValueStyle,
                  ),
                  onTap: () => _pickEnum('ip_version', 'IP version'),
                ),
                _linesRow('inbound', 'Inbound'),
                ListItem.toggle(
                  title: Text(context.tr('Invert')),
                  subtitle: Text(
                    context.tr('Match what the conditions do NOT list.'),
                  ),
                  value: _rule['invert'] == true,
                  onChanged: (value) => _set('invert', value),
                ),
                if (_routes) ...[
                  ListItem.input(
                    title: Text(context.tr('Override address')),
                    dialogTitle: context.tr('Override address'),
                    value: _rule['override_address']?.toString() ?? '',
                    onChanged: (value) => _set('override_address', value),
                  ),
                  ListItem.input(
                    title: Text(context.tr('Override port')),
                    dialogTitle: context.tr('Override port'),
                    keyboardType: TextInputType.number,
                    value: _rule['override_port']?.toString() ?? '',
                    onChanged: (value) => _set('override_port', value),
                  ),
                  ListItem.toggle(
                    title: Text(context.tr('TLS fragment')),
                    value: _rule['tls_fragment'] == true,
                    onChanged: (value) => _set('tls_fragment', value),
                  ),
                  if (_rule['tls_fragment'] == true)
                    ListItem.input(
                      title: Text(context.tr('Fragment fallback delay')),
                      dialogTitle: context.tr('Fragment fallback delay'),
                      hintText: context.tr('e.g. 500ms'),
                      value:
                          _rule['tls_fragment_fallback_delay']?.toString() ??
                          '',
                      onChanged: (value) =>
                          _set('tls_fragment_fallback_delay', value),
                    ),
                  ListItem.toggle(
                    title: Text(context.tr('TLS record fragment')),
                    value: _rule['tls_record_fragment'] == true,
                    onChanged: (value) => _set('tls_record_fragment', value),
                  ),
                  ListItem.toggle(
                    key: const Key('route-rule-tls-spoof'),
                    title: Text(context.tr('TLS spoof')),
                    value: ruleTLSSpoofEnabled(_rule),
                    onChanged: _toggleTLSSpoof,
                  ),
                  if (ruleTLSSpoofEnabled(_rule))
                    ListItem(
                      key: const Key('route-rule-tls-spoof-method'),
                      title: Text(context.tr('TLS spoof method')),
                      subtitle: Text(
                        _rule['tls_spoof_method']?.toString().trim().isEmpty ?? true
                            ? context.tr('Not set')
                            : _rule['tls_spoof_method']!.toString(),
                      ),
                      onTap: _pickTLSSpoofMethod,
                    ),
                ],
                _linesRow('package_name_regex', 'Package name regex'),
                _linesRow('process_name', 'Process name'),
                _linesRow('process_path', 'Process path'),
                _linesRow('process_path_regex', 'Process path regex'),
                ListItem.toggle(
                  title: Text(context.tr('Metered network')),
                  value: _rule['network_is_expensive'] == true,
                  onChanged: (value) => _set('network_is_expensive', value),
                ),
                _linesRow('wifi_ssid', 'WiFi network name'),
                _linesRow('wifi_bssid', 'WiFi access point'),
              ],
            ),
          ],
        ],
      ),
      ),
    );
  }

  ListItem _linesRow(String key, String title) => ListItem(
    title: Text(context.tr(title)),
    subtitle: Text(_summaryOf(key)),
    onTap: () => _editLines(key, title),
  );

  String _summaryOf(String key) {
    final values = _strings(_rule[key]);
    if (values.isEmpty) return context.tr('Not set');
    return values.length == 1
        ? values.first
        : '${values.first} +${values.length - 1}';
  }

  String _outboundLabel(BuildContext context) {
    final id = (_rule['outbound_id'] as num?)?.toInt() ?? -2;
    for (final (targetId, label) in routeRuleTargets) {
      if (targetId == id) return context.tr(label);
    }
    return id > 0 ? context.tr('Server') : outboundToken(id);
  }

  Future<void> _pickNetworkTypes() async {
    const values = ['wifi', 'cellular', 'ethernet', 'other'];
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Network type'),
      options: [for (final value in values) (value, value)],
      selected: _strings(_rule['network_type']).firstOrNull,
    );
    if (picked == null || !mounted) return;
    final current = _strings(_rule['network_type']);
    if (current.contains(picked)) {
      current.remove(picked);
    } else {
      current.add(picked);
    }
    _set('network_type', current.isEmpty ? null : current);
  }
}

/// The kernel's sniffer protocols as a Prism checkbox sheet. Unknown values
/// already on the rule stay at the bottom, so opening an older rule cannot
/// silently drop a protocol this build's presets do not list.
class _SnifferPickerPage extends StatefulWidget {
  const _SnifferPickerPage({required this.initial});

  final List<String> initial;

  @override
  State<_SnifferPickerPage> createState() => _SnifferPickerPageState();
}

class _SnifferPickerPageState extends State<_SnifferPickerPage> {
  final _selected = <String>{};

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.initial.where((value) => value.isNotEmpty));
  }

  bool get _dirty {
    final initial = widget.initial.toSet();
    return _selected.length != initial.length ||
        !_selected.every(initial.contains);
  }

  List<String> get _ordered {
    final choices = ruleSnifferChoices(_selected);
    return [for (final value in choices) if (_selected.contains(value)) value];
  }

  void _toggle(String value, bool selected) {
    setState(() {
      if (selected) {
        _selected.add(value);
      } else {
        _selected.remove(value);
      }
    });
  }

  @override
  Widget build(BuildContext context) => BoxEditGuard(
        dirty: _dirty,
        child: Scaffold(
          title: context.tr('Sniffers'),
          confirmationAction: IconButtonData(
            glyph: AppGlyphs.check,
            tooltip: context.tr('Save'),
            onPressed: () => Navigator.pop(context, _ordered),
          ),
          body: ListView(
            padding: boxPagePadding(context)
                .copyWith(top: context.sectionsTopPadding),
            children: [
              generateSection(
                title: context.tr('Sniffers'),
                items: [
                  for (final value in ruleSnifferChoices(_selected))
                    ListItem.checkbox(
                      key: Key('route-rule-sniffer-$value'),
                      value: _selected.contains(value),
                      title: Text(value),
                      onChanged: (checked) => _toggle(value, checked == true),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
}

/// A multiline value editor: one value per line, monospace, no suggestions.
class _LinesDialog extends StatefulWidget {
  const _LinesDialog({
    required this.title,
    required this.hint,
    required this.initial,
  });

  final String title, hint, initial;

  @override
  State<_LinesDialog> createState() => _LinesDialogState();
}

class _LinesDialogState extends State<_LinesDialog> {
  late final _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    hasFields: true,
    title: widget.title,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(widget.hint, style: AppTextStyle.caption1.of(context)),
        ),
        TextField(
          key: const Key('route-rule-lines-field'),
          controller: _controller,
          minLines: 4,
          maxLines: 10,
          autocorrect: false,
          keyboardType: TextInputType.multiline,
          style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 13),
          decoration: const InputDecoration(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr('Cancel')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, _controller.text),
        child: Text(context.tr('Save')),
      ),
    ],
  );
}

/// The rule-set catalog picker: search the installed rule-set catalog (now a
/// pure-Dart read of `srslist.h`, ADR 0005 phase 3 — no `routes.ruleSets` channel)
/// and list its entries as-is. URL validity/download policy is the core's job;
/// this picker does not filter the catalog.
///
/// Prism's picker shape: a sheet page with the app-bar search field, the sets
/// already on the rule in their own section first, and the catalog below in
/// 50-entry pages that append as the reader scrolls to the end.
class _RuleSetPickerPage extends ConsumerStatefulWidget {
  const _RuleSetPickerPage({required this.initial});

  final List<String> initial;

  @override
  ConsumerState<_RuleSetPickerPage> createState() => _RuleSetPickerPageState();
}

class _RuleSetPickerPageState extends ConsumerState<_RuleSetPickerPage> {
  static const _pageSize = 50;

  final _selected = <String>{};

  /// URLs learned from the catalog pages, so a selected row can show its URL
  /// once its entry has been loaded (the initial pick may predate this open).
  final _knownUrls = <String, String>{};

  final _scroll = ScrollController();
  final _entries = <Json>[];
  String _query = '';
  int _matched = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  String? _moreError;

  /// Bumped on every reset so a slow page cannot land after a newer search.
  int _generation = 0;

  bool get _hasMore => _entries.length < _matched;

  /// The picker commits only on Save; closing with a changed selection must
  /// not silently drop it.
  bool get _dirty {
    final initial = widget.initial.toSet();
    return _selected.length != initial.length ||
        !_selected.every(initial.contains);
  }

  @override
  void initState() {
    super.initState();
    _selected.addAll(widget.initial);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    if (!reset &&
        (_loading || _loadingMore || !_hasMore || _moreError != null)) {
      return;
    }
    final generation = reset ? ++_generation : _generation;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
        _moreError = null;
        _entries.clear();
      } else {
        _loadingMore = true;
      }
    });
    try {
      final answer = json(
        await ref
            .read(boxControllerProvider)
            .routeRuleSets(
              _query,
              _pageSize,
              offset: reset ? 0 : _entries.length,
            ),
      );
      if (!mounted || generation != _generation) return;
      final page = rows(answer['entries']);
      setState(() {
        for (final entry in page) {
          final name = entry['name']?.toString() ?? '';
          final url = entry['url']?.toString() ?? '';
          if (name.isNotEmpty) _knownUrls[name] = url;
        }
        _entries.addAll(page);
        _matched = (answer['matched'] as num?)?.toInt() ?? _entries.length;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (reset) {
          _error = BoxController.describe(error);
        } else {
          _moreError = BoxController.describe(error);
        }
      });
    }
  }

  void _search(String query) {
    final next = query.trim();
    if (next == _query) return;
    _query = next;
    unawaited(_load(reset: true));
  }

  void _toggle(String name, bool value) {
    setState(() {
      if (value) {
        _selected.add(name);
      } else {
        _selected.remove(name);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final needle = _query.toLowerCase();
    final selected = [
      for (final name in _selected)
        if (needle.isEmpty || name.toLowerCase().contains(needle)) name,
    ];
    // A selected set lives in the top section only; toggling one back on makes
    // it reappear here because this filter is recomputed on every build.
    final results = [
      for (final entry in _entries)
        if (!_selected.contains(entry['name']?.toString() ?? '')) entry,
    ];
    return BoxEditGuard(
      dirty: _dirty,
      child: Scaffold(
      title: context.tr('Rule set'),
      searchState: AppBarSearchState(onSearch: _search),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: () => Navigator.pop(context, _selected.toList()),
      ),
      body: _loading
          ? const Center(child: ActivityIndicator.page())
          : _error != null
          ? ErrorState(_error!, retry: () => _load(reset: true))
          : NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.metrics.extentAfter < 400) {
                  unawaited(_load(reset: false));
                }
                return false;
              },
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      context.contentTopPadding,
                      16,
                      24 + context.bottomInset,
                    ),
                    sliver: SliverMainAxisGroup(
                      slivers: [
                        if (selected.isNotEmpty) ...[
                          SliverToBoxAdapter(
                            child: ListHeader(title: context.tr('Selected')),
                          ),
                          SliverPrismList(
                            itemCount: selected.length,
                            itemBuilder: (context, index) => _row(
                              context,
                              name: selected[index],
                              url: _knownUrls[selected[index]],
                              index: index,
                              count: selected.length,
                              checked: true,
                            ),
                          ),
                          const SliverToBoxAdapter(child: ListSectionGap()),
                        ],
                        SliverToBoxAdapter(
                          child: ListHeader(title: context.tr('All rule sets')),
                        ),
                        SliverPrismList(
                          itemCount: results.length + 1,
                          itemBuilder: (context, index) {
                            if (index == results.length) {
                              return _footer(context);
                            }
                            final entry = results[index];
                            return _row(
                              context,
                              name: entry['name']?.toString() ?? '',
                              url: entry['url']?.toString(),
                              index: index,
                              count: results.length,
                              checked: false,
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ),
    );
  }

  Widget _row(
    BuildContext context, {
    required String name,
    String? url,
    required int index,
    required int count,
    required bool checked,
  }) {
    final knownUrl = url == null || url.isEmpty ? null : url;
    return ItemPositionProvider(
      position: ItemPosition.get(index, count),
      child: ListItem.checkbox(
        value: checked,
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: knownUrl == null
            ? null
            : Text(knownUrl, maxLines: 1, overflow: TextOverflow.ellipsis),
        onChanged: (value) => _toggle(name, value == true),
      ),
    );
  }

  Widget _footer(BuildContext context) {
    if (_loadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(child: ActivityIndicator.page()),
      );
    }
    final error = _moreError;
    if (error != null) {
      return ListItem(
        title: Text(context.tr('Load failed')),
        subtitle: Text(error, maxLines: 2, overflow: TextOverflow.ellipsis),
        onTap: () {
          setState(() => _moreError = null);
          unawaited(_load(reset: false));
        },
      );
    }
    if (_entries.isEmpty) {
      return ListItem(title: Text(context.tr('No results')));
    }
    return const SizedBox.shrink();
  }
}
