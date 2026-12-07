// The DNS page: the kernel's whole `dns` object, authored as Prism forms.
//
// What is here, and why
// --------------------
// The page replaces the retired Throne DNS screen (a fixed remote/direct pair, a
// raw "dns object" escape hatch, and a handful of switches). It edits the
// document in data/dns_document.dart, whose field surface comes from the bundled
// kernel schema (data/dns_schema.dart):
//
//  * every `dns.servers` type the kernel registers, with that type's own fields;
//  * every `dns.rules` match condition and every action variant;
//  * the `dns` option keys: default server, strategy, timeout, the cache flags,
//    the FakeIP/hosts switches, the reject rcode, the client subnet, and the
//    optimistic cache (boolean or `{enabled, timeout}`).
//
// Nothing here reads the legacy raw object: the document is the only source of
// truth, the retired `dnsObject` row is migrated forward once by
// [DnsDocument.migrateLegacy] and then never read, and the kernel's current
// structured rows are written as a projection of the document
// ([DnsDocument.kernelSettings]) so a running core keeps following it.
//
// The forms are the app's own: BoxPage sections, ListItem rows, the shared
// dialogs. A schema field the kernel spells as a nested object is edited as JSON
// on purpose, and its row says so.

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/dns_document.dart';
import '../data/dns_schema.dart';
import '../providers/box_providers.dart';
import '../widgets.dart';

/// Server fields that belong to the dialer rather than to the resolver: they
/// live in the editor's Advanced section, opened when a value is set.
const _advancedServerFields = <String>{
  'bind_interface',
  'inet4_bind_address',
  'inet6_bind_address',
  'bind_address_no_port',
  'protect_path',
  'routing_mark',
  'reuse_addr',
  'netns',
  'connect_timeout',
  'tcp_fast_open',
  'tcp_multi_path',
  'disable_tcp_keep_alive',
  'tcp_keep_alive',
  'tcp_keep_alive_interval',
  'tcp_keep_alive_count',
  'udp_gso',
  'udp_fragment',
  'domain_resolver',
  'network_strategy',
  'network_type',
  'fallback_network_type',
  'fallback_delay',
  'resolve_on_detour',
  'tcp_concurrent',
  'prefer_go',
  'neighbor_domain',
  'accept_default_resolvers',
  'accept_search_domain',
};

/// Fields whose value the kernel decodes as a nested object, whatever the schema
/// types them as: the JSON dialog is their editor.
const _jsonFields = <String>{
  'tls',
  'headers',
  'predefined',
  'domain_resolver',
  'answer',
  'ns',
  'extra',
};

/// The DNS settings page, under the name the settings list and the configuration
/// screen already open.
class DnsPage extends ConsumerStatefulWidget {
  const DnsPage({super.key});

  @override
  ConsumerState<DnsPage> createState() => _DnsPageState();
}

class _DnsPageState extends ConsumerState<DnsPage> {
  DnsSchema? _schema;
  DnsDocument? _document;
  bool _loading = true;
  String? _error;

  /// Set when this visit migrated a retired raw object, so the page can say so.
  bool _migrated = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final schema = await DnsSchema.load();
    final settings = ref.read(settingsProvider);
    final stored = settings[dnsDocumentKey]?.toString() ?? '';
    var document = stored.isEmpty ? null : DnsDocument.migrateLegacy(stored);
    var migrated = false;
    if (document == null) {
      // The retired raw object is read exactly once, here, only to carry its
      // content forward. No other code path knows the key.
      final legacy = settings[dnsLegacyObjectKey]?.toString() ?? '';
      document = DnsDocument.migrateLegacy(legacy);
      migrated = document != null;
    }
    document ??= defaultDnsDocument();
    if (!mounted) return;
    setState(() {
      _schema = schema;
      _document = document;
      _loading = false;
      _migrated = migrated;
    });
    if (migrated) await _save(document);
  }

  /// Stores the document and mirrors its projection onto the kernel rows.
  ///
  /// Only the rows whose value actually changed are written: each write of a
  /// kernel DNS row makes the host rebuild the running config, so re-writing
  /// every row on every keystroke would reload the core for nothing.
  Future<void> _save(DnsDocument document) async {
    final box = ref.read(boxControllerProvider);
    await box.setSetting(
      dnsDocumentKey,
      document.toSettingValue(),
      restart: false,
    );
    final live = ref.read(settingsProvider);
    for (final entry in document.kernelSettings().entries) {
      if (_sameSetting(live[entry.key], entry.value)) continue;
      await box.setSetting(entry.key, entry.value, restart: false);
    }
  }

  static bool _sameSetting(Object? current, Object? next) {
    if (current == next) return true;
    if (current == null || next == null) return false;
    return jsonEncode(current) == jsonEncode(next);
  }

  /// Applies an edit: the document is validated first, so a half-filled server
  /// can never overwrite the stored one.
  void _apply(DnsDocument document) {
    final error = document.error;
    setState(() {
      _document = document;
      _error = error;
    });
    if (error == null) {
      _save(document);
    }
  }

  @override
  Widget build(BuildContext context) {
    final document = _document;
    final schema = _schema;
    return BoxPage(
      title: 'DNS',
      loading: _loading,
      error: _error,
      children: [
        if (document == null || schema == null)
          generateSection(
            items: [
              ListItem(
                title: Text(
                  _loading
                      ? context.tr('Loading')
                      : context.tr('The bundled schema could not be read.'),
                ),
              ),
            ],
          )
        else ...[
          _documentSection(context, schema, document),
          ..._optionSections(context, schema, document),
          _serversSection(context, schema, document),
          _rulesSection(context, schema, document),
        ],
      ],
    );
  }

  // -------------------------------------------------------------- document

  Widget _documentSection(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) {
    final counts =
        '${document.servers.length} ${context.tr('servers')} · '
        '${document.rules.length} ${context.tr('rules')} · '
        '${schema.serverTypes.length} ${context.tr('server types')} · '
        '${schema.ruleActions.length} ${context.tr('actions')}';
    return generateSection(
      title: context.tr('DNS document'),
      items: [
        ListItem(
          leading: const GlyphIcon(AppGlyphs.code),
          title: Text(context.tr('Kernel DNS object')),
          subtitle: Text(counts),
          trailing: const GlyphIcon(AppGlyphs.chevronForward),
          onTap: () => _showDocument(context, document),
        ),
        if (_migrated)
          ListItem(
            leading: const GlyphIcon(AppGlyphs.check),
            title: Text(context.tr('Migrated the retired DNS object')),
          ),
      ],
    );
  }

  Future<void> _showDocument(BuildContext context, DnsDocument document) async {
    final text = const JsonEncoder.withIndent('  ').convert(document.toJson());
    await showAppDialog<void>(
      context,
      child: _DnsTextDialog(
        title: context.tr('Kernel DNS object'),
        readOnly: true,
        lines: true,
        initial: text,
      ),
    );
  }

  // --------------------------------------------------------------- options

  /// The `dns` options: the curated strategy/cache rows, plus the optimistic
  /// cache as its own section (the only option the page spells as two rows).
  List<Widget> _optionSections(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) {
    const curated = <String>[
      'final',
      'strategy',
      'timeout',
      'cache_capacity',
      'min_cache_ttl',
      'max_cache_ttl',
      'default_reject_rcode',
      'client_subnet',
      'disable_cache',
      'disable_expire',
      'round_robin_cache',
      'reverse_mapping',
      'allow_resolver_discovery',
      'tcp_concurrent',
    ];
    final rows = <Widget>[];
    for (final field in schema.options) {
      if (!curated.contains(field.key)) continue;
      rows.addAll(
        _dnsFieldRows(
          context,
          [field],
          document.options,
          (changed, value) => _apply(_withOption(document, changed, value)),
          servers: document.servers,
        ),
      );
    }
    return [
      generateSection(title: context.tr('Strategy and cache'), items: rows),
      generateSection(
        title: context.tr('Optimistic cache'),
        items: [
          ListItem.toggle(
            title: Text(context.tr('Optimistic cache')),
            subtitle: Text(
              context.tr('Answers from the cache while the lookup refreshes.'),
            ),
            value: document.optimisticEnabled,
            onChanged: (value) {
              final next = document.copy();
              next.setOptimistic(
                enabled: value,
                timeout: document.optimisticTimeout,
              );
              _apply(next);
            },
          ),
          if (document.optimisticEnabled)
            ListItem.input(
              title: Text(context.tr('Optimistic cache timeout')),
              dialogTitle: context.tr('Optimistic cache timeout'),
              value: document.optimisticTimeout,
              hintText: '30s',
              validator: (value) => isValidDnsDuration(value ?? '')
                  ? null
                  : context.tr('A duration such as 2s or 500ms'),
              onChanged: (value) {
                final next = document.copy();
                next.setOptimistic(enabled: true, timeout: value ?? '');
                _apply(next);
              },
            ),
        ],
        footer: context.tr(
          'A boolean, or the object spelling with a timeout: the kernel reads both.',
        ),
      ),
    ];
  }

  DnsDocument _withOption(DnsDocument document, String key, Object? value) {
    final next = document.copy();
    if (value == null || (value is String && value.isEmpty)) {
      next.options.remove(key);
    } else {
      next.options[key] = value;
    }
    return next;
  }

  // --------------------------------------------------------------- servers

  Widget _serversSection(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) {
    return generateSection(
      title: context.tr('DNS servers'),
      items: [
        if (document.servers.isEmpty)
          ListItem(title: Text(context.tr('No servers yet')))
        else
          for (final server in document.servers)
            ListItem(
              leading: const GlyphIcon(AppGlyphs.dns),
              title: Text(server.tag),
              subtitle: Text(
                server.address.isEmpty
                    ? server.type
                    : '${server.type} · ${server.address}',
              ),
              trailing: const GlyphIcon(AppGlyphs.chevronForward),
              onTap: () => _editServer(context, schema, document, server),
            ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.add),
          title: Text(context.tr('Add server')),
          onTap: () => _addServer(context, schema, document),
        ),
      ],
      footer: context.tr(
        'A rule routes to these tags; the local, hosts and FakeIP types are built in.',
      ),
    );
  }

  Future<void> _addServer(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) async {
    final type = await _pickVariant(
      context,
      title: context.tr('Server type'),
      variants: schema.serverTypes,
    );
    if (type == null || !context.mounted) return;
    final server = DnsServer(type: type, tag: _freeTag(document, type));
    await _editServer(context, schema, document, server, isNew: true);
  }

  String _freeTag(DnsDocument document, String type) {
    final tags = document.tags;
    if (!tags.contains(type)) return type;
    for (var index = 2; index < 1000; index++) {
      final candidate = '$type-$index';
      if (!tags.contains(candidate)) return candidate;
    }
    return type;
  }

  Future<void> _editServer(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
    DnsServer server, {
    bool isNew = false,
  }) async {
    final result = await openPage<DnsServerResult>(
      context,
      DnsServerEditorPage(
        schema: schema,
        initial: server,
        isNew: isNew,
        takenTags: document.tags,
      ),
    );
    if (result == null || !mounted) return;
    final next = document.copy();
    if (result.deleted) {
      next.servers.removeWhere((candidate) => candidate.tag == server.tag);
      if (next.finalServer == server.tag) next.options.remove('final');
    } else if (result.server != null) {
      final edited = result.server!;
      final index = next.servers.indexWhere(
        (candidate) => candidate.tag == server.tag,
      );
      if (index < 0) {
        next.servers.add(edited);
      } else {
        next.servers[index] = edited;
      }
      if (next.finalServer == server.tag && edited.tag != server.tag) {
        next.options['final'] = edited.tag;
      }
    }
    _apply(next);
  }

  // ----------------------------------------------------------------- rules

  Widget _rulesSection(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) {
    return generateSection(
      title: context.tr('DNS rules'),
      items: [
        if (document.rules.isEmpty)
          ListItem(title: Text(context.tr('No rules yet')))
        else
          for (var index = 0; index < document.rules.length; index++)
            ListItem(
              leading: const GlyphIcon(AppGlyphs.rules),
              title: Text('${index + 1}. ${document.rules[index].action}'),
              subtitle: Text(document.rules[index].summary),
              trailing: const GlyphIcon(AppGlyphs.chevronForward),
              onTap: () => _editRule(context, schema, document, index),
            ),
        ListItem(
          leading: const GlyphIcon(AppGlyphs.add),
          title: Text(context.tr('Add rule')),
          onTap: () => _addRule(context, schema, document),
        ),
      ],
      footer: context.tr('Rules are evaluated in order; the first match wins.'),
    );
  }

  Future<void> _addRule(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
  ) async {
    final action = await _pickVariant(
      context,
      title: context.tr('Rule action'),
      variants: schema.ruleActions,
    );
    if (action == null || !context.mounted) return;
    final rule = DnsRule(fields: <String, Object?>{'action': action});
    await _editRule(
      context,
      schema,
      document,
      document.rules.length,
      rule: rule,
    );
  }

  Future<void> _editRule(
    BuildContext context,
    DnsSchema schema,
    DnsDocument document,
    int index, {
    DnsRule? rule,
  }) async {
    final current = rule ?? document.rules[index];
    final result = await openPage<DnsRuleResult>(
      context,
      DnsRuleEditorPage(
        schema: schema,
        initial: current,
        isNew: rule != null,
        servers: document.servers,
      ),
    );
    if (result == null || !mounted) return;
    final next = document.copy();
    if (result.deleted) {
      next.rules.removeAt(index);
    } else if (result.rule != null) {
      if (index >= next.rules.length) {
        next.rules.add(result.rule!);
      } else {
        next.rules[index] = result.rule!;
      }
    }
    _apply(next);
  }
}

// ------------------------------------------------------------------ editors

/// What a [DnsServerEditorPage] answers: an edited server, or its deletion.
class DnsServerResult {
  const DnsServerResult.saved(this.server) : deleted = false;
  const DnsServerResult.deleted() : server = null, deleted = true;

  final DnsServer? server;
  final bool deleted;
}

/// One DNS server: every field of its type, the tag row, and the dialer fields
/// in an Advanced group.
class DnsServerEditorPage extends StatefulWidget {
  const DnsServerEditorPage({
    super.key,
    required this.schema,
    required this.initial,
    required this.takenTags,
    this.isNew = false,
  });

  final DnsSchema schema;
  final DnsServer initial;

  /// Tags other servers already use; the editor refuses a duplicate.
  final Set<String> takenTags;
  final bool isNew;

  @override
  State<DnsServerEditorPage> createState() => _DnsServerEditorPageState();
}

class _DnsServerEditorPageState extends State<DnsServerEditorPage> {
  late String _type = widget.initial.type;
  late String _tag = widget.initial.tag;
  late final Map<String, Object?> _fields = <String, Object?>{
    ...widget.initial.fields,
  };
  bool _advanced = false;
  String? _error;

  DnsVariant get _variant {
    for (final candidate in widget.schema.serverTypes) {
      if (candidate.name == _type) return candidate;
    }
    return DnsVariant(_type, const <DnsField>[]);
  }

  void _set(String key, Object? value) {
    setState(() {
      if (value == null) {
        _fields.remove(key);
      } else {
        _fields[key] = value;
      }
      _error = null;
    });
  }

  void _save() {
    final server = DnsServer(type: _type, tag: _tag.trim(), fields: _fields);
    if (server.tag.isEmpty) {
      setState(() => _error = 'Every DNS server needs a tag.');
      return;
    }
    if (server.tag != widget.initial.tag &&
        widget.takenTags.contains(server.tag)) {
      setState(
        () => _error = 'The server tag "${server.tag}" is used more than once.',
      );
      return;
    }
    for (final issue in server.validate()) {
      if (issue.error) {
        setState(() => _error = issue.message);
        return;
      }
    }
    Navigator.pop(context, DnsServerResult.saved(server));
  }

  Future<void> _pickType() async {
    final type = await _pickVariant(
      context,
      title: context.tr('Server type'),
      variants: widget.schema.serverTypes,
      selected: _type,
    );
    if (type == null || !mounted) return;
    setState(() {
      _type = type;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final primary = <DnsField>[];
    final advanced = <DnsField>[];
    for (final field in _variant.fields) {
      if (_advancedServerFields.contains(field.key)) {
        advanced.add(field);
      } else {
        primary.add(field);
      }
    }
    final showAdvanced =
        _advanced || advanced.any((field) => _fields[field.key] != null);
    return BoxPage(
      title: _tag.isEmpty ? 'DNS server' : _tag,
      error: _error,
      primaryAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: _save,
      ),
      children: [
        generateSection(
          items: [
            ListItem(
              title: Text(context.tr('Tag')),
              trailing: Text(_tag.isEmpty ? context.tr('Required') : _tag),
              onTap: () async {
                final value = await _editText(
                  context,
                  title: context.tr('Tag'),
                  initial: _tag,
                );
                if (value != null && mounted) {
                  setState(() => _tag = value.trim());
                }
              },
            ),
            ListItem(
              title: Text(context.tr('Type')),
              trailing: Text(_type),
              onTap: _pickType,
            ),
          ],
        ),
        if (primary.isNotEmpty)
          generateSection(
            title: context.tr('Server'),
            items: _dnsFieldRows(
              context,
              primary,
              _fields,
              _set,
              servers: const <DnsServer>[],
            ),
          ),
        if (advanced.isNotEmpty)
          generateSection(
            title: context.tr('Advanced'),
            items: [
              ListItem.toggle(
                title: Text(context.tr('Show advanced fields')),
                value: showAdvanced,
                onChanged: (value) => setState(() => _advanced = value),
              ),
              if (showAdvanced)
                ..._dnsFieldRows(
                  context,
                  advanced,
                  _fields,
                  _set,
                  servers: const <DnsServer>[],
                ),
            ],
          ),
        if (!widget.isNew)
          generateSection(
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.delete),
                title: Text(context.tr('Delete')),
                onTap: () =>
                    Navigator.pop(context, const DnsServerResult.deleted()),
              ),
            ],
          ),
      ],
    );
  }
}

/// What a [DnsRuleEditorPage] answers: an edited rule, or its deletion.
class DnsRuleResult {
  const DnsRuleResult.saved(this.rule) : deleted = false;
  const DnsRuleResult.deleted() : rule = null, deleted = true;

  final DnsRule? rule;
  final bool deleted;
}

/// One DNS rule: every match condition the schema lists, the action picker, and
/// the chosen action's own fields.
class DnsRuleEditorPage extends StatefulWidget {
  const DnsRuleEditorPage({
    super.key,
    required this.schema,
    required this.initial,
    required this.servers,
    this.isNew = false,
  });

  final DnsSchema schema;
  final DnsRule initial;
  final List<DnsServer> servers;
  final bool isNew;

  @override
  State<DnsRuleEditorPage> createState() => _DnsRuleEditorPageState();
}

class _DnsRuleEditorPageState extends State<DnsRuleEditorPage> {
  late final Map<String, Object?> _fields = <String, Object?>{
    ...widget.initial.fields,
  };
  String? _error;

  String get _action => _fields['action']?.toString() ?? dnsRuleActions.first;

  DnsVariant? get _variant {
    for (final candidate in widget.schema.ruleActions) {
      if (candidate.name == _action) return candidate;
    }
    return null;
  }

  void _set(String key, Object? value) {
    setState(() {
      if (value == null) {
        _fields.remove(key);
      } else {
        _fields[key] = value;
      }
      _error = null;
    });
  }

  void _save() {
    final rule = DnsRule(fields: _fields);
    final tags = <String>{for (final server in widget.servers) server.tag};
    for (final issue in rule.validate(tags)) {
      if (issue.error) {
        setState(() => _error = issue.message);
        return;
      }
    }
    Navigator.pop(context, DnsRuleResult.saved(rule));
  }

  @override
  Widget build(BuildContext context) {
    final variant = _variant;
    final actionFields = <DnsField>[
      for (final field in variant?.fields ?? const <DnsField>[])
        if (!widget.schema.ruleFilters.any((filter) => filter.key == field.key))
          field,
    ];
    return BoxPage(
      title: 'DNS rule',
      error: _error,
      primaryAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: context.tr('Save'),
        onPressed: _save,
      ),
      children: [
        generateSection(
          title: context.tr('Action'),
          items: [
            ListItem(
              title: Text(context.tr('Rule action')),
              trailing: Text(_action),
              onTap: () async {
                final action = await _pickVariant(
                  context,
                  title: context.tr('Rule action'),
                  variants: widget.schema.ruleActions,
                  selected: _action,
                );
                if (action != null && mounted) {
                  setState(() {
                    _fields['action'] = action;
                    _error = null;
                  });
                }
              },
            ),
            ..._dnsFieldRows(
              context,
              actionFields,
              _fields,
              _set,
              servers: widget.servers,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Match conditions'),
          items: _dnsFieldRows(
            context,
            widget.schema.ruleFilters,
            _fields,
            _set,
            servers: widget.servers,
          ),
          footer: context.tr(
            'Every condition the kernel accepts is here; empty fields are not sent.',
          ),
        ),
        if (!widget.isNew)
          generateSection(
            items: [
              ListItem(
                leading: const GlyphIcon(AppGlyphs.delete),
                title: Text(context.tr('Delete')),
                onTap: () =>
                    Navigator.pop(context, const DnsRuleResult.deleted()),
              ),
            ],
          ),
      ],
    );
  }
}

// --------------------------------------------------------------- field rows

/// The rows of a schema field list, in schema order.
///
/// [servers] supplies the tags the server field picks from; when it is empty the
/// field stays free text.
List<Widget> _dnsFieldRows(
  BuildContext context,
  List<DnsField> fields,
  Map<String, Object?> values,
  void Function(String key, Object? value) onChanged, {
  required List<DnsServer> servers,
}) => <Widget>[
  for (final field in fields)
    _dnsFieldRow(context, field, values, onChanged, servers),
];

Widget _dnsFieldRow(
  BuildContext context,
  DnsField field,
  Map<String, Object?> values,
  void Function(String key, Object? value) onChanged,
  List<DnsServer> servers,
) {
  final value = values[field.key];
  final label = field.key;
  if (field.key == 'server' && servers.isNotEmpty) {
    final tags = <String>['', for (final server in servers) server.tag];
    final current = value?.toString() ?? '';
    return ListItem.options(
      title: Text(label),
      options: tags,
      value: tags.contains(current) ? current : '',
      textBuilder: (option) => option.isEmpty ? context.tr('Unset') : option,
      onChanged: (option) =>
          onChanged(field.key, option.isEmpty ? null : option),
    );
  }
  final kind = _jsonFields.contains(field.key)
      ? DnsFieldKind.object
      : field.kind;
  switch (kind) {
    case DnsFieldKind.boolean:
      return ListItem.toggle(
        title: Text(label),
        value: value == true,
        onChanged: (changed) => onChanged(field.key, changed ? true : null),
      );
    case DnsFieldKind.integer:
      return ListItem.input(
        title: Text(label),
        dialogTitle: label,
        value: value?.toString() ?? '',
        keyboardType: TextInputType.number,
        validator: (text) {
          final trimmed = (text ?? '').trim();
          if (trimmed.isEmpty) return null;
          return int.tryParse(trimmed) == null
              ? context.tr('Invalid number')
              : null;
        },
        onChanged: (text) {
          final trimmed = (text ?? '').trim();
          if (trimmed.isEmpty) {
            onChanged(field.key, null);
            return;
          }
          final parsed = int.tryParse(trimmed);
          if (parsed != null) onChanged(field.key, parsed);
        },
      );
    case DnsFieldKind.duration:
      return ListItem.input(
        title: Text(label),
        dialogTitle: label,
        value: value?.toString() ?? '',
        hintText: '2s',
        validator: (text) => isValidDnsDuration(text ?? '')
            ? null
            : context.tr('A duration such as 2s or 500ms'),
        onChanged: (text) => onChanged(field.key, _blankToNull(text)),
      );
    case DnsFieldKind.list:
      return ListItem(
        title: Text(label),
        subtitle: Text(_listText(value, field.choices)),
        trailing: const GlyphIcon(AppGlyphs.chevronForward),
        onTap: () async {
          final text = await _editText(
            context,
            title: label,
            initial: _listText(value, const <String>[]),
            hint: field.choices.isEmpty
                ? field.hint
                : '${field.hint}: ${field.choices.join(', ')}',
            lines: true,
          );
          if (text == null || !context.mounted) return;
          final items = <String>[
            for (final line in text.split('\n'))
              if (line.trim().isNotEmpty) line.trim(),
          ];
          onChanged(field.key, items.isEmpty ? null : items);
        },
      );
    case DnsFieldKind.object:
      return ListItem(
        title: Text(label),
        subtitle: Text(_objectText(value)),
        trailing: const GlyphIcon(AppGlyphs.chevronForward),
        onTap: () async {
          final text = await _editText(
            context,
            title: label,
            initial: value == null
                ? ''
                : const JsonEncoder.withIndent('  ').convert(value),
            hint: field.hint,
            lines: true,
            json: true,
          );
          if (text == null || !context.mounted) return;
          final trimmed = text.trim();
          if (trimmed.isEmpty) {
            onChanged(field.key, null);
            return;
          }
          Object? decoded;
          try {
            decoded = jsonDecode(trimmed);
          } on FormatException {
            return;
          }
          onChanged(field.key, decoded);
        },
      );
    case DnsFieldKind.text:
      if (field.choices.isNotEmpty) {
        final options = <String>['', ...field.choices];
        final current = value?.toString() ?? '';
        return ListItem.options(
          title: Text(label),
          options: options,
          value: options.contains(current) ? current : '',
          textBuilder: (option) =>
              option.isEmpty ? context.tr('Unset') : option,
          onChanged: (option) =>
              onChanged(field.key, option.isEmpty ? null : option),
        );
      }
      return ListItem.input(
        title: Text(label),
        dialogTitle: label,
        value: value?.toString() ?? '',
        hintText: field.hint,
        onChanged: (text) => onChanged(field.key, _blankToNull(text)),
      );
  }
}

Object? _blankToNull(String? text) {
  final trimmed = (text ?? '').trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _listText(Object? value, List<String> choices) {
  if (value is List) return value.map((item) => item.toString()).join(', ');
  if (value != null) return value.toString();
  return choices.isEmpty ? '' : '(${choices.join(', ')})';
}

String _objectText(Object? value) {
  if (value == null) return '';
  if (value is Map) return value.isEmpty ? '' : '{${value.length} keys}';
  return value.toString();
}

// ------------------------------------------------------------------ pickers

/// A one-off picker page over schema variants (server types, rule actions).
Future<String?> _pickVariant(
  BuildContext context, {
  required String title,
  required List<DnsVariant> variants,
  String? selected,
}) => openPage<String>(
  context,
  _DnsVariantPickerPage(title: title, variants: variants, selected: selected),
);

class _DnsVariantPickerPage extends StatelessWidget {
  const _DnsVariantPickerPage({
    required this.title,
    required this.variants,
    this.selected,
  });

  final String title;
  final List<DnsVariant> variants;
  final String? selected;

  @override
  Widget build(BuildContext context) => BoxPage(
    title: title,
    children: [
      generateSection(
        items: [
          for (final variant in variants)
            ListItem(
              title: Text(variant.name),
              subtitle: Text(
                variant.fields.isEmpty
                    ? context.tr('No fields')
                    : '${variant.fields.length} ${context.tr('fields')}',
              ),
              trailing: variant.name == selected
                  ? const GlyphIcon(AppGlyphs.check)
                  : null,
              onTap: () => Navigator.pop(context, variant.name),
            ),
        ],
      ),
    ],
  );
}

// ------------------------------------------------------------------ dialogs

Future<String?> _editText(
  BuildContext context, {
  required String title,
  required String initial,
  String? hint,
  bool lines = false,
  bool json = false,
}) => showAppDialog<String>(
  context,
  child: _DnsTextDialog(
    title: title,
    initial: initial,
    hint: hint,
    lines: lines,
    json: json,
  ),
);

/// The app's text dialog: one field, monospaced for JSON and multi-line values.
class _DnsTextDialog extends StatefulWidget {
  const _DnsTextDialog({
    required this.title,
    required this.initial,
    this.hint,
    this.lines = false,
    this.json = false,
    this.readOnly = false,
  });

  final String title;
  final String initial;
  final String? hint;
  final bool lines;
  final bool json;
  final bool readOnly;

  @override
  State<_DnsTextDialog> createState() => _DnsTextDialogState();
}

class _DnsTextDialogState extends State<_DnsTextDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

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
        if (widget.hint != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(widget.hint!, style: AppTextStyle.caption1.of(context)),
          ),
        TextField(
          controller: _controller,
          readOnly: widget.readOnly,
          minLines: widget.lines ? 6 : 1,
          maxLines: widget.lines ? 16 : 1,
          autocorrect: false,
          keyboardType: widget.lines
              ? TextInputType.multiline
              : TextInputType.text,
          style: widget.json || widget.readOnly
              ? const TextStyle(fontFamily: 'JetBrainsMono')
              : null,
          decoration: const InputDecoration(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.tr(widget.readOnly ? 'Close' : 'Cancel')),
      ),
      if (!widget.readOnly)
        TextButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(context.tr('Save')),
        ),
    ],
  );
}
