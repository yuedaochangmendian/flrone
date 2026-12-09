// The Routing screen: one native sing-box route object (t10).
//
// The kernel owns documents/route_object.json; this page reads the object with
// its revision, edits it with Prism forms, and saves it back under that
// revision. Every row is a native sing-box field: rule_set providers (inline /
// local / remote), rules with the kernel's actions and conditions, `final`,
// `default_domain_resolver` and `default_domain_match_strategy`. There are no
// Throne rule rows and no legacy aliases here.

import 'dart:async';
import 'dart:convert' show jsonEncode;

import '../widgets.dart';
import '../data/route_object.dart' as route_data;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import 'route_engine_settings_page.dart';

/// Signals that the editor's delete action was chosen instead of a value.
class _RouteDeleted {
  const _RouteDeleted();
}

class RouteObjectPage extends ConsumerStatefulWidget {
  const RouteObjectPage({super.key});

  @override
  ConsumerState<RouteObjectPage> createState() => _RouteObjectPageState();
}

class _RouteObjectPageState extends ConsumerState<RouteObjectPage> {
  Json _route = <String, dynamic>{};
  List<Json> _nodes = const [];
  int _version = 0;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  String? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load({bool confirmDiscard = false}) async {
    if (!mounted) return;
    if (confirmDiscard &&
        _dirty &&
        !await confirm(context, 'Discard changes?', action: 'Discard')) {
      return;
    }
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    final box = ref.read(boxControllerProvider);
    try {
      final snapshot = await box.routeObjectSnapshot();
      var nodes = const <Json>[];
      try {
        nodes = rows(await box.groupNodes());
      } catch (_) {
        // No profile catalog yet: proxy/direct are still selectable.
      }
      if (!mounted || generation != _generation) return;
      setState(() {
        _route = snapshot.route;
        _version = snapshot.version;
        _nodes = nodes;
        _loading = false;
        _dirty = false;
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _error = BoxController.describe(error);
        _loading = false;
      });
    }
  }

  void _edit(void Function(Json route) mutate) {
    setState(() {
      mutate(_route);
      _dirty = true;
    });
  }

  Future<void> _save() async {
    if (_saving || _loading) return;
    final problem = route_data.validateRouteObject(_route);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final box = ref.read(boxControllerProvider);
    try {
      final result = await box.routeObjectSave(_route, baseVersion: _version);
      if (!mounted) return;
      setState(() {
        _route = result.route;
        _version = result.version;
        _saving = false;
        _dirty = false;
      });
      showAppBanner(context, context.tr('Done'));
    } on RouteObjectStale catch (stale) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error =
            '${context.tr('Route changed elsewhere; reload and reapply your edit')} '
            '(version ${stale.currentVersion}).';
      });
      unawaited(_load());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = BoxController.describe(error);
      });
    }
  }

  List<(String, String)> get _outboundChoices =>
      route_data.routeOutboundChoices(_nodes);

  List<String> get _providerTags => [
    for (final provider in route_data.routeRuleSets(_route))
      ...route_data.routeProviderTags(provider),
  ];

  Future<void> _editRule(int index) async {
    final rules = route_data.routeRules(_route);
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: rules[index],
        outboundChoices: _outboundChoices,
        providerTags: _providerTags,
      ),
    );
    if (result == null || !mounted) return;
    if (result is _RouteDeleted) {
      _edit((route) {
        final next = route_data.routeRules(route).toList()..removeAt(index);
        route['rules'] = next;
      });
      return;
    }
    if (result is Map) {
      _edit((route) {
        final next = route_data.routeRules(route).toList();
        next[index] = Json.from(result.cast<String, dynamic>());
        route['rules'] = next;
      });
    }
  }

  Future<void> _addRule() async {
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: <String, dynamic>{
          ...route_data.routeNewRule(),
          'outbound': 'proxy',
        },
        outboundChoices: _outboundChoices,
        providerTags: _providerTags,
      ),
    );
    if (result is! Map || !mounted) return;
    _edit((route) {
      final next = route_data.routeRules(route).toList()
        ..add(Json.from(result.cast<String, dynamic>()));
      route['rules'] = next;
    });
  }

  Future<void> _editProvider(int index) async {
    final providers = route_data.routeRuleSets(_route);
    final result = await openForm<Object?>(
      context,
      RouteProviderPage(
        initial: providers[index],
        outboundChoices: _outboundChoices,
      ),
    );
    if (result == null || !mounted) return;
    if (result is _RouteDeleted) {
      _edit((route) {
        final next = route_data.routeRuleSets(route).toList()..removeAt(index);
        route['rule_set'] = next;
      });
      return;
    }
    if (result is Map) {
      _edit((route) {
        final next = route_data.routeRuleSets(route).toList();
        next[index] = Json.from(result.cast<String, dynamic>());
        route['rule_set'] = next;
      });
    }
  }

  Future<void> _addProvider() async {
    final result = await openForm<Object?>(
      context,
      RouteProviderPage(
        initial: route_data.routeNewProvider(),
        outboundChoices: _outboundChoices,
      ),
    );
    if (result is! Map || !mounted) return;
    _edit((route) {
      final next = route_data.routeRuleSets(route).toList()
        ..add(Json.from(result.cast<String, dynamic>()));
      route['rule_set'] = next;
    });
  }

  Future<void> _pickFinal() async {
    final current = _route['final']?.toString().trim() ?? '';
    final choices = _outboundChoices;
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Final outbound'),
      options: [
        for (final (label, tag) in choices) (tag, context.tr(label)),
        if (current.isNotEmpty &&
            !choices.any((choice) => choice.$2 == current))
          (current, current),
      ],
      selected: current,
    );
    if (picked == null || !mounted) return;
    _edit((route) => route['final'] = picked);
  }

  Future<void> _pickResolver() async {
    final (server, strategy) = route_data.routeDefaultResolver(_route);
    final result = await openForm<(String, String)>(
      context,
      RouteResolverPage(server: server, strategy: strategy),
    );
    if (result == null || !mounted) return;
    _edit((route) {
      route['default_domain_resolver'] = route_data.routeDefaultResolverObject(
        result.$1,
        result.$2,
      );
    });
  }

  Future<void> _pickMatchStrategy() async {
    const values = <String>['', 'as_is', 'prefer_fqdn', 'prefer_sniffhost'];
    final current = _route['default_domain_match_strategy']?.toString() ?? '';
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Domain match strategy'),
      options: [
        for (final value in values)
          (value, value.isEmpty ? context.tr('Default') : value),
      ],
      selected: values.contains(current) ? current : '',
    );
    if (picked == null || !mounted) return;
    _edit((route) {
      if (picked.isEmpty) {
        route.remove('default_domain_match_strategy');
      } else {
        route['default_domain_match_strategy'] = picked;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final (resolverServer, resolverStrategy) = route_data.routeDefaultResolver(
      _route,
    );
    final finalTag = _route['final']?.toString() ?? '';
    final providers = route_data.routeRuleSets(_route);
    final rules = route_data.routeRules(_route);
    return BoxPage(
      title: 'Routing',
      loading: _loading,
      error: _error,
      actions: [
        IconButtonData(
          glyph: AppGlyphs.refresh,
          tooltip: context.tr('Reload'),
          onPressed: _saving ? null : () => _load(confirmDiscard: true),
        ),
      ],
      confirmationAction: _dirty
          ? IconButtonData(
              glyph: AppGlyphs.check,
              tooltip: context.tr('Save'),
              onPressed: _saving ? null : _save,
            )
          : null,
      children: [
        generateSection(
          title: context.tr('Route'),
          items: [
            ListItem(
              title: Text(context.tr('Final outbound')),
              subtitle: Text(
                finalTag.isEmpty
                    ? context.tr('Not set')
                    : _outboundLabel(finalTag),
              ),
              onTap: _loading ? null : _pickFinal,
            ),
            ListItem(
              title: Text(context.tr('Default domain resolver')),
              subtitle: Text(
                resolverServer.isEmpty
                    ? context.tr('Not set')
                    : [
                        resolverServer,
                        if (resolverStrategy.isNotEmpty) resolverStrategy,
                      ].join(' · '),
              ),
              onTap: _loading ? null : _pickResolver,
            ),
            ListItem(
              title: Text(context.tr('Domain match strategy')),
              subtitle: Text(
                (_route['default_domain_match_strategy']?.toString() ?? '')
                        .isEmpty
                    ? context.tr('Default')
                    : _route['default_domain_match_strategy'].toString(),
              ),
              onTap: _loading ? null : _pickMatchStrategy,
            ),
          ],
          footer: context.tr(
            'The fallback outbound and the resolver every rule resolves through.',
          ),
        ),
        generateSection(
          title: context.tr('Rule sets'),
          items: [
            for (var index = 0; index < providers.length; index++)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.rules),
                title: Text(route_data.routeProviderTagLabel(providers[index])),
                subtitle: Text(
                  route_data.routeProviderDetail(providers[index]),
                ),
                onTap: _loading ? null : () => _editProvider(index),
              ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.add),
              title: Text(context.tr('Add rule set')),
              onTap: _loading ? null : _addProvider,
            ),
          ],
          footer: context.tr(
            'Remote .srs rule sets, local files or inline rules.',
          ),
        ),
        generateSection(
          title: context.tr('Rules'),
          items: [
            for (var index = 0; index < rules.length; index++)
              ListItem(
                leading: const GlyphIcon(AppGlyphs.rules),
                title: Text(route_data.routeRuleName(rules[index], index)),
                subtitle: Text(
                  route_data.routeRuleConditionsText(rules[index]),
                ),
                trailing: Text(
                  route_data.routeRuleActionText(rules[index]),
                  style: context.listValueStyle,
                ),
                onTap: _loading ? null : () => _editRule(index),
              ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.add),
              title: Text(context.tr('Add rule')),
              onTap: _loading ? null : _addRule,
            ),
          ],
          footer: context.tr(
            'Rules are matched in order; the first match wins.',
          ),
        ),
        Padding(
          padding: listCaptionPaddingOf(context),
          child: Text(
            context.tr(
              'The rule table is the one the kernel emits; nothing is generated around it.',
            ),
            style: context.listCaptionStyle,
          ),
        ),
        generateSection(
          items: [
            ListItem(
              leading: const GlyphIcon(AppGlyphs.settings),
              title: Text(context.tr('Routing settings')),
              subtitle: Text(
                context.tr(
                  'Domain strategies, rule-set mirror and ad blocking.',
                ),
              ),
              onTap: () => openPage(context, const RouteEngineSettingsPage()),
            ),
          ],
        ),
      ],
    );
  }

  String _outboundLabel(String tag) {
    for (final (label, choice) in _outboundChoices) {
      if (choice == tag) return label;
    }
    return tag;
  }
}

/// The rule form. Native sing-box rules only: `headless` edits a nested or
/// inline rule (no action), the default form edits one route rule.
class RouteRulePage extends ConsumerStatefulWidget {
  const RouteRulePage({
    super.key,
    required this.initial,
    required this.outboundChoices,
    required this.providerTags,
    this.headless = false,
  });

  final Json initial;
  final List<(String, String)> outboundChoices;
  final List<String> providerTags;
  final bool headless;

  @override
  ConsumerState<RouteRulePage> createState() => _RouteRulePageState();
}

class _RouteRulePageState extends ConsumerState<RouteRulePage> {
  late final Json _value = Json.from(widget.initial);
  late final String _initial = jsonEncode(widget.initial);
  bool _advanced = false;
  String? _error;

  /// The bett-rules catalog the picker offers. A rule may reference any name the
  /// bundled `srslist.h` carries, not only the providers this table already
  /// declares: the save path derives a provider for a catalog name, so limiting
  /// the picker to the declared tags hid the whole catalog. Loaded here rather
  /// than passed in, so every caller — including the inline and nested rule forms
  /// that have no table to read providers from — offers the same list.
  Set<String> _catalogTags = const {};

  /// Larger than any bundled catalog, so one page carries all of it. The picker
  /// filters in memory rather than asking the source per keystroke.
  static const int _catalogPageLimit = 1 << 20;

  @override
  void initState() {
    super.initState();
    _loadCatalog();
  }

  Future<void> _loadCatalog() async {
    try {
      final box = ref.read(boxControllerProvider);
      final answer = await box.routeRuleSets('', _catalogPageLimit);
      if (!mounted || answer is! Map) return;
      final entries = answer['entries'];
      if (entries is! List) return;
      setState(() {
        _catalogTags = {
          for (final entry in entries)
            if (entry is Map && entry['name'] != null) entry['name'].toString(),
        };
      });
    } catch (error) {
      // An absent runtime catalog is expected before the host materializes it, and
      // the picker still offers the declared providers. Any other failure is a real
      // fault the reader should see, so it is reported like the sibling loads.
      if (!mounted) return;
      ref.read(boxControllerProvider).report(error);
    }
  }

  bool get _dirty => _error != null || jsonEncode(_value) != _initial;
  bool get _logical => _value['type']?.toString() == 'logical';
  String get _action => route_data.routeRuleAction(_value);
  bool get _routes =>
      !widget.headless &&
      (_action == 'route' || _action == 'bypass' || _action == 'route-options');

  void _set(String key, Object? value) {
    setState(() {
      _error = null;
      if (value == null || value == '' || value == false) {
        _value.remove(key);
      } else {
        _value[key] = value;
      }
    });
  }

  void _setList(String key, List<String> values) {
    _set(key, values.isEmpty ? null : values);
  }

  Future<void> _pickAction() async {
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Action'),
      options: [for (final action in route_data.routeActions) (action, action)],
      selected: _action,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _error = null;
      _value['action'] = picked;
      if (picked != 'route' && picked != 'bypass') {
        _value.remove('outbound');
      }
      if (picked != 'reject') {
        _value.remove('method');
        _value.remove('no_drop');
      }
      if (picked != 'sniff') {
        _value.remove('sniffer');
        _value.remove('timeout');
      }
    });
  }

  Future<void> _pickOutbound() async {
    final current = _value['outbound']?.toString() ?? '';
    final options = <(String, String)>[
      for (final (label, tag) in widget.outboundChoices)
        (tag, tag == current ? label : label),
      if (current.isNotEmpty &&
          !widget.outboundChoices.any((choice) => choice.$2 == current))
        (current, current),
    ];
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Outbound'),
      options: options,
      selected: current,
    );
    if (picked == null || !mounted) return;
    _set('outbound', picked);
  }

  Future<void> _pickEnum(String key, String title, List<String> values) async {
    final current = _value[key]?.toString() ?? '';
    final options = <(String, String)>[
      for (final value in values)
        (value, value.isEmpty ? context.tr('Default') : value),
      if (current.isNotEmpty && !values.contains(current)) (current, current),
    ];
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr(title),
      options: options,
      selected: current,
    );
    if (picked == null || !mounted) return;
    _set(key, picked);
  }

  Future<void> _editLines(String key, String title, String hint) async {
    final text = await showAppDialog<String>(
      context,
      child: _LinesDialog(
        title: title,
        hint: hint,
        initial: route_data.routeList(_value, key).join('\n'),
      ),
    );
    if (text == null || !mounted) return;
    _setList(key, [
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ]);
  }

  Future<void> _pickRuleSets() async {
    final selected = route_data.routeRuleSetUse(_value);
    // Declared providers first, then the catalog, then anything already chosen
    // that neither knows — so a rule never looks like it has no selection.
    final values = route_data.routeRuleSetPickerValues(
      declared: widget.providerTags,
      catalog: _catalogTags,
      selected: selected,
    );
    final picked = await openForm<List<String>>(
      context,
      _TagPickerPage(title: 'Rule set', values: values, initial: selected),
    );
    if (picked == null || !mounted) return;
    _setList('rule_set', picked);
  }

  Future<void> _pickSniffers() async {
    final known = <String>[
      ...route_data.routeSniffers,
      for (final value in route_data.routeList(_value, 'sniffer'))
        if (!route_data.routeSniffers.contains(value)) value,
    ];
    final picked = await openForm<List<String>>(
      context,
      _TagPickerPage(
        title: 'Sniffers',
        values: known,
        initial: route_data.routeList(_value, 'sniffer'),
      ),
    );
    if (picked == null || !mounted) return;
    _setList('sniffer', picked);
  }

  Future<void> _addNested() async {
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: <String, dynamic>{'domain_suffix': <String>[]},
        outboundChoices: widget.outboundChoices,
        providerTags: widget.providerTags,
        headless: true,
      ),
    );
    if (result is! Map || !mounted) return;
    setState(() {
      final rules = <Object?>[
        ...(_value['rules'] is List
            ? _value['rules'] as List
            : const <Object?>[]),
        Json.from(result.cast<String, dynamic>()),
      ];
      _value['rules'] = rules;
    });
  }

  Future<void> _editNested(int index) async {
    final nested = _value['rules'];
    if (nested is! List || index >= nested.length) return;
    final item = nested[index];
    if (item is! Map) return;
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: Json.from(item.cast<String, dynamic>()),
        outboundChoices: widget.outboundChoices,
        providerTags: widget.providerTags,
        headless: true,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final next = List<Object?>.from(nested);
      if (result is _RouteDeleted) {
        next.removeAt(index);
      } else if (result is Map) {
        next[index] = Json.from(result.cast<String, dynamic>());
      }
      _value['rules'] = next;
    });
  }

  static const _matchKeys = <String>{
    'inbound',
    'ip_version',
    'network',
    'auth_user',
    'protocol',
    'client',
    'domain',
    'domain_suffix',
    'domain_keyword',
    'domain_regex',
    'source_ip_cidr',
    'source_ip_is_private',
    'ip_cidr',
    'ip_is_private',
    'source_port',
    'source_port_range',
    'port',
    'port_range',
    'process_name',
    'process_path',
    'process_path_regex',
    'package_name',
    'package_name_regex',
    'user',
    'user_id',
    'clash_mode',
    'network_type',
    'network_is_expensive',
    'network_is_constrained',
    'wifi_ssid',
    'wifi_bssid',
    'interface_address',
    'network_interface_address',
    'default_interface_address',
    'source_mac_address',
    'source_hostname',
    'preferred_by',
    'dns_server_address',
    'dns_search_domain',
    'rule_set',
    'rule_set_ip_cidr_match_source',
    'domain_match_strategy',
    'invert',
    'type',
    'mode',
    'rules',
  };

  static const _routeOptions = <String>{
    'outbound',
    'override_address',
    'override_port',
    'network_strategy',
    'fallback_delay',
    'udp_disable_domain_unmapping',
    'udp_connect',
    'udp_timeout',
    'tls_fragment',
    'tls_fragment_fallback_delay',
    'tls_record_fragment',
    'tls_spoof',
    'tls_spoof_method',
  };
  static const _rejectOptions = <String>{'method', 'no_drop'};
  static const _sniffOptions = <String>{
    'sniffer',
    'timeout',
    'sniff_override_dest',
  };
  static const _resolveOptions = <String>{
    'server',
    'strategy',
    'timeout',
    'disable_cache',
    'disable_optimistic_cache',
    'rewrite_ttl',
    'match_only',
  };

  /// Removes the action/option keys that belong to a different action: the
  /// kernel's per-action decoder refuses a foreign key instead of ignoring it.
  static Json _sanitized(Json value, String action, {required bool headless}) {
    final allowed = <String>{};
    if (!headless) {
      switch (action) {
        case 'route':
        case 'bypass':
        case 'route-options':
          allowed.addAll(_routeOptions);
        case 'reject':
          allowed.addAll(_rejectOptions);
        case 'sniff':
          allowed.addAll(_sniffOptions);
        case 'resolve':
          allowed.addAll(_resolveOptions);
      }
      if (action != 'route' && action != 'bypass') {
        allowed.remove('outbound');
      }
      if (action == 'route-options') {
        allowed.remove('outbound');
      }
    }
    final next = <String, dynamic>{};
    for (final entry in value.entries) {
      // The name is the rule's own label, not an action option: the list renders
      // it and the builder reads it, so stripping it here silently renamed every
      // edited rule to nothing.
      if (entry.key == 'name') {
        next[entry.key] = entry.value;
        continue;
      }
      if (entry.key == 'disabled') continue;
      if (_matchKeys.contains(entry.key) || allowed.contains(entry.key)) {
        next[entry.key] = entry.value;
      }
    }
    if (headless) {
      next.remove('action');
    } else if (!headless && action == 'route') {
      // route is the implicit action; keeping it explicit is accepted by the
      // kernel and makes the saved document self-describing.
      next['action'] = action;
    } else if (!headless) {
      next['action'] = action;
    }
    if ((next['type']?.toString() ?? '') != 'logical') {
      next.remove('type');
    }
    return next;
  }

  void _save() {
    final prepared = _sanitized(_value, _action, headless: widget.headless);
    final problem = route_data.validateRule(prepared, {
      ...widget.providerTags,
      ..._catalogTags,
    }, 0);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.pop(context, prepared);
  }

  ListItem _linesRow(String key, String label, String hint) => ListItem(
    title: Text(label),
    subtitle: Text(_summary(key)),
    onTap: () => _editLines(key, label, hint),
  );

  String _summary(String key) {
    final values = route_data.routeList(_value, key);
    if (values.isEmpty) return context.tr('Not set');
    return values.length == 1
        ? values.first
        : '${values.first} +${values.length - 1}';
  }

  ListItem _enumRow(String key, String label, List<String> values) {
    final current = _value[key]?.toString() ?? '';
    return ListItem(
      title: Text(label),
      trailing: Text(
        current.isEmpty ? context.tr('Default') : current,
        style: context.listValueStyle,
      ),
      onTap: () => _pickEnum(key, label, values),
    );
  }

  @override
  Widget build(BuildContext context) {
    final sections = <Widget>[];
    if (!widget.headless && !_logical) {
      sections.add(
        generateSection(
          title: context.tr('Action'),
          items: [
            // Throne's rule screen opens with the name; it was read by the list and
            // the builder but had no row here.
            ListItem.input(
              title: Text(context.tr('Name')),
              dialogTitle: context.tr('Name'),
              value: _value['name']?.toString() ?? '',
              onChanged: (value) => _set('name', value),
            ),
            ListItem(
              title: Text(context.tr('Action')),
              trailing: Text(_action, style: context.listValueStyle),
              onTap: _pickAction,
            ),
            if (_action == 'route' || _action == 'bypass')
              ListItem(
                title: Text(context.tr('Outbound')),
                trailing: Text(
                  _value['outbound']?.toString() ?? context.tr('Not set'),
                  style: context.listValueStyle,
                ),
                onTap: _pickOutbound,
              ),
            if (_action == 'reject') ...[
              _enumRow(
                'method',
                'Reject method',
                route_data.routeRejectMethods,
              ),
              if ((_value['method']?.toString() ?? '') != 'drop')
                ListItem.toggle(
                  title: const Text('Keep the connection open'),
                  value: _value['no_drop'] == true,
                  onChanged: (value) => _set('no_drop', value),
                ),
            ],
            if (_action == 'sniff')
              ListItem(
                title: Text(context.tr('Sniffers')),
                subtitle: Text(
                  route_data.routeList(_value, 'sniffer').isEmpty
                      ? context.tr('Not set')
                      : route_data.routeList(_value, 'sniffer').join(', '),
                ),
                onTap: _pickSniffers,
              ),
            if (_action == 'sniff')
              ListItem.toggle(
                title: Text(context.tr('Override destination')),
                subtitle: Text(
                  context.tr(
                    'Route by the sniffed domain instead of the address',
                  ),
                ),
                value: _value['sniff_override_dest'] == true,
                onChanged: (value) => _set('sniff_override_dest', value),
              ),
            if (_action == 'sniff')
              ListItem.input(
                title: const Text('Sniff timeout'),
                dialogTitle: 'Sniff timeout',
                hintText: 'e.g. 300ms',
                value: _value['timeout']?.toString() ?? '',
                onChanged: (value) => _set('timeout', value),
              ),
            if (_action == 'resolve') ...[
              ListItem.input(
                title: const Text('Resolver server'),
                dialogTitle: 'Resolver server',
                hintText: 'dns-direct',
                value: _value['server']?.toString() ?? '',
                onChanged: (value) => _set('server', value),
              ),
              _enumRow('strategy', 'Strategy', route_data.routeStrategies),
              ListItem.input(
                title: const Text('Resolve timeout'),
                dialogTitle: 'Resolve timeout',
                hintText: 'e.g. 2s',
                value: _value['timeout']?.toString() ?? '',
                onChanged: (value) => _set('timeout', value),
              ),
              ListItem.toggle(
                title: const Text('Disable cache'),
                value: _value['disable_cache'] == true,
                onChanged: (value) => _set('disable_cache', value),
              ),
              ListItem.toggle(
                title: const Text('Disable optimistic cache'),
                value: _value['disable_optimistic_cache'] == true,
                onChanged: (value) => _set('disable_optimistic_cache', value),
              ),
            ],
            if (_routes) ...[
              ListItem.input(
                title: const Text('Override address'),
                dialogTitle: 'Override address',
                value: _value['override_address']?.toString() ?? '',
                onChanged: (value) => _set('override_address', value),
              ),
              ListItem.input(
                title: const Text('Override port'),
                dialogTitle: 'Override port',
                keyboardType: TextInputType.number,
                value: _value['override_port']?.toString() ?? '',
                onChanged: (value) =>
                    _set('override_port', int.tryParse(value?.trim() ?? '')),
              ),
              _enumRow(
                'network_strategy',
                'Network strategy',
                route_data.routeNetworkStrategies,
              ),
              _enumRow(
                'fallback_delay',
                'Fallback delay',
                route_data.routeFallbackDelays,
              ),
              ListItem.toggle(
                title: const Text('UDP disable domain unmapping'),
                value: _value['udp_disable_domain_unmapping'] == true,
                onChanged: (value) =>
                    _set('udp_disable_domain_unmapping', value),
              ),
              ListItem.toggle(
                title: const Text('UDP connect'),
                value: _value['udp_connect'] == true,
                onChanged: (value) => _set('udp_connect', value),
              ),
              ListItem.input(
                title: const Text('UDP timeout'),
                dialogTitle: 'UDP timeout',
                hintText: 'e.g. 5m',
                value: _value['udp_timeout']?.toString() ?? '',
                onChanged: (value) => _set('udp_timeout', value),
              ),
              ListItem.toggle(
                title: const Text('TLS fragment'),
                value: _value['tls_fragment'] == true,
                onChanged: (value) => _set('tls_fragment', value),
              ),
              if (_value['tls_fragment'] == true)
                ListItem.input(
                  title: const Text('Fragment fallback delay'),
                  dialogTitle: 'Fragment fallback delay',
                  hintText: 'e.g. 500ms',
                  value:
                      _value['tls_fragment_fallback_delay']?.toString() ?? '',
                  onChanged: (value) =>
                      _set('tls_fragment_fallback_delay', value),
                ),
              ListItem.toggle(
                title: const Text('TLS record fragment'),
                value: _value['tls_record_fragment'] == true,
                onChanged: (value) => _set('tls_record_fragment', value),
              ),
              ListItem.input(
                title: const Text('TLS spoof'),
                dialogTitle: 'TLS spoof',
                hintText: 'tls',
                value: _value['tls_spoof']?.toString() ?? '',
                onChanged: (value) => _set('tls_spoof', value),
              ),
              _enumRow(
                'tls_spoof_method',
                'TLS spoof method',
                route_data.routeTlsSpoofMethods,
              ),
            ],
          ],
        ),
      );
    }
    sections.add(
      generateSection(
        title: context.tr('Match'),
        // One ordered list drives this group and the Advanced exclusion, so a
        // condition moves between them with a single edit. The rule-set picker
        // sits where Throne puts it, after the IP condition.
        items: [
          for (final key in route_data.routeMatchConditionKeys) ...[
            _linesRow(
              key,
              _conditionField(key).label,
              _conditionField(key).hint,
            ),
            if (key == 'ip_cidr')
              ListItem(
                title: Text(context.tr('Rule set')),
                subtitle: Text(
                  route_data.routeRuleSetUse(_value).isEmpty
                      ? context.tr('Not set')
                      : route_data.routeRuleSetUse(_value).join(', '),
                ),
                onTap: _pickRuleSets,
              ),
          ],
        ],
      ),
    );
    sections.add(
      generateSection(
        items: [
          if (!widget.headless) ...[
            ListItem.toggle(
              title: const Text('Logical rule'),
              subtitle: const Text('Combine the nested rules with and/or.'),
              value: _logical,
              onChanged: (value) {
                setState(() {
                  if (value) {
                    _value['type'] = 'logical';
                    _value['mode'] = 'and';
                    _value['rules'] = <Object?>[];
                  } else {
                    _value.remove('type');
                    _value.remove('mode');
                    _value.remove('rules');
                  }
                });
              },
            ),
          ],
          if (widget.headless) ...[
            ListItem.toggle(
              title: const Text('Logical rule'),
              value: _logical,
              onChanged: (value) {
                setState(() {
                  if (value) {
                    _value['type'] = 'logical';
                    _value['mode'] = 'and';
                    _value['rules'] = <Object?>[];
                  } else {
                    _value.remove('type');
                    _value.remove('mode');
                    _value.remove('rules');
                  }
                });
              },
            ),
          ],
          ListItem(
            leading: GlyphIcon(
              _advanced ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
            ),
            title: Text(context.tr('Advanced')),
            onTap: () => setState(() => _advanced = !_advanced),
          ),
        ],
      ),
    );
    if (_advanced) {
      sections.add(
        generateSection(
          items: [
            for (final field in route_data.routeListConditions.where(
              (field) =>
                  !route_data.routeMatchConditionKeys.contains(field.key),
            ))
              _linesRow(field.key, field.label, field.hint),
            for (final entry in route_data.routeEnumConditions.entries)
              _enumRow(entry.key, entry.key, entry.value),
            for (final key in route_data.routeBoolConditions)
              ListItem.toggle(
                title: Text(key),
                value: _value[key] == true,
                onChanged: (value) => _set(key, value),
              ),
          ],
        ),
      );
    }
    if (_logical) {
      sections.add(
        generateSection(
          title: 'Logic',
          items: [
            _enumRow('mode', 'Mode', const ['and', 'or']),
            for (
              var index = 0;
              index <
                  (_value['rules'] is List
                      ? (_value['rules'] as List).length
                      : 0);
              index++
            )
              ListItem(
                title: Text(
                  route_data.routeRuleName(
                    Json.from(
                      ((_value['rules'] as List)[index] as Map)
                          .cast<String, dynamic>(),
                    ),
                    index,
                  ),
                ),
                subtitle: Text(
                  route_data.routeRuleConditionsText(
                    Json.from(
                      ((_value['rules'] as List)[index] as Map)
                          .cast<String, dynamic>(),
                    ),
                  ),
                ),
                onTap: () => _editNested(index),
              ),
            ListItem(
              leading: const GlyphIcon(AppGlyphs.add),
              title: const Text('Add nested rule'),
              onTap: _addNested,
            ),
          ],
        ),
      );
    }
    return BoxEditGuard(
      dirty: _dirty,
      child: Scaffold(
        title: widget.headless ? context.tr('Rule') : context.tr('Rule'),
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          onPressed: _save,
        ),
        iconActions: [
          IconButtonData(
            glyph: AppGlyphs.delete,
            tooltip: context.tr('Delete'),
            onPressed: () => Navigator.pop(context, const _RouteDeleted()),
          ),
        ],
        body: ListView(
          padding: boxPagePadding(context)
              .copyWith(top: context.sectionsTopPadding),
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: context.listCaptionStyle.copyWith(
                    color: context.colorScheme.error,
                  ),
                ),
              ),
            ...sections,
          ],
        ),
      ),
    );
  }
}

/// One provider: inline rules, a local file or a remote .srs URL.
class RouteProviderPage extends StatefulWidget {
  const RouteProviderPage({
    super.key,
    required this.initial,
    required this.outboundChoices,
  });

  final Json initial;
  final List<(String, String)> outboundChoices;

  @override
  State<RouteProviderPage> createState() => _RouteProviderPageState();
}

class _RouteProviderPageState extends State<RouteProviderPage> {
  late final Json _value = Json.from(widget.initial);
  late final String _initial = jsonEncode(widget.initial);
  String? _error;

  bool get _dirty => _error != null || jsonEncode(_value) != _initial;
  String get _type => route_data.routeProviderType(_value);

  void _set(String key, Object? value) {
    setState(() {
      _error = null;
      if (value == null || value == '') {
        _value.remove(key);
      } else {
        _value[key] = value;
      }
    });
  }

  Future<void> _pickType() async {
    final picked = await showOptionSheet<String>(
      context: context,
      title: 'Provider type',
      options: [for (final type in route_data.routeRuleSetTypes) (type, type)],
      selected: _type,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _error = null;
      _value['type'] = picked;
      if (picked == 'inline') {
        _value.remove('url');
        _value.remove('path');
        _value['rules'] = _value['rules'] is List
            ? _value['rules']
            : <Object?>[];
      } else if (picked == 'local') {
        _value.remove('url');
        _value.remove('rules');
      } else {
        _value.remove('path');
        _value.remove('rules');
      }
    });
  }

  Future<void> _pickFormat() async {
    final current = _value['format']?.toString() ?? '';
    final picked = await showOptionSheet<String>(
      context: context,
      title: 'Format',
      options: [
        for (final value in route_data.routeRuleSetFormats)
          (value, value.isEmpty ? 'Auto' : value),
      ],
      selected: current,
    );
    if (picked == null || !mounted) return;
    _set('format', picked);
  }

  Future<void> _addInlineRule() async {
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: <String, dynamic>{'domain_suffix': <String>[]},
        outboundChoices: widget.outboundChoices,
        providerTags: const [],
        headless: true,
      ),
    );
    if (result is! Map || !mounted) return;
    setState(() {
      final rules = <Object?>[
        ...(_value['rules'] is List
            ? _value['rules'] as List
            : const <Object?>[]),
        Json.from(result.cast<String, dynamic>()),
      ];
      _value['rules'] = rules;
    });
  }

  Future<void> _editInlineRule(int index) async {
    final raw = _value['rules'];
    if (raw is! List) return;
    final item = raw[index];
    if (item is! Map) return;
    final result = await openForm<Object?>(
      context,
      RouteRulePage(
        initial: Json.from(item.cast<String, dynamic>()),
        outboundChoices: widget.outboundChoices,
        providerTags: const [],
        headless: true,
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      final next = List<Object?>.from(raw);
      if (result is _RouteDeleted) {
        next.removeAt(index);
      } else if (result is Map) {
        next[index] = Json.from(result.cast<String, dynamic>());
      }
      _value['rules'] = next;
    });
  }

  void _save() {
    final problem = route_data.validateProvider(_value, 0);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    Navigator.pop(context, _value);
  }

  @override
  Widget build(BuildContext context) {
    final inlineRules = _value['rules'] is List
        ? _value['rules'] as List
        : const <Object?>[];
    return BoxEditGuard(
      dirty: _dirty,
      child: Scaffold(
        title: context.tr('Rule set'),
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          onPressed: _save,
        ),
        iconActions: [
          IconButtonData(
            glyph: AppGlyphs.delete,
            tooltip: context.tr('Delete'),
            onPressed: () => Navigator.pop(context, const _RouteDeleted()),
          ),
        ],
        body: ListView(
          padding: boxPagePadding(context)
              .copyWith(top: context.sectionsTopPadding),
          children: [
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  _error!,
                  style: context.listCaptionStyle.copyWith(
                    color: context.colorScheme.error,
                  ),
                ),
              ),
            generateSection(
              items: [
                ListItem(
                  title: const Text('Provider type'),
                  trailing: Text(_type, style: context.listValueStyle),
                  onTap: _pickType,
                ),
                ListItem.input(
                  title: const Text('Tag'),
                  dialogTitle: 'Tag',
                  hintText: 'geosite-private',
                  value: route_data.routeProviderTags(_value).isEmpty
                      ? ''
                      : route_data.routeProviderTags(_value).first,
                  onChanged: (value) => _set('tag', value?.trim()),
                ),
                if (_type != 'inline')
                  ListItem(
                    title: const Text('Format'),
                    trailing: Text(
                      (_value['format']?.toString() ?? '').isEmpty
                          ? 'Auto'
                          : _value['format'].toString(),
                      style: context.listValueStyle,
                    ),
                    onTap: _pickFormat,
                  ),
                if (_type == 'remote') ...[
                  ListItem.input(
                    title: const Text('URL'),
                    dialogTitle: 'URL',
                    hintText: 'https://example.test/rules.srs',
                    value: _value['url']?.toString() ?? '',
                    onChanged: (value) => _set('url', value?.trim()),
                  ),
                  ListItem.input(
                    title: const Text('Update interval'),
                    dialogTitle: 'Update interval',
                    hintText: 'e.g. 24h',
                    value: _value['update_interval']?.toString() ?? '',
                    onChanged: (value) => _set('update_interval', value),
                  ),
                  ListItem.input(
                    title: const Text('Download detour'),
                    dialogTitle: 'Download detour',
                    hintText: 'proxy',
                    value: _value['download_detour']?.toString() ?? '',
                    onChanged: (value) => _set('download_detour', value),
                  ),
                ],
                if (_type == 'local')
                  ListItem.input(
                    title: const Text('Path'),
                    dialogTitle: 'Path',
                    value: _value['path']?.toString() ?? '',
                    onChanged: (value) => _set('path', value?.trim()),
                  ),
              ],
            ),
            if (_type == 'inline')
              generateSection(
                title: context.tr('Rules'),
                items: [
                  for (var index = 0; index < inlineRules.length; index++)
                    ListItem(
                      title: Text(
                        route_data.routeRuleName(
                          Json.from(
                            (inlineRules[index] as Map).cast<String, dynamic>(),
                          ),
                          index,
                        ),
                      ),
                      subtitle: Text(
                        route_data.routeRuleConditionsText(
                          Json.from(
                            (inlineRules[index] as Map).cast<String, dynamic>(),
                          ),
                        ),
                      ),
                      onTap: () => _editInlineRule(index),
                    ),
                  ListItem(
                    leading: const GlyphIcon(AppGlyphs.add),
                    title: const Text('Add inline rule'),
                    onTap: _addInlineRule,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// The route-level default resolver: a DNS server tag plus a strategy.
class RouteResolverPage extends StatefulWidget {
  const RouteResolverPage({
    super.key,
    required this.server,
    required this.strategy,
  });

  final String server;
  final String strategy;

  @override
  State<RouteResolverPage> createState() => _RouteResolverPageState();
}

class _RouteResolverPageState extends State<RouteResolverPage> {
  late String _server = widget.server;
  late String _strategy = widget.strategy;

  Future<void> _pickServer() async {
    final picked = await showOptionSheet<String>(
      context: context,
      title: 'Resolver server',
      options: [
        for (final tag in route_data.routeDnsServerTags) (tag, tag),
        if (_server.isNotEmpty &&
            !route_data.routeDnsServerTags.contains(_server))
          (_server, _server),
        ('', 'Custom'),
      ],
      selected: _server,
    );
    if (picked == null || !mounted) return;
    if (picked.isNotEmpty) {
      setState(() => _server = picked);
      return;
    }
    final entered = await showAppDialog<String>(
      context,
      child: InputDialog(title: 'Resolver server', value: _server),
    );
    if (entered == null || !mounted) return;
    setState(() => _server = entered.trim());
  }

  Future<void> _pickStrategy() async {
    final picked = await showOptionSheet<String>(
      context: context,
      title: context.tr('Strategy'),
      options: [
        for (final value in route_data.routeStrategies)
          (value, value.isEmpty ? context.tr('Default') : value),
      ],
      selected: _strategy,
    );
    if (picked == null || !mounted) return;
    setState(() => _strategy = picked);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    title: context.tr('Default domain resolver'),
    confirmationAction: IconButtonData(
      glyph: AppGlyphs.check,
      tooltip: context.tr('Save'),
      onPressed: () => Navigator.pop(context, (_server, _strategy)),
    ),
    body: ListView(
      padding: boxPagePadding(context)
          .copyWith(top: context.sectionsTopPadding),
      children: [
        generateSection(
          items: [
            ListItem(
              title: const Text('Server'),
              trailing: Text(
                _server.isEmpty ? context.tr('Not set') : _server,
                style: context.listValueStyle,
              ),
              onTap: _pickServer,
            ),
            ListItem(
              title: Text(context.tr('Strategy')),
              trailing: Text(
                _strategy.isEmpty ? context.tr('Default') : _strategy,
                style: context.listValueStyle,
              ),
              onTap: _pickStrategy,
            ),
          ],
          footer: 'The resolver every rule resolves through when it has no strategy of its own.',
        ),
      ],
    ),
  );
}

/// A checkbox list of tags: rule-set references and sniffer protocols.
class _TagPickerPage extends StatefulWidget {
  const _TagPickerPage({
    required this.title,
    required this.values,
    required this.initial,
  });

  final String title;
  final List<String> values;
  final List<String> initial;

  @override
  State<_TagPickerPage> createState() => _TagPickerPageState();
}

class _TagPickerPageState extends State<_TagPickerPage> {
  late final Set<String> _selected = {...widget.initial};
  String _query = '';

  /// Throne's picker keeps entries the catalog does not know selected and shows
  /// them flagged, ahead of the known ones. Rendering only the catalog hid them,
  /// so a rule referencing a removed provider looked like it had no selection.
  List<String> get _unknownSelected => [
    for (final value in _selected)
      if (!widget.values.contains(value) && _matches(value)) value,
  ];

  /// The search filters every row, including the selected tags the catalog does
  /// not know: Throne filters those too, so a query never leaves stale rows on
  /// screen while the known ones narrow.
  bool _matches(String value) {
    final query = _query.trim().toLowerCase();
    return query.isEmpty || value.toLowerCase().contains(query);
  }

  List<String> get _visible => [
    for (final value in widget.values)
      if (_matches(value)) value,
  ];

  bool get _dirty {
    final initial = widget.initial.toSet();
    return _selected.length != initial.length ||
        !_selected.every(initial.contains);
  }

  List<String> get _ordered => [
    for (final value in widget.values)
      if (_selected.contains(value)) value,
    for (final value in _selected)
      if (!widget.values.contains(value)) value,
  ];

  @override
  Widget build(BuildContext context) => BoxEditGuard(
    dirty: _dirty,
    child: Scaffold(
      title: context.tr(widget.title),
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: () => Navigator.pop(context, _ordered),
      ),
      body: ListView(
        padding: boxPagePadding(context)
            .copyWith(top: context.sectionsTopPadding),
        children: [
          SearchField(
            hintText: context.tr('Search'),
            onChanged: (value) => setState(() => _query = value),
          ),
          // The count belongs to the header, not to a row of its own: a row that
          // only carries a number reads like a setting the reader can change.
          generateSection(
            title: '${context.tr('Selected')} · ${_selected.length}',
            items: const [],
          ),
          if (_unknownSelected.isNotEmpty)
            generateSection(
              title: context.tr('Not in the list'),
              items: [
                for (final value in _unknownSelected)
                  ListItem.checkbox(
                    value: true,
                    title: Text(value),
                    subtitle: Text(
                      context.tr('No provider with this tag is configured'),
                    ),
                    onChanged: (checked) => setState(() {
                      if (checked != true) _selected.remove(value);
                    }),
                  ),
              ],
            ),
          if (widget.values.isEmpty)
            ListItem(
              title: Text(context.tr('No entries yet')),
              subtitle: Text(context.tr('Add a rule set first.')),
            )
          else if (_visible.isEmpty)
            ListItem(title: Text(context.tr('No match')))
          else
            generateSection(
              items: [
                for (final value in _visible)
                  ListItem.checkbox(
                    value: _selected.contains(value),
                    title: Text(value),
                    onChanged: (checked) => setState(() {
                      if (checked == true) {
                        _selected.add(value);
                      } else {
                        _selected.remove(value);
                      }
                    }),
                  ),
              ],
            ),
        ],
      ),
    ),
  );
}

/// A multiline value editor: one value per line, monospace.
/// The catalog entry for one condition key. The match group names its keys
/// explicitly, so a lookup keeps the label and hint in one place.
route_data.RouteConditionField _conditionField(String key) =>
    route_data.routeListConditions.firstWhere((field) => field.key == key);

class _LinesDialog extends StatefulWidget {
  const _LinesDialog({
    required this.title,
    required this.hint,
    required this.initial,
  });

  final String title;
  final String hint;
  final String initial;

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
